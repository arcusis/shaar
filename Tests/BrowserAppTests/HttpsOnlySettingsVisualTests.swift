// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI
import XCTest

@testable import ArcusisBrowser

@MainActor final class HttpsOnlySettingsVisualTests: XCTestCase {
  func testPrivacySettingsRenderTheSecureConnectionsSwitchOffscreen() async throws {
    guard ProcessInfo.processInfo.environment["SHAAR_HTTPS_ONLY_CAPTURE"] == "1" else {
      throw XCTSkip("Offscreen settings capture requires SHAAR_HTTPS_ONLY_CAPTURE=1")
    }
    _ = NSApplication.shared
    let previous = NSApp.keyWindow
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
      .appending(path: "build/Verification/HttpsOnlySettings")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let size = NSSize(width: 860, height: 1200)
    for scheme in [ColorScheme.light, .dark] {
      let suffix = scheme == .dark ? "dark" : "light"
      let appearance: NSAppearance.Name = scheme == .dark ? .darkAqua : .aqua
      let state = try SettingsFixture.state(profiles: 1)
      state.navigation.show(.privacy)
      let view = BrowserSettingsView(state: state).environment(\.colorScheme, scheme)
      let url = root.appending(path: "after-privacy-\(suffix).png")
      let image = try VisualCapture.renderOffscreen(
        view, size: size, appearance: appearance, to: url)
      XCTAssertEqual(image.pixelsWide, Int(size.width))
      XCTAssertEqual(image.pixelsHigh, Int(size.height))
      let visible = try await VisualTextRecognition.lines(in: url).joined(separator: " ")
      XCTAssertTrue(
        visible.range(of: "Always use secure connections", options: .caseInsensitive) != nil,
        visible)
      XCTAssertTrue(visible.range(of: "Private Windows", options: .caseInsensitive) != nil, visible)
    }
    XCTAssertTrue(NSApp.keyWindow === previous)
  }
}
