// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct ExtensionManagerModelTests {
  @Test func disablingDeveloperModeSupersedesAnUnpackedManifestRead() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try Data(#"{"manifest_version":3,"name":"Example"}"#.utf8)
      .write(to: folder.appending(path: "manifest.json"))
    let runtime = DelayedSiteAccessRuntime()
    let model = ExtensionManagerModel.shared(
      runtime: runtime, preferences: BrowserPreferencesStore(), profileID: UUID())
    model.setDeveloperMode(true)
    runtime.complete(0, json: #"{"schemaVersion":1,"updated":true}"#, code: 0)
    let validation = try #require(model.loadUnpacked(at: folder, tabID: nil))
    model.setDeveloperMode(false)
    runtime.complete(1, json: #"{"schemaVersion":1,"updated":true}"#, code: 0)
    await validation.value
    #expect(!model.developerMode)
    #expect(model.status == nil)
    #expect(runtime.replies.count == 2)
  }

  @Test func siteAccessRequiresAnExactOriginAndReportsEngineRefusal() {
    let runtime = SiteAccessRuntime()
    let profileID = UUID()
    let preferences = BrowserPreferencesStore(
      fileURL: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json"))
    let model = ExtensionManagerModel.shared(
      runtime: runtime, preferences: preferences, profileID: profileID)
    let extensionID = String(repeating: "a", count: 32)

    model.setSiteAccess(
      .onSite, extensionID: extensionID, origin: "https://example.test/path", tabID: nil)
    #expect(runtime.payloads.isEmpty)
    #expect(model.status == ExtensionInstallNotice.siteAccessRefused)

    model.setSiteAccess(
      .onSite, extensionID: extensionID, origin: "https://example.test", tabID: nil)
    #expect(runtime.payloads.count == 1)
    #expect(runtime.payloads[0]["action"] as? String == "setSiteAccess")
    #expect(runtime.payloads[0]["access"] as? String == ExtensionSiteAccess.onSite.rawValue)
    #expect(runtime.payloads[0]["origin"] as? String == "https://example.test")
    #expect(model.status == ExtensionInstallNotice.siteAccessRefused)
  }

  @Test func olderIncognitoFailureCannotReplaceNewerSiteAccessSuccess() {
    let runtime = DelayedSiteAccessRuntime()
    let model = ExtensionManagerModel.shared(
      runtime: runtime,
      preferences: BrowserPreferencesStore(
        fileURL: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")),
      profileID: UUID())
    let extensionID = String(repeating: "a", count: 32)
    model.setIncognitoEnabled(extensionID, enabled: true)
    model.setSiteAccess(
      .onClick, extensionID: extensionID, origin: "https://example.test", tabID: nil)
    runtime.complete(1, json: #"{"schemaVersion":1,"updated":true}"#, code: 0)
    runtime.complete(0, json: nil, code: 1)
    #expect(model.status == nil)
  }

  @Test func staleExtensionActionReplyCannotReplaceLatestNotice() {
    let runtime = SiteAccessRuntime()
    runtime.holdReplies = true
    let profileID = UUID()
    let preferences = BrowserPreferencesStore(
      fileURL: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json"))
    let model = ExtensionManagerModel.shared(
      runtime: runtime, preferences: preferences, profileID: profileID)
    let extensionID = String(repeating: "a", count: 32)
    model.setSiteAccess(
      .onSite, extensionID: extensionID, origin: "https://example.test", tabID: nil)
    model.setIncognitoEnabled(extensionID, enabled: true)
    #expect(runtime.replies.count == 2)
    runtime.replies[1](nil, 1)
    #expect(model.status == ExtensionInstallNotice.privateAccessRefused)
    runtime.replies[0](nil, 1)
    #expect(model.status == ExtensionInstallNotice.privateAccessRefused)
  }

  @Test func staleSettingsReplyCannotReplaceDeveloperModeNotice() {
    let runtime = SiteAccessRuntime()
    runtime.holdReplies = true
    let profileID = UUID()
    let preferences = BrowserPreferencesStore(
      fileURL: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json"))
    let model = ExtensionManagerModel.shared(
      runtime: runtime, preferences: preferences, profileID: profileID)
    let extensionID = String(repeating: "a", count: 32)

    model.setSiteAccess(
      .onSite, extensionID: extensionID, origin: "https://example.test", tabID: nil)
    model.setDeveloperMode(true)
    #expect(runtime.replies.count == 2)
    runtime.replies[1](nil, 0)
    #expect(model.status == ExtensionInstallNotice.developerModeFailed)
    runtime.replies[0](nil, 1)
    #expect(model.status == ExtensionInstallNotice.developerModeFailed)
  }

  @Test func olderDeveloperModeFailureCannotReplaceNewerAccessSuccess() {
    let runtime = DelayedSiteAccessRuntime()
    let profileID = UUID()
    let preferences = BrowserPreferencesStore(
      fileURL: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json"))
    let model = ExtensionManagerModel.shared(
      runtime: runtime, preferences: preferences, profileID: profileID)
    let extensionID = String(repeating: "a", count: 32)

    model.setDeveloperMode(true)
    model.setSiteAccess(
      .onClick, extensionID: extensionID, origin: "https://example.test", tabID: nil)
    runtime.complete(1, json: #"{"schemaVersion":1,"updated":true}"#, code: 0)
    runtime.complete(0, json: nil, code: 1)

    #expect(model.status == nil)
    #expect(!model.developerMode)
    #expect(!preferences.extensionDeveloperMode(for: profileID))
  }

  @Test func startupDeveloperModeCheckRetriesOnceWhenProfileBecomesReadyAndKeepsSettingOn()
    async throws
  {
    let runtime = StartupDeveloperModeRuntime()
    let profileID = UUID()
    let preferences = BrowserPreferencesStore(
      fileURL: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json"))
    preferences.setExtensionDeveloperMode(true, for: profileID)

    let model = ExtensionManagerModel.shared(
      runtime: runtime, preferences: preferences, profileID: profileID)
    #expect(runtime.manageReplies.count == 1)

    // Initial startup check fails before profile is ready: keeps setting ON and shows no banner.
    runtime.completeManage(0, json: nil, code: 0)
    #expect(model.developerMode)
    #expect(preferences.extensionDeveloperMode(for: profileID))
    #expect(model.status == nil)

    // Profile becomes ready (list succeeds) -> triggers one retry, which succeeds.
    runtime.makeProfileReady()
    try #require(await eventually { runtime.manageReplies.count == 2 })
    runtime.completeManage(1, json: #"{"schemaVersion":1,"updated":true}"#, code: 0)

    #expect(model.developerMode)
    #expect(preferences.extensionDeveloperMode(for: profileID))
    #expect(model.status == nil)
  }

  @Test func startupDeveloperModeCheckKeepsSettingOnAndShowsErrorWhenRetryFails() async throws {
    let runtime = StartupDeveloperModeRuntime()
    let profileID = UUID()
    let preferences = BrowserPreferencesStore(
      fileURL: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json"))
    preferences.setExtensionDeveloperMode(true, for: profileID)

    let model = ExtensionManagerModel.shared(
      runtime: runtime, preferences: preferences, profileID: profileID)
    runtime.completeManage(0, json: nil, code: 0)
    #expect(model.developerMode)
    #expect(model.status == nil)

    runtime.makeProfileReady()
    // A refresh can supersede the initial list before its main-actor callback runs.
    model.refresh()
    try #require(await eventually { runtime.manageReplies.count == 2 })
    runtime.completeManage(1, json: nil, code: 0)

    #expect(model.developerMode)
    #expect(preferences.extensionDeveloperMode(for: profileID))
    #expect(model.status == ExtensionInstallNotice.developerModeFailed)
  }

  @Test func userTogglingDeveloperModeRevertsSettingWhenEngineFails() {
    let runtime = StartupDeveloperModeRuntime()
    let profileID = UUID()
    let preferences = BrowserPreferencesStore(
      fileURL: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json"))
    let model = ExtensionManagerModel.shared(
      runtime: runtime, preferences: preferences, profileID: profileID)

    #expect(!model.developerMode)
    model.setDeveloperMode(true)
    #expect(runtime.manageReplies.count == 1)
    runtime.completeManage(0, json: nil, code: 0)

    #expect(!model.developerMode)
    #expect(!preferences.extensionDeveloperMode(for: profileID))
    #expect(model.status == ExtensionInstallNotice.developerModeFailed)
  }

}

@MainActor
private final class StartupDeveloperModeRuntime: ARCShaarRuntime {
  nonisolated(unsafe) var manageReplies: [(String?, Int) -> Void] = []
  nonisolated(unsafe) private var pendingLists: [(String?) -> Void]? = []

  override func manageExtensions(
    forProfileID profileID: String, operation: ARCExtensionManagementOperation,
    extensionID: String?, enabled: Bool, completion: @escaping (String?) -> Void
  ) {
    if operation == .list, pendingLists != nil {
      pendingLists?.append(completion)
    } else {
      completion("[]")
    }
  }

  override func submitExtensionManage(
    forProfileID profileID: String, tabID: String?, payload: [String: Any],
    completion: @escaping (String?, Int) -> Void
  ) {
    manageReplies.append(completion)
  }

  func completeManage(_ index: Int, json: String?, code: Int) {
    manageReplies[index](json, code)
  }

  func makeProfileReady() {
    let replies = pendingLists ?? []
    pendingLists = nil
    for reply in replies { reply("[]") }
  }
}

@MainActor
private final class SiteAccessRuntime: ARCShaarRuntime {
  nonisolated(unsafe) var payloads: [[String: Any]] = []
  nonisolated(unsafe) var replies: [(String?, Int) -> Void] = []
  nonisolated(unsafe) var holdReplies = false

  override func submitExtensionManage(
    forProfileID profileID: String, tabID: String?, payload: [String: Any],
    completion: @escaping (String?, Int) -> Void
  ) {
    payloads.append(payload)
    if holdReplies {
      replies.append(completion)
    } else {
      completion(nil, 1)
    }
  }
}

@MainActor
private final class DelayedSiteAccessRuntime: ARCShaarRuntime {
  nonisolated(unsafe) private(set) var replies: [(String?, Int) -> Void] = []

  override func submitExtensionManage(
    forProfileID profileID: String, tabID: String?, payload: [String: Any],
    completion: @escaping (String?, Int) -> Void
  ) {
    replies.append(completion)
  }

  func complete(_ index: Int, json: String?, code: Int) {
    replies[index](json, code)
  }
}
