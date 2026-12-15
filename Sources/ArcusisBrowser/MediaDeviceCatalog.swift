// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import BrowserCore
import ChromiumBridge
import Foundation
import Observation

/// Lists connected cameras and microphones and reports connect and disconnect.
@MainActor
protocol MediaDeviceSource: AnyObject {
  func devices(_ kind: MediaCaptureKind) -> [MediaCaptureDevice]
  /// Calls `onChange` on the main actor after a device connects or disconnects.
  func observeChanges(_ onChange: @escaping @MainActor () -> Void)
}

/// The cameras and microphones a site can be given, kept current as devices change.
@MainActor @Observable
final class MediaDeviceCatalog {
  /// No devices and no pickers, for engines that cannot apply a device choice.
  static let unavailable = MediaDeviceCatalog(source: nil)
  /// The Mac's devices, listed with AVFoundation the way Chromium enumerates them.
  static let system = MediaDeviceCatalog(source: SystemMediaDeviceSource())

  /// The Mac's devices when the engine grants the chosen device, otherwise no pickers.
  static func forEngine(_ runtime: ARCChromiumRuntime) -> MediaDeviceCatalog {
    runtime.websiteMediaDeviceChoiceSupported ? system : unavailable
  }

  private(set) var cameras: [MediaCaptureDevice] = []
  private(set) var microphones: [MediaCaptureDevice] = []
  @ObservationIgnored private let source: MediaDeviceSource?

  init(source: MediaDeviceSource?) {
    self.source = source
    refresh()
    source?.observeChanges { [weak self] in self?.refresh() }
  }

  /// A fixed list, for probes that pair it with Chromium's fake capture devices.
  convenience init(cameras: [MediaCaptureDevice], microphones: [MediaCaptureDevice]) {
    self.init(source: FixedMediaDeviceSource(cameras: cameras, microphones: microphones))
  }

  func devices(_ kind: MediaCaptureKind) -> [MediaCaptureDevice] {
    switch kind {
    case .camera: cameras
    case .microphone: microphones
    }
  }

  /// A picker appears only when there is more than one device to choose from.
  func offersChoice(_ kind: MediaCaptureKind) -> Bool { devices(kind).count > 1 }

  /// The part of `choice` that applies now: requested kinds with a connected device.
  func connected(
    _ choice: MediaDeviceChoice,
    for kinds: some Sequence<MediaCaptureKind> = MediaCaptureKind.allCases
  ) -> MediaDeviceChoice {
    choice.applying(to: kinds, connected: devices)
  }

  private func refresh() {
    cameras = Self.unique(source?.devices(.camera) ?? [])
    microphones = Self.unique(source?.devices(.microphone) ?? [])
  }

  private static func unique(_ devices: [MediaCaptureDevice]) -> [MediaCaptureDevice] {
    var seen = Set<String>()
    return devices.filter { seen.insert($0.id).inserted }
  }
}

private final class FixedMediaDeviceSource: MediaDeviceSource {
  let cameras: [MediaCaptureDevice]
  let microphones: [MediaCaptureDevice]

  init(cameras: [MediaCaptureDevice], microphones: [MediaCaptureDevice]) {
    self.cameras = cameras
    self.microphones = microphones
  }

  func devices(_ kind: MediaCaptureKind) -> [MediaCaptureDevice] {
    kind == .camera ? cameras : microphones
  }

  func observeChanges(_ onChange: @escaping @MainActor () -> Void) {}
}

/// AVFoundation discovery with the device types Chromium 157 enumerates on macOS. Listing
/// devices needs no camera or microphone permission and opens no capture session.
@MainActor
final class SystemMediaDeviceSource: MediaDeviceSource {
  private let cameras = AVCaptureDevice.DiscoverySession(
    deviceTypes: [.builtInWideAngleCamera, .continuityCamera, .external],
    mediaType: .video, position: .unspecified)
  private let microphones = AVCaptureDevice.DiscoverySession(
    deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
  private var observations: [NSKeyValueObservation] = []

  func devices(_ kind: MediaCaptureKind) -> [MediaCaptureDevice] {
    let session = kind == .camera ? cameras : microphones
    // Chromium skips suspended cameras, such as a closed laptop lid.
    return session.devices.filter { !$0.isSuspended }.compactMap {
      MediaCaptureDevice(id: $0.uniqueID, name: $0.localizedName)
    }
  }

  func observeChanges(_ onChange: @escaping @MainActor () -> Void) {
    observations = [cameras, microphones].map { session in
      session.observe(\.devices) { _, _ in
        Task { @MainActor in onChange() }
      }
    }
  }
}
