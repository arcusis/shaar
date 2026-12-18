// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Foundation
import SwiftUI
import Testing

@testable import ArcusisBrowser

/// The Mac App Store build never adds extensions (#3827); the Developer ID build is unchanged.
@MainActor struct AppStoreExtensionInstallTests {
  @Test func appStoreModelRefusesDeveloperModeWithoutAskingTheEngine() {
    let runtime = RecordingManageRuntime()
    let preferences = Self.preferences()
    let model = ExtensionManagerModel.shared(
      runtime: runtime, preferences: preferences, profileID: UUID(), channel: .appStore)
    var reply: ExtensionManageReply?

    model.setDeveloperMode(true) { reply = $0 }

    #expect(!model.allowsInstalls)
    #expect(reply == .failed)
    #expect(!model.developerMode)
    #expect(!preferences.extensionDeveloperMode(for: model.profileID))
    #expect(model.status == ExtensionInstallNotice.installsUnavailable)
    #expect(runtime.actions.isEmpty)
  }

  @Test func appStoreModelRefusesUnpackedFoldersWithoutAskingTheEngine() throws {
    let folder = try Self.manifestFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = RecordingManageRuntime()
    let preferences = Self.preferences()
    let profileID = UUID()
    preferences.setExtensionDeveloperMode(true, for: profileID)
    let model = ExtensionManagerModel.shared(
      runtime: runtime, preferences: preferences, profileID: profileID, channel: .appStore)

    model.loadUnpacked(at: folder, tabID: UUID())

    #expect(!model.developerMode)
    #expect(model.status == ExtensionInstallNotice.installsUnavailable)
    #expect(runtime.actions.isEmpty)
  }

  @Test func developerIDModelStillRestoresDeveloperModeAndLoadsUnpackedFolders() throws {
    let folder = try Self.manifestFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let updated = #"{"schemaVersion":1,"updated":true}"#
    let runtime = RecordingManageRuntime(replies: [(updated, 0), (updated, 0), (updated, 0)])
    let preferences = Self.preferences()
    let profileID = UUID()
    preferences.setExtensionDeveloperMode(true, for: profileID)
    let model = ExtensionManagerModel.shared(
      runtime: runtime, preferences: preferences, profileID: profileID, channel: .developerID)

    #expect(model.allowsInstalls)
    #expect(model.developerMode)
    #expect(runtime.actions == ["setDeveloperMode"])
    model.loadUnpacked(at: folder, tabID: nil)
    #expect(runtime.actions == ["setDeveloperMode", "setDeveloperMode", "loadUnpacked"])
    #expect(model.status == nil)
  }

  @Test func previewModelsFollowTheirChannel() {
    let appStore = ExtensionManagerModel(
      profileID: UUID(), extensions: [], developerMode: true, channel: .appStore)
    let developerID = ExtensionManagerModel(
      profileID: UUID(), extensions: [], developerMode: true, channel: .developerID)

    #expect(!appStore.allowsInstalls)
    #expect(!appStore.developerMode)
    #expect(developerID.allowsInstalls)
    #expect(developerID.developerMode)
  }

  @Test func onlyTheDeveloperIDBuildKeepsAGlobalExtensionCatalog() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let workspace = try BrowserWorkspaceStore(
      file: WorkspaceFile(
        url: root.appending(path: "workspace.json"),
        legacySessionURL: root.appending(path: "session.json")))
    let preferences = BrowserPreferencesStore(fileURL: root.appending(path: "preferences.json"))
    func make(_ channel: DistributionChannel) -> SharedExtensionSettingsModel? {
      SharedExtensionSettingsModel.make(
        runtime: ARCShaarRuntime(), dataDirectory: root, workspace: workspace,
        preferences: preferences, channel: channel)
    }

