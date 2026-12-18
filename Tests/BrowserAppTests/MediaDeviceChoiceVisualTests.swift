// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Security
import SwiftUI
import XCTest

@testable import ArcusisBrowser

/// Offscreen captures of the camera and microphone pickers, with invented device names.
@MainActor final class MediaDeviceChoiceVisualTests: XCTestCase {
  private final class Backend: SiteControlBackend {
    let mediaDevices: MediaDeviceCatalog
    init(mediaDevices: MediaDeviceCatalog) { self.mediaDevices = mediaDevices }
    func security(of target: SiteControlTarget) -> SiteSecurity { .secure }
    func permissionValues(for target: SiteControlTarget) async throws -> [SitePermission:
      SitePermissionValue]
    {
      [
        .camera: .allow, .microphone: .allow, .location: .ask, .notifications: .ask,
        .midi: .ask, .popups: .block, .sound: .allow, .autoPictureInPicture: .allow,
      ]
    }
    func setPermission(_ permission: SitePermission, allowed: Bool, for target: SiteControlTarget)
      async throws
    {}
    func perform(_ action: SiteAction, for target: SiteControlTarget) async throws {}
    func certificateChain(for target: SiteControlTarget) async throws -> [SecCertificate] { [] }
    func mediaDeviceChoice(for target: SiteControlTarget) -> MediaDeviceChoice {
      MediaDeviceChoice(cameraID: "cam-2")
    }
  }

  func testDevicePickersRenderOffscreenInLightAndDark() async throws {
    guard let directory = ProcessInfo.processInfo.environment["SHAAR_MEDIA_DEVICE_CAPTURE_DIR"]
    else {
      throw XCTSkip("Offscreen device picker capture requires SHAAR_MEDIA_DEVICE_CAPTURE_DIR")
    }
    _ = NSApplication.shared
    let previous = NSApp.keyWindow
    let root = URL(fileURLWithPath: directory, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let catalog = MediaDeviceCatalog(
      cameras: [
        MediaCaptureDevice(id: "cam-1", name: "Desk Camera")!,
        MediaCaptureDevice(id: "cam-2", name: "Studio Camera")!,
      ],
      microphones: [
        MediaCaptureDevice(id: "mic-1", name: "Desk Microphone")!,
        MediaCaptureDevice(id: "mic-2", name: "Studio Microphone")!,
      ])

    let store = BrowserStore()
    store.mediaDevices = catalog
    store.perform(.open(URL(string: "https://meet.example/call")!))
    let tab = try XCTUnwrap(store.session.selectedSpace.selectedTab)
    let profile = store.session.selectedSpace.profileID
    store.setMediaDevice(
      "mic-2", for: .microphone, origin: "https://meet.example", profileID: profile)
    let request = try XCTUnwrap(
      WebsitePermissionRequest(
        id: "visual", profileID: profile, tabID: tab.id, pageURL: tab.url,
        requestingOrigin: URL(string: "https://meet.example")!, kinds: [.camera, .microphone]))

    let target = SiteControlTarget(tabID: tab.id, profileID: profile, url: tab.url)
    let backend = Backend(mediaDevices: catalog)
    let model = SiteControlsModel(target: target, backend: backend)
    await model.load()
    let actions = SiteControlsPanelActions(
      runExtension: { _ in }, addExtensions: {}, showCertificate: {},
      showDeveloperTools: {}, close: {})
    let panel = SiteControlsPanel(
      model: model, extensions: ExtensionManagerModel(profileID: profile, extensions: []),
      profileName: "Personal", actions: actions
    )
    .environment(\.siteControlsRefreshesOnAppear, false)

    for (scheme, appearance) in [(ColorScheme.light, NSAppearance.Name.aqua), (.dark, .darkAqua)] {
      let suffix = scheme == .dark ? "dark" : "light"
      let consentSize = NSSize(width: 440, height: 460)
      let consentURL = root.appending(path: "media-consent-device-pickers-\(suffix).png")
      try VisualCapture.renderOffscreen(
        WebsitePermissionConsent(store: store, request: request)
          .frame(width: consentSize.width, height: consentSize.height)
          .background(Color(nsColor: .windowBackgroundColor))
          .environment(\.colorScheme, scheme),
        size: consentSize, appearance: appearance, to: consentURL)
      let consentText = try await VisualTextRecognition.lines(in: consentURL).joined(separator: " ")
      XCTAssertTrue(consentText.contains("Studio Microphone"), consentText)
      XCTAssertTrue(consentText.contains("System default"), consentText)

      let panelSize = NSSize(width: 320, height: 780)
      let panelURL = root.appending(path: "site-controls-device-pickers-\(suffix).png")
      try VisualCapture.renderOffscreen(
        panel.frame(width: panelSize.width, height: panelSize.height)
          .background(Color(nsColor: .windowBackgroundColor))
          .environment(\.colorScheme, scheme),
        size: panelSize, appearance: appearance, to: panelURL)
      let panelText = try await VisualTextRecognition.lines(in: panelURL).joined(separator: " ")
      XCTAssertTrue(panelText.contains("Studio Camera"), panelText)
    }
    XCTAssertTrue(NSApp.keyWindow === previous)
    withExtendedLifetime(backend) {}
  }
}
