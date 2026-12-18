// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

/// Host wiring for engine features: Save Page As follows the engine's support, and the global
/// extension model hears the engine's install results.
@Suite @MainActor
struct EngineFeatureHostTests {
  @Test func savePageFollowsTheEngineAndNeverSavesFromAHiddenHost() throws {
    let fixture = try EngineFeatureHostFixture()
    defer { fixture.cleanUp() }
    #expect(!fixture.host.canPerform(.savePage))

    fixture.runtime.savePageSupported = true
    #expect(fixture.host.canPerform(.savePage))

    // A hidden host has no window to attach the save panel to, so nothing is saved.
    fixture.host.perform(.savePage)
    #expect(fixture.runtime.savedPages == 0)
    #expect(SavePageCommand.failureMessage == "Could not save the page")
  }

  @Test func engineInstallResultsReachTheGlobalExtensionModel() async throws {
    let fixture = try EngineFeatureHostFixture()
    defer { fixture.cleanUp() }
    let extensionID = String(repeating: "b", count: 32)
    let catalog: [String: Any] = [
      "schemaVersion": 2, "intents": [["id": extensionID, "approvedVersion": "1.0"]],
    ]
    try JSONSerialization.data(withJSONObject: catalog)
      .write(to: fixture.root.appending(path: "shared-extensions.json"))
    let model = try #require(
      SharedExtensionSettingsModel.make(
        runtime: fixture.runtime, dataDirectory: fixture.root, workspace: fixture.host.workspace,
        preferences: BrowserPreferencesStore(fileURL: fixture.root.appending(path: "prefs.json"))))
    await model.reload()
    let profile = try #require(fixture.host.workspace.workspace.catalog.profiles.first?.id)
    #expect(model.rows.first?.profiles[profile]?.failed == false)

    fixture.runtime.onSharedExtensionInstallFinished?(profile.uuidString, extensionID, false)
    await model.refresh(profileID: profile)
    #expect(model.rows.first?.profiles[profile]?.failed == true)

    // A result for a profile ID the browser cannot read is dropped.
    fixture.runtime.onSharedExtensionInstallFinished?("not-a-profile", extensionID, true)
    await model.refresh(profileID: profile)
    #expect(model.rows.first?.profiles[profile]?.failed == true)
  }
}

@MainActor
private final class EngineFeatureHostFixture {
  let root = FileManager.default.temporaryDirectory.appending(path: "engine-feature-\(UUID())")
  let runtime = EngineFeatureRuntime()
  let host: NativeBrowserHost

  init() throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    var session = BrowserSession.fresh()
    _ = session.open(URL(string: "https://localhost:3000/page")!)
    let file = WorkspaceFile(
      url: root.appending(path: "workspace.json"),
      legacySessionURL: root.appending(path: "session.json"))
    let workspace = try BrowserWorkspaceStore(file: file, initialSession: session)
    host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
      presentation: .hiddenProbe, usesPrimaryWindow: false, keyWindow: { nil })
    try host.restore()
  }

  func cleanUp() {
    host.detach()
    for window in runtime.windows.values { window.close() }
    try? FileManager.default.removeItem(at: root)
  }
}

private final class EngineFeatureRuntime: ARCShaarRuntime, @unchecked Sendable {
  var windows: [String: NSWindow] = [:]
  var savePageSupported = false
  var savedPages = 0

  override func supportsSavePage() -> Bool { savePageSupported }

  override func savePage(
    tabID: String, windowID: String, profileID: String, to fileURL: URL,
    format: ARCSavePageFormat
  ) -> Bool {
    savedPages += 1
    return true
  }

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    completion(nil)
  }

  /// Every profile lists no extensions.
  override func submitExtensionsOperation(
    _ operation: UInt32, profileID: String, argumentsJSON: Data,
    completion: @escaping (Data?, Int) -> Void
  ) {
    completion(Data(#"{"schemaVersion":1,"extensions":[]}"#.utf8), 0)
  }

  override func isWindowOpenID(_ windowID: String) -> Bool { windows[windowID] != nil }

  override func createWindowID(_ windowID: String) throws {
    MainActor.assumeIsolated {
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720),
        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      windows[windowID] = window
    }
  }

  override func window(forID windowID: String) -> NSWindow? { windows[windowID] }

  override func hostView(forWindowID windowID: String) -> NSView? {
    MainActor.assumeIsolated { windows[windowID]?.contentView }
  }
}
