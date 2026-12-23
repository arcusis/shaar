// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Foundation
import ShaarEngineABI
import SwiftUI
import Testing

@testable import ArcusisBrowser

actor SettingsExtensionsTransport: ShaarExtensionsTransport {
  var calls: [(UUID, ShaarExtensionsOperation, Data)] = []
  let profiles: [UUID: Bool]
  let missing: Set<UUID>
  let rejectManage: Bool
  let rejectList: Bool
  let globalSet: GlobalSetBehavior

  /// How the engine answers the global-set operation.
  enum GlobalSetBehavior: Sendable {
    case applies
    case unsupported
    case fails
  }

  init(
    profiles: [UUID: Bool], missing: Set<UUID> = [], rejectManage: Bool = false,
    rejectList: Bool = false, globalSet: GlobalSetBehavior = .applies
  ) {
    self.profiles = profiles
    self.missing = missing
    self.rejectManage = rejectManage
    self.rejectList = rejectList
    self.globalSet = globalSet
  }

  /// Every global-set request, decoded in call order.
  var globalSetRequests: [(profile: UUID, action: String, extensionID: String?, ids: [String])] {
    calls.filter { $0.1 == .setGlobal }.compactMap { call in
      guard let body = try? JSONSerialization.jsonObject(with: call.2) as? [String: Any],
        let action = body["action"] as? String, let ids = body["extensionIds"] as? [String]
      else { return nil }
      return (call.0, action, body["extensionId"] as? String, ids)
    }
  }

  private func answerGlobalSet(_ arguments: Data) throws -> Data {
    switch globalSet {
    case .unsupported:
      throw ShaarExtensionsAdapterError.unsupportedEngine
    case .fails:
      throw NSError(domain: "ShaarTestError", code: 43)
    case .applies:
      let body = try JSONSerialization.jsonObject(with: arguments) as? [String: Any]
      let ids = body?["extensionIds"] as? [String] ?? []
      let reply: [String: Any] = [
        "schemaVersion": 1, "applied": true, "globalExtensionIds": ids,
      ]
      return try JSONSerialization.data(withJSONObject: reply)
    }
  }

  func submitExtensions(
    profileID: UUID, operation: ShaarExtensionsOperation, arguments: Data
  ) async throws -> Data {
    calls.append((profileID, operation, arguments))
    if operation == .setGlobal { return try answerGlobalSet(arguments) }
    if operation == .manage && rejectManage {
      throw NSError(
        domain: "ShaarTestError", code: 42,
        userInfo: [NSLocalizedDescriptionKey: "Raw English engine failure"])
    }
    if operation == .list {
      if rejectList {
        throw NSError(
          domain: "ShaarTestError", code: 42,
          userInfo: [NSLocalizedDescriptionKey: "Raw English engine failure"])
      }
      if missing.contains(profileID) {
        return Data(#"{"schemaVersion":1,"extensions":[]}"#.utf8)
      }
      let enabled = profiles[profileID] == true ? "true" : "false"
      return Data(
        #"{"schemaVersion":1,"extensions":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","name":"Example","version":"1.2","enabled":\#(enabled),"mayDisable":true,"incognitoEnabled":false,"source":4,"fromWebStore":true}]}"#
          .utf8)
    }
    if operation == .manage, Self.action(of: arguments) == "uninstall" {
      return Data(#"{"schemaVersion":1,"removed":true}"#.utf8)
    }
    return Data(#"{"schemaVersion":1,"updated":true}"#.utf8)
  }

  private static func action(of arguments: Data) -> String? {
    (try? JSONSerialization.jsonObject(with: arguments) as? [String: Any])?["action"] as? String
  }
}

private actor DelayedSettingsExtensionsTransport: ShaarExtensionsTransport {
  private var firstListStarted = false
  private var firstListWaiter: CheckedContinuation<Void, Never>?
  private var firstListReply: CheckedContinuation<Data, Never>?
  private var listCount = 0

  func submitExtensions(
    profileID: UUID, operation: ShaarExtensionsOperation, arguments: Data
  ) async throws -> Data {
    if operation == .setGlobal { throw ShaarExtensionsAdapterError.unsupportedEngine }
    guard operation == .list else { return Data(#"{"schemaVersion":1,"updated":true}"#.utf8) }
    listCount += 1
    if listCount == 1 {
      firstListStarted = true
      firstListWaiter?.resume()
      firstListWaiter = nil
      return await withCheckedContinuation { firstListReply = $0 }
    }
    return Self.list(enabled: false)
  }

  func waitForFirstList() async {
    guard !firstListStarted else { return }
    await withCheckedContinuation { firstListWaiter = $0 }
  }

  func releaseFirstList() {
    firstListReply?.resume(returning: Self.list(enabled: true))
    firstListReply = nil
  }

  private static func list(enabled: Bool) -> Data {
    Data(
      #"{"schemaVersion":1,"extensions":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","name":"Example","version":"1.2","enabled":\#(enabled),"mayDisable":true,"incognitoEnabled":false,"source":4,"fromWebStore":true}]}"#
        .utf8)
  }
}

private actor CancelledManageSettingsTransport: ShaarExtensionsTransport {
  func submitExtensions(
    profileID: UUID, operation: ShaarExtensionsOperation, arguments: Data
  ) async throws -> Data {
    if operation == .list {
      return Data(
        #"{"schemaVersion":1,"extensions":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","name":"Example","version":"1.2","enabled":true,"mayDisable":true,"incognitoEnabled":false,"source":4,"fromWebStore":true}]}"#
          .utf8)
    }
    throw CancellationError()
  }
}

private actor DelayedReconcileExtensionsTransport: ShaarExtensionsTransport {
  private var firstManageStarted = false
  private var firstManageWaiter: CheckedContinuation<Void, Never>?
  private var firstManageReply: CheckedContinuation<Data, Never>?
  private var manageCount = 0

  func submitExtensions(
    profileID: UUID, operation: ShaarExtensionsOperation, arguments: Data
  ) async throws -> Data {
    if operation == .setGlobal { throw ShaarExtensionsAdapterError.unsupportedEngine }
    if operation == .list {
      return Data(#"{"schemaVersion":1,"extensions":[]}"#.utf8)
    }
    manageCount += 1
    if manageCount == 1 {
      firstManageStarted = true
      firstManageWaiter?.resume()
      firstManageWaiter = nil
      return await withCheckedContinuation { firstManageReply = $0 }
    }
    return Data(#"{"schemaVersion":1,"installed":true}"#.utf8)
  }

  func waitForFirstManage() async {
    guard !firstManageStarted else { return }
    await withCheckedContinuation { firstManageWaiter = $0 }
  }

  func releaseFirstAsQueued() {
    firstManageReply?.resume(returning: Data(#"{"schemaVersion":1,"queued":true}"#.utf8))
    firstManageReply = nil
  }
}

/// Answers a shared-home install with `queued`, as the engine does while it downloads the
/// extension. `installed` holds the profiles whose list shows the extension.
private actor QueuedInstallTransport: ShaarExtensionsTransport {
  private var installed: Set<UUID>
  private var report: (@Sendable (UUID) async -> Void)?

  init(installed: Set<UUID>) { self.installed = installed }

  func finishInstall(in profileID: UUID) { installed.insert(profileID) }

  /// Reports an install result for the profile before the install request returns `queued`.
  func reportBeforeReplying(_ report: @escaping @Sendable (UUID) async -> Void) {
    self.report = report
  }

  func submitExtensions(
    profileID: UUID, operation: ShaarExtensionsOperation, arguments: Data
  ) async throws -> Data {
    switch operation {
    case .setGlobal:
      throw ShaarExtensionsAdapterError.unsupportedEngine
    case .list where installed.contains(profileID):
      return Data(
        #"{"schemaVersion":1,"extensions":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","name":"Example","version":"1.2","enabled":true,"mayDisable":true,"incognitoEnabled":false,"source":4,"fromWebStore":true}]}"#
          .utf8)
    case .list:
      return Data(#"{"schemaVersion":1,"extensions":[]}"#.utf8)
    default:
      await report?(profileID)
      return Data(#"{"schemaVersion":1,"queued":true}"#.utf8)
    }
  }
}

/// The engine can report an install result before its "queued" reply reaches the app (an invalid
/// download URL or an offline profile fails at once). This transport reports the result first.
private actor ResultBeforeReplyTransport: ShaarExtensionsTransport {
  private var report: (@Sendable (UUID) async -> Void)?
  private(set) var installRequests = 0

  func reportBeforeReplying(_ report: @escaping @Sendable (UUID) async -> Void) {
    self.report = report
  }

  func submitExtensions(
    profileID: UUID, operation: ShaarExtensionsOperation, arguments: Data
  ) async throws -> Data {
    switch operation {
    case .setGlobal:
      throw ShaarExtensionsAdapterError.unsupportedEngine
    case .list:
      return Data(#"{"schemaVersion":1,"extensions":[]}"#.utf8)
    default:
      installRequests += 1
      await report?(profileID)
      return Data(#"{"schemaVersion":1,"queued":true}"#.utf8)
    }
  }
}

@Suite("Shared extension Settings")
struct SharedExtensionSettingsTests {
  @MainActor private func queuedInstallModel(
    transport: QueuedInstallTransport, profiles: [UUID: String]
  ) throws -> (SharedExtensionSettingsModel, URL) {
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    try Data(
      #"{"schemaVersion":2,"intents":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","approvedVersion":"1.2"}]}"#
        .utf8
    ).write(to: file)
    let adapter = ShaarExtensionsAdapter(shaar: transport)
    let home = try ShaarExtensionHome(fileURL: file, adapter: adapter)
    let model = SharedExtensionSettingsModel(
      home: home, adapter: adapter, profiles: { profiles })
    return (model, file)
  }

  @Test @MainActor func engineInstallFailureEndsInstalling() async throws {
    let profileID = UUID()
    let extensionID = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    let transport = QueuedInstallTransport(installed: [])
    let (model, file) = try queuedInstallModel(
      transport: transport, profiles: [profileID: "Work"])
    defer { try? FileManager.default.removeItem(at: file) }

    await model.reconcile(profileID: profileID)
    #expect(model.rows.first?.profiles[profileID]?.pending == true)

    await model.installFinished(extensionID: extensionID, profileID: profileID, installed: false)
    #expect(model.rows.first?.profiles[profileID]?.pending == false)
    #expect(model.rows.first?.profiles[profileID]?.failed == true)

    // The next reconcile queues the install again.
    await model.reconcile(profileID: profileID)
    #expect(model.rows.first?.profiles[profileID]?.pending == true)
    #expect(model.rows.first?.profiles[profileID]?.failed == false)
  }

  @Test @MainActor func engineInstallSuccessShowsTheInstalledCopy() async throws {
    let first = UUID()
    let second = UUID()
    let extensionID = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    let transport = QueuedInstallTransport(installed: [first])
    let (model, file) = try queuedInstallModel(
      transport: transport, profiles: [first: "Work", second: "Personal"])
    defer { try? FileManager.default.removeItem(at: file) }

    await model.reload()
    await model.reconcile(profileID: second)
    #expect(model.rows.first?.profiles[second]?.pending == true)

    await transport.finishInstall(in: second)
    await model.installFinished(extensionID: extensionID, profileID: second, installed: true)
    let state = try #require(model.rows.first?.profiles[second])
    #expect(state.enabled == true)
    #expect(state.pending == false)
    #expect(state.failed == false)
    #expect(model.rows.first?.profiles[first]?.enabled == true)
  }

  @Test @MainActor func aFailureReportedBeforeTheQueuedReplyStaysFailed() async throws {
    let profileID = UUID()
    let extensionID = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    let transport = ResultBeforeReplyTransport()
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    try Data(
      #"{"schemaVersion":2,"intents":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","approvedVersion":"1.2"}]}"#
        .utf8
    ).write(to: file)
    let adapter = ShaarExtensionsAdapter(shaar: transport)
    let home = try ShaarExtensionHome(fileURL: file, adapter: adapter)
    let model = SharedExtensionSettingsModel(
      home: home, adapter: adapter, profiles: { [profileID: "Work"] })
    await transport.reportBeforeReplying { profile in
      await model.recordInstallResult(
        extensionID: extensionID, profileID: profile, installed: false)
    }

    await model.reconcile(profileID: profileID)
    #expect(await transport.installRequests == 1)
    let state = try #require(model.rows.first?.profiles[profileID])
    #expect(state.pending == false)
    #expect(state.failed == true)
  }

  @Test @MainActor func aFailureReportedBeforeThePromoteReplyStaysFailed() async throws {
    let first = UUID()
    let second = UUID()
    let extensionID = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    let transport = QueuedInstallTransport(installed: [first])
    let (model, file) = try queuedInstallModel(
      transport: transport, profiles: [first: "Work", second: "Personal"])
    defer { try? FileManager.default.removeItem(at: file) }
    await transport.reportBeforeReplying { profile in
      guard profile == second else { return }
      await model.recordInstallResult(
        extensionID: extensionID, profileID: profile, installed: false)
    }

    _ = try await model.recordApprovedInstall(id: extensionID, version: "1.2")
    let state = try #require(model.rows.first?.profiles[second])
    #expect(state.pending == false)
    #expect(state.failed == true)
    #expect(model.rows.first?.profiles[first]?.enabled == true)
  }

  @Test @MainActor func staleReconcileCannotReplaceNewerProfileResult() async throws {
    let profileID = UUID()
    let extensionID = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    try Data(
      #"{"schemaVersion":2,"intents":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","approvedVersion":"1.2"}]}"#
        .utf8
    ).write(to: file)
    let transport = DelayedReconcileExtensionsTransport()
    let adapter = ShaarExtensionsAdapter(shaar: transport)
    let home = try ShaarExtensionHome(fileURL: file, adapter: adapter)
    let model = SharedExtensionSettingsModel(
      home: home, adapter: adapter, profiles: { [profileID: "Work"] })
    await model.reload()

    let older = Task { await model.reconcile(profileID: profileID) }
    await transport.waitForFirstManage()
    await model.reconcile(profileID: profileID)
    #expect(model.rows.first?.profiles[profileID]?.pending == false)

    await transport.releaseFirstAsQueued()
    await older.value
    #expect(model.rows.first?.id == extensionID)
    #expect(model.rows.first?.profiles[profileID]?.pending == false)
    #expect(model.rows.first?.profiles[profileID]?.failed == false)
  }

  @Test @MainActor func olderExtensionReloadCannotReplaceNewerState() async throws {
    let profileID = UUID()
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    try Data(
      #"{"schemaVersion":2,"intents":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","approvedVersion":"1.2"}]}"#
        .utf8
    ).write(to: file)
    let transport = DelayedSettingsExtensionsTransport()
    let adapter = ShaarExtensionsAdapter(shaar: transport)
    let home = try ShaarExtensionHome(fileURL: file, adapter: adapter)
    let model = SharedExtensionSettingsModel(
      home: home, adapter: adapter, profiles: { [profileID: "Work"] })

    let olderReload = Task { await model.reload() }
    await transport.waitForFirstList()
    await model.reload()
    #expect(model.rows.first?.profiles[profileID]?.enabled == false)

    await transport.releaseFirstList()
    await olderReload.value
    #expect(model.rows.first?.profiles[profileID]?.enabled == false)
  }

  @Test @MainActor func failedToggleShowsLocalizedActionableError() async throws {
    let profileID = UUID()
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let transport = SettingsExtensionsTransport(
      profiles: [profileID: true], rejectManage: true)
    let adapter = ShaarExtensionsAdapter(shaar: transport)
    let home = try ShaarExtensionHome(fileURL: file, adapter: adapter)
    _ = try await home.recordApprovedInstall(
      "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", approvedVersion: "1.2", profileIDs: [profileID])
    let model = SharedExtensionSettingsModel(
      home: home, adapter: adapter, profiles: { [profileID: "Work"] })
    await model.reload()
    let row = try #require(model.rows.first)

    await model.setEnabled(false, extensionID: row.id, profileID: profileID)
    #expect(model.rows.first?.profiles[profileID]?.enabled == true)
    #expect(model.error == SettingsL10n.string("Could not update the extension. Try again."))
  }

  @Test @MainActor func cancelledToggleDoesNotShowFailure() async throws {
    let profileID = UUID()
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    try Data(
      #"{"schemaVersion":2,"intents":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","approvedVersion":"1.2"}]}"#
        .utf8
    ).write(to: file)
    let transport = CancelledManageSettingsTransport()
    let adapter = ShaarExtensionsAdapter(shaar: transport)
    let home = try ShaarExtensionHome(fileURL: file, adapter: adapter)
    let model = SharedExtensionSettingsModel(
      home: home, adapter: adapter, profiles: { [profileID: "Work"] })
    await model.reload()
    let row = try #require(model.rows.first)

    let toggle = Task { @MainActor in
      await model.setEnabled(false, extensionID: row.id, profileID: profileID)
    }
    toggle.cancel()
    await toggle.value

    #expect(model.error == nil)
  }

  @Test @MainActor func cancelledReconcileDoesNotStartExtensionRequests() async throws {
    let profileID = UUID()
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    try Data(
      #"{"schemaVersion":2,"intents":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","approvedVersion":"1.2"}]}"#
        .utf8
    ).write(to: file)
    let transport = SettingsExtensionsTransport(profiles: [profileID: true])
    let adapter = ShaarExtensionsAdapter(shaar: transport)
    let home = try ShaarExtensionHome(fileURL: file, adapter: adapter)
    let model = SharedExtensionSettingsModel(
      home: home, adapter: adapter, profiles: { [profileID: "Work"] })

    let reconcile = Task { @MainActor in await model.reconcile(profileID: profileID) }
    reconcile.cancel()
    await reconcile.value

    let calls = await transport.calls
    #expect(calls.isEmpty)
  }

  @Test @MainActor func listFailureExplainsWhyExtensionsAreMissing() async throws {
    let profileID = UUID()
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let transport = SettingsExtensionsTransport(profiles: [:], rejectList: true)
    let adapter = ShaarExtensionsAdapter(shaar: transport)
    let home = try ShaarExtensionHome(fileURL: file, adapter: adapter)
    let model = SharedExtensionSettingsModel(
      home: home, adapter: adapter, profiles: { [profileID: "Work"] })

    await model.reload()
    #expect(model.rows.isEmpty)
    #expect(model.error == SettingsL10n.string("Could not load extensions. Try again."))
  }

  @Test @MainActor func extensionNamesFollowTheSelectedLanguageOrder() {
    let rows = [
      SharedExtensionSettingsRow(id: "english", name: "A", version: "1", profiles: [:]),
      SharedExtensionSettingsRow(id: "hebrew", name: "אב", version: "1", profiles: [:]),
    ]
    #expect(
      SharedExtensionSettingsModel.sortedRows(rows, language: .hebrew).map(\.id)
        == ["hebrew", "english"])
    #expect(
      SharedExtensionSettingsModel.sortedRows(rows, language: .english).map(\.id)
        == ["english", "hebrew"])
  }

  @Test @MainActor func oneInstallHasIndependentProfileToggles() async throws {
    let first = UUID()
    let second = UUID()
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let transport = SettingsExtensionsTransport(profiles: [first: true, second: false])
    let adapter = ShaarExtensionsAdapter(shaar: transport)
    let home = try ShaarExtensionHome(fileURL: file, adapter: adapter)
    _ = try await home.recordApprovedInstall(
      "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", approvedVersion: "1.2", profileIDs: [first])
    let model = SharedExtensionSettingsModel(
      home: home, adapter: adapter, profiles: { [first: "Work", second: "Personal"] })

    await model.reload()
    let row = try #require(model.rows.first)
    #expect(model.rows.count == 1)
    #expect(row.name == "Example")
    #expect(row.profiles[first]?.enabled == true)
    #expect(row.profiles[second]?.enabled == false)
    let listsBefore = await transport.calls.count { $0.1 == .list }
    await model.setEnabled(true, extensionID: row.id, profileID: second)
    let calls = await transport.calls
    // Only the profile that changed is listed again.
    #expect(calls.count { $0.1 == .list } == listsBefore + 1)
    let mutations = calls.filter { call in
      guard call.1 == .manage,
        let args = try? JSONSerialization.jsonObject(with: call.2) as? [String: Any]
      else { return false }
      return args["action"] as? String == "setEnabled"
    }
    #expect(mutations.count == 1)
    #expect(mutations.first?.0 == second)
  }

  @Test @MainActor func failedProfileInstallRemainsVisible() async throws {
    let first = UUID()
    let second = UUID()
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let transport = SettingsExtensionsTransport(
      profiles: [first: true, second: false], missing: [second])
    let adapter = ShaarExtensionsAdapter(shaar: transport)
    let home = try ShaarExtensionHome(fileURL: file, adapter: adapter)
    let model = SharedExtensionSettingsModel(
      home: home, adapter: adapter, profiles: { [first: "Work", second: "Personal"] })
    let result = try await model.recordApprovedInstall(
      id: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", version: "1.2")
    #expect(result.failed == [first, second])
    #expect(model.rows.count == 1)
    #expect(model.rows[0].profiles[first]?.enabled == true)
    #expect(model.rows[0].profiles[second]?.failed == true)
  }

  @Test @MainActor func sharedSectionLaysOutInstalledAndFailedProfiles() async throws {
    let installedProfile = UUID()
    let failedProfile = UUID()
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let transport = SettingsExtensionsTransport(
      profiles: [installedProfile: true], missing: [failedProfile])
    let adapter = ShaarExtensionsAdapter(shaar: transport)
    let home = try ShaarExtensionHome(fileURL: file, adapter: adapter)
    let model = SharedExtensionSettingsModel(
      home: home, adapter: adapter,
      profiles: { [installedProfile: "Work", failedProfile: "Personal"] })
    _ = try await model.recordApprovedInstall(
      id: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", version: "1.2")

    let host = NSHostingView(
      rootView: ProfileExtensionsSection(model: nil, sharedModel: model, onAddExtensions: {}))
    host.frame = NSRect(x: 0, y: 0, width: 440, height: 250)
    host.layoutSubtreeIfNeeded()

    #expect(model.rows.first?.profiles[installedProfile]?.enabled == true)
    #expect(model.rows.first?.profiles[failedProfile]?.failed == true)
    #expect(host.fittingSize.width > 0)
    #expect(host.fittingSize.height > 0)
  }

  @Test @MainActor func webStoreInstallsAreNotAdoptedAsGlobal() async throws {
    let first = UUID()
    let second = UUID()
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let transport = SettingsExtensionsTransport(
      profiles: [first: true, second: true], missing: [second])
    let adapter = ShaarExtensionsAdapter(shaar: transport)
    let home = try ShaarExtensionHome(fileURL: file, adapter: adapter)
    let model = SharedExtensionSettingsModel(
      home: home, adapter: adapter, profiles: { [first: "Personal", second: "Work"] })

    await model.reconcileAllProfiles()
    await model.reconcileLoadedProfiles([first, second])
    #expect(await home.extensionIDs.isEmpty)
    #expect(model.rows.isEmpty)
    // Nothing is installed or managed; the only write is telling the engine the set is empty.
    #expect(await transport.calls.allSatisfy { $0.1 == .list || $0.1 == .setGlobal })
    #expect(await transport.globalSetRequests.allSatisfy { $0.ids.isEmpty })
    #expect(!FileManager.default.fileExists(atPath: file.path))
  }

  @Test @MainActor func extensionsPaneLaysOutGlobalAndProfileSections() async throws {
    let work = UUID()
    let personal = UUID()
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let transport = SettingsExtensionsTransport(profiles: [work: true, personal: false])
    let adapter = ShaarExtensionsAdapter(shaar: transport)
    let home = try ShaarExtensionHome(fileURL: file, adapter: adapter)
    let model = SharedExtensionSettingsModel(
      home: home, adapter: adapter, profiles: { [work: "Work", personal: "Personal"] })
    _ = try await model.recordApprovedInstall(
      id: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", version: "1.2")
    let profiles = [work, personal].map { id in
      BrowserSettingsProfile(
        id: id, name: id == work ? "Work" : "Personal",
        spaces: [BrowserSettingsSpace(id: UUID(), name: "Main", symbol: "square.stack.3d.up")],
        canChooseDownloadDirectory: true)
    }
    var selected: UUID? = personal
    let selection = Binding<UUID?>(get: { selected }, set: { selected = $0 })

    let pane = SettingsExtensionsPane(
      profiles: profiles, selectedProfileID: selection, sharedExtensions: model,
      extensionManager: { _ in nil }, pageOrigin: { _ in nil }, selectedTabID: { _ in nil },
      onAddExtensions: { _ in }, onLoadUnpacked: { _ in })
    let host = NSHostingView(rootView: pane)
    host.frame = NSRect(x: 0, y: 0, width: 720, height: 640)
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)

    #expect(host.fittingSize.height > 0)
    #expect(model.rows.first?.profiles[work]?.enabled == true)
    #expect(selected == personal)
  }
}
