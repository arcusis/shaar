// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Foundation
import Testing

@testable import ArcusisBrowser
@testable import ShaarVerification

@MainActor
@Suite struct ShaarFirstTabProbeTests {
  @Test func faviconEvidenceReadsCompletedWritesAndExcludesMemoryOnlyIcons() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let writer = FaviconCache(directory: directory)
    let profile = UUID()
    let pin = UUID()
    let favorite = UUID()
    let unsaved = UUID()
    let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
      NSColor.blue.setFill()
      rect.fill()
      return true
    }
    writer.store(image, for: pin, profileID: profile, host: "example.test")
    writer.store(image, for: unsaved, profileID: profile)
    try #require(writer.icon(for: unsaved, profileID: profile) != nil)

    let first = ShaarFirstTabProbe.persistedFavicons(in: directory, writer: writer)
    #expect(first.icon(for: pin, profileID: profile) != nil)
    #expect(first.icon(for: unsaved, profileID: profile) == nil)

    writer.store(image, for: favorite, profileID: profile, host: "example.test")
    let second = ShaarFirstTabProbe.persistedFavicons(in: directory, writer: writer)
    #expect(second.icon(for: pin, profileID: profile) != nil)
    #expect(second.icon(for: favorite, profileID: profile) != nil)
    #expect(first.icon(for: favorite, profileID: profile) == nil)
  }

  @Test func privatePresentationRequiresTheExactSelectedVisibleViewInAHiddenWindow() {
    let state: [String: Any] = [
      "tabID": "fixture", "nativeStateSupported": true, "selectedNativeTab": true,
      "displayedNativeWebContents": true,
      "nativeViewHierarchy": [
        "inExpectedWindow": true, "hasWindow": true, "hidden": false,
        "hiddenOrHasHiddenAncestor": false, "windowVisible": false,
      ],
    ]
    let audit: [AnyHashable: Any] = ["allWindowsHidden": true, "documentStates": [state]]
    #expect(ShaarInspectorSessionProbe.privatePresentationReady(audit, tabID: "fixture"))
    #expect(!ShaarInspectorSessionProbe.privatePresentationReady(audit, tabID: "other"))
    #expect(!ShaarInspectorSessionProbe.privatePresentationReady([:], tabID: "fixture"))
    for field in ["nativeStateSupported", "selectedNativeTab", "displayedNativeWebContents"] {
      var changed = state
      changed[field] = false
      let ready = ShaarInspectorSessionProbe.privatePresentationReady(
        ["allWindowsHidden": true, "documentStates": [changed]], tabID: "fixture")
      #expect(!ready)
    }
    for field in ["hidden", "hiddenOrHasHiddenAncestor", "windowVisible"] {
      var changed = state
      var hierarchy = state["nativeViewHierarchy"] as! [String: Bool]
      hierarchy[field] = true
      changed["nativeViewHierarchy"] = hierarchy
      let ready = ShaarInspectorSessionProbe.privatePresentationReady(
        ["allWindowsHidden": true, "documentStates": [changed]], tabID: "fixture")
      #expect(!ready)
    }
  }

  @Test func missingArgumentsFailBeforeStartingTheEngine() {
    #expect(ShaarFirstTabProbe.run(arguments: []) == 1)
    #expect(
      ShaarFirstTabProbe.run(arguments: [
        "--probe-framework", "/nonexistent/framework",
      ]) == 1)
  }

  @Test func firstTabProbeRequiresItsOwnAppFramework() {
    let app = URL(filePath: "/tmp/Shaar Verification.app")
    let executable = app.appending(path: "Contents/MacOS/ShaarVerification")
    let framework = app.appending(
      path: "Contents/Frameworks/Chromium Framework.framework")
    #expect(ShaarFirstTabProbe.isBundledFramework(framework, for: executable))
    #expect(
      !ShaarFirstTabProbe.isBundledFramework(
        framework, for: URL(filePath: "/tmp/.build/debug/ShaarVerification")))
    #expect(
      !ShaarFirstTabProbe.isBundledFramework(
        URL(filePath: "/tmp/Other.app/Contents/Frameworks/Chromium Framework.framework"),
        for: executable))
  }

  @Test func requestedURLAcceptsNormalizedRootAndRejectsOtherNavigation() {
    let requested = URL(string: "https://example.com")!
    #expect(
      ShaarFirstTabProbe.matchesRequestedURL(
        URL(string: "https://example.com/")!, requested: requested))
    #expect(
      !ShaarFirstTabProbe.matchesRequestedURL(
        URL(string: "https://other.example.com/")!, requested: requested))
    #expect(
      !ShaarFirstTabProbe.matchesRequestedURL(
        URL(string: "https://example.com/other")!, requested: requested))
    #expect(!ShaarFirstTabProbe.matchesRequestedURL(nil, requested: requested))
  }

  @Test func requestedURLMustMatchTheEffectiveOriginPort() {
    let requested = URL(string: "https://example.com")!
    #expect(
      ShaarFirstTabProbe.matchesRequestedURL(
        URL(string: "https://example.com:443/")!, requested: requested))
    #expect(
      !ShaarFirstTabProbe.matchesRequestedURL(
        URL(string: "https://example.com:8443/")!, requested: requested))
  }
}