    #expect(make(.appStore) == nil)
    #expect(make(.developerID) != nil)
  }

  @Test func settingsShowTheNoticeOnlyInPlaceOfAddControlsInTheAppStoreBuild() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for channel in DistributionChannel.allCases {
      let model = ExtensionManagerModel(
        profileID: UUID(), extensions: [], developerMode: true, channel: channel)
      let url = root.appending(path: "\(channel.rawValue).png")
      _ = try VisualCapture.renderOffscreen(
        ProfileExtensionsSection(model: model, onAddExtensions: {})
          .padding(16)
          .frame(width: 420, height: 360, alignment: .top)
          .background(Color(nsColor: .windowBackgroundColor)),
        size: NSSize(width: 420, height: 360), appearance: .aqua, to: url)
      let text = try VisualTextRecognition.lines(in: url).joined(separator: " ")
      let installs = channel.allowsExtensionInstalls
      #expect(text.contains("Add Extensions") == installs, "\(channel): \(text)")
      #expect(text.contains("Developer mode") == installs, "\(channel): \(text)")
      #expect(text.contains("Mac App Store") == !installs, "\(channel): \(text)")
      #expect(text.contains("Extensions you add") == installs, "\(channel): \(text)")
    }
  }

  @Test func appStoreEngineDeclinesInstallsBeforeAnyConsentSheet() throws {
    for kind in [ExtensionInstallKind.install, .repair] {
      let harness = try InstallRequestHarness(channel: .appStore)
      defer { harness.close() }

      harness.request(kind, id: "\(kind.rawValue)-1")

      #expect(harness.runtime.resolved.map(\.accepted) == [false], "\(kind)")
      #expect(harness.runtime.resolved.map(\.id) == ["\(kind.rawValue)-1"], "\(kind)")
      #expect(harness.store.sheet == nil, "\(kind)")
      #expect(harness.engine.notice == ExtensionInstallNotice.installsUnavailable, "\(kind)")
    }
  }

  @Test func appStoreEngineStillAsksAboutInstalledExtensions() throws {
    for kind in [ExtensionInstallKind.permissions, .reenable] {
      let harness = try InstallRequestHarness(channel: .appStore)
      defer { harness.close() }

      harness.request(kind, id: "managed-1")

      #expect(harness.runtime.resolved.isEmpty, "\(kind)")
      #expect(harness.store.sheet?.id == "install-managed-1", "\(kind)")
      #expect(harness.engine.notice != ExtensionInstallNotice.installsUnavailable, "\(kind)")
    }
  }

  @Test func developerIDEngineStillShowsTheInstallConsentSheet() throws {
    let harness = try InstallRequestHarness(channel: .developerID)
    defer { harness.close() }

    harness.request(.install, id: "install-1")

    #expect(harness.runtime.resolved.isEmpty)
    #expect(harness.store.sheet?.id == "install-install-1")
    #expect(harness.engine.notice != ExtensionInstallNotice.installsUnavailable)
  }

  @Test func removalMessageOnlyPointsToTheWebStoreWhenInstallsAreAllowed() {
    let item = ManagedExtension(
      id: String(repeating: "a", count: 32), name: "Example", version: "1.0", description: "",
      enabled: true, mayDisable: true, permissions: [], hostPermissions: [])
    func message(_ channel: DistributionChannel) -> String {
      ExtensionDetails(
        model: ExtensionManagerModel(profileID: UUID(), extensions: [item], channel: channel),
        item: item, back: {}
      ).removalMessage
    }

    #expect(message(.appStore) == "Its data in this profile is deleted.")
    #expect(message(.developerID).contains("Chrome Web Store"))
    #expect(
      BrowserLocalization.string(
        "Its data in this profile is deleted.", table: "Settings", language: .hebrew)
        == "הנתונים שלו בפרופיל הזה יימחקו.")
  }

  @Test func unavailableNoticeIsTranslated() {
    #expect(
      BrowserLocalization.string(
        "Adding extensions isn't available in the Mac App Store version of Shaar.",
        table: "Settings", language: .english)
        == "Adding extensions isn't available in the Mac App Store version of Shaar.")
    #expect(
      BrowserLocalization.string(
        "Adding extensions isn't available in the Mac App Store version of Shaar.",
        table: "Settings", language: .hebrew)
        == "הוספת תוספים אינה זמינה בגרסת Mac App Store של Shaar.")
  }

  private static func preferences() -> BrowserPreferencesStore {
    BrowserPreferencesStore(
      fileURL: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json"))
  }

  private static func manifestFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(#"{"manifest_version":3,"name":"Probe"}"#.utf8)
      .write(to: folder.appending(path: "manifest.json"))
    return folder
  }
}

private final class RecordingManageRuntime: ARCShaarRuntime {
  var replies: [(String?, Int)]
  var actions: [String] = []

  init(replies: [(String?, Int)] = []) {
    self.replies = replies
    super.init()
  }

  override func submitExtensionManage(
    forProfileID profileID: String, tabID: String?, payload: [String: Any],
    completion: @escaping (String?, Int) -> Void
  ) {
    actions.append(payload["action"] as? String ?? "")
    let reply = replies.isEmpty ? (nil, 1) : replies.removeFirst()
    completion(reply.0, reply.1)
  }
}

private final class RecordingInstallRuntime: ARCChromiumRuntime {
  var resolved: [(id: String, accepted: Bool)] = []

  override func resolveInstallRequestID(_ requestID: String, accepted: Bool) {
    resolved.append((requestID, accepted))
  }
}

/// A window whose engine receives install requests the way the Chromium runtime sends them.
@MainActor private struct InstallRequestHarness {
  let runtime = RecordingInstallRuntime()
  let store = BrowserStore()
  let engine: BrowserEngine

  init(channel: DistributionChannel) throws {
    store.perform(.open(URL(string: "https://chromewebstore.google.com/detail/example")!))
    let events = BrowserRuntimeEvents(runtime: runtime)
    engine = try BrowserEngine(events: events, store: store, distributionChannel: channel)
    engine.memoryPressureSource?.cancel()
    engine.memoryPressureSource = nil
    engine.reconcile()
    let tab = try #require(store.session.selectedSpace.selectedTab)
    _ = events.router.bindTab(tab.id.uuidString, windowID: engine.windowID)
  }

  func request(_ kind: ExtensionInstallKind, id: String) {
    guard let tab = store.session.selectedSpace.selectedTab else { return }
    runtime.onInstallRequest?([
      "requestId": id,
      "windowID": engine.windowID,
      "profileID": store.session.selectedSpace.profileID.uuidString,
      "tabID": tab.id.uuidString,
      "sourceURL": tab.url.absoluteString,
      "id": String(repeating: "a", count: 32),
      "name": "Example",
      "version": "1.0",
      "type": kind.rawValue,
      "permissions": ["storage"],
      "permissionsComplete": true,
    ])
  }

  func close() {
    engine.suspensionTask?.cancel()
  }
}
