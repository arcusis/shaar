// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The two kinds of capture device a site can be granted.
public enum MediaCaptureKind: String, CaseIterable, Codable, Sendable {
  case camera, microphone

  public init?(_ permission: WebsitePermissionKind) {
    switch permission {
    case .camera: self = .camera
    case .microphone: self = .microphone
    default: return nil
    }
  }
}

/// A connected camera or microphone. `id` is the device's unique ID, which Chromium on macOS
/// uses as its raw capture device ID (AVCaptureDevice `uniqueID` for cameras, the CoreAudio
/// device UID for microphones). Names and IDs stay in the profile and are never logged.
public struct MediaCaptureDevice: Identifiable, Hashable, Sendable {
  public let id: String
  public let name: String

  public init?(id: String, name: String) {
    guard MediaDeviceChoice.isValidDeviceID(id) else { return nil }
    self.id = id
    self.name = name.isEmpty ? id : name
  }
}

/// The camera and microphone a site uses. A nil device means the system default.
public struct MediaDeviceChoice: Codable, Hashable, Sendable {
  /// Matches the engine's limit for one device ID in the media consent reply.
  public static let maximumDeviceIDBytes = 512

  public private(set) var cameraID: String?
  public private(set) var microphoneID: String?

  public init(cameraID: String? = nil, microphoneID: String? = nil) {
    self.cameraID = Self.validated(cameraID)
    self.microphoneID = Self.validated(microphoneID)
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      cameraID: try values.decodeIfPresent(String.self, forKey: .cameraID),
      microphoneID: try values.decodeIfPresent(String.self, forKey: .microphoneID))
  }

  public static func isValidDeviceID(_ id: String) -> Bool {
    !id.isEmpty && id.utf8.count <= maximumDeviceIDBytes
  }

  public var isEmpty: Bool { cameraID == nil && microphoneID == nil }

  public subscript(kind: MediaCaptureKind) -> String? {
    get {
      switch kind {
      case .camera: cameraID
      case .microphone: microphoneID
      }
    }
    set {
      switch kind {
      case .camera: cameraID = Self.validated(newValue)
      case .microphone: microphoneID = Self.validated(newValue)
      }
    }
  }

  /// This choice with the listed kinds taken from `other`; other kinds are unchanged.
  public func replacing(_ kinds: Set<MediaCaptureKind>, from other: Self) -> Self {
    var result = self
    for kind in kinds { result[kind] = other[kind] }
    return result
  }

  /// Only the requested kinds whose device is connected. An unplugged device falls back to the
  /// system default without forgetting the saved choice.
  public func applying(
    to kinds: some Sequence<MediaCaptureKind>,
    connected devices: (MediaCaptureKind) -> [MediaCaptureDevice]
  ) -> Self {
    var result = Self()
    for kind in kinds {
      guard let id = self[kind], devices(kind).contains(where: { $0.id == id }) else { continue }
      result[kind] = id
    }
    return result
  }

  private static func validated(_ id: String?) -> String? {
    guard let id, isValidDeviceID(id) else { return nil }
    return id
  }
}

extension WebsitePermissionRequest {
  /// The capture kinds this request asks for, in display order.
  public var mediaCaptureKinds: [MediaCaptureKind] { kinds.compactMap(MediaCaptureKind.init) }
}
