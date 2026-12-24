// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ChromiumBridge
import Foundation
import ShaarEngineABI
import SwiftUI
import Testing

@testable import ArcusisBrowser

private let extensionID = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
private let otherID = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

@MainActor
private final class PinRuntime: ARCShaarRuntime {}

@MainActor
private struct GlobalExtensionFixture {
  let first = UUID()
  let second = UUID()
  let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
  let transport: SettingsExtensionsTransport
  let adapter: ShaarExtensionsAdapter
  let home: ShaarExtensionHome
  let model: SharedExtensionSettingsModel

  init(
    secondHasExtension: Bool = false, catalog: String? = nil, rejectManage: Bool = false,
    globalSet: SettingsExtensionsTransport.GlobalSetBehavior = .applies
  ) throws {
    transport = SettingsExtensionsTransport(
      profiles: [first: true, second: true], missing: secondHasExtension ? [] : [second],
      rejectManage: rejectManage, globalSet: globalSet)
    adapter = ShaarExtensionsAdapter(shaar: transport)
    if let catalog { try Data(catalog.utf8).write(to: file) }
    home = try ShaarExtensionHome(fileURL: file, adapter: adapter)
    let names = [first: "Personal", second: "Work"]
    model = SharedExtensionSettingsModel(home: home, adapter: adapter, profiles: { names })
  }

  func cleanUp() { try? FileManager.default.removeItem(at: file) }

  func reopenedHome() throws -> ShaarExtensionHome {
    try ShaarExtensionHome(fileURL: file, adapter: adapter)
  }
}

/// Holds the first global-set request until released, so a test can start a second change while
/// the first is still talking to the engine. Lists two Web Store extensions in every profile.
private actor HoldingGlobalSetTransport: ShaarExtensionsTransport {
  private(set) var globalSets: [[String]] = []
  private var firstStarted = false
  private var startedWaiter: CheckedContinuation<Void, Never>?
  private var heldFirst: CheckedContinuation<Void, Never>?

  func submitExtensions(
    profileID: UUID, operation: ShaarExtensionsOperation, arguments: Data
  ) async throws -> Data {
    switch operation {
    case .setGlobal: return try await answerGlobalSet(arguments)
    case .list: return Data(listJSON.utf8)
    default: return Data(#"{"schemaVersion":1,"updated":true}"#.utf8)
    }
  }

  func waitForFirstGlobalSet() async {
    if firstStarted { return }
    await withCheckedContinuation { startedWaiter = $0 }
  }

  func releaseFirstGlobalSet() {
    heldFirst?.resume()
    heldFirst = nil
  }

  private func answerGlobalSet(_ arguments: Data) async throws -> Data {
    let body = try JSONSerialization.jsonObject(with: arguments) as? [String: Any]
    let ids = body?["extensionIds"] as? [String] ?? []
    globalSets.append(ids)
    if globalSets.count == 1 {
      firstStarted = true
      startedWaiter?.resume()
      startedWaiter = nil
      await withCheckedContinuation { heldFirst = $0 }
    }
    return try JSONSerialization.data(
      withJSONObject: ["schemaVersion": 1, "applied": true, "globalExtensionIds": ids])
  }

  private var listJSON: String {
    let items = [(extensionID, "1.2"), (otherID, "3.0")].map {
      #"{"id":"\#($0.0)","name":"Example","version":"\#($0.1)","enabled":true,"mayDisable":true,"incognitoEnabled":false,"source":4,"fromWebStore":true}"#
    }
    return #"{"schemaVersion":1,"extensions":[\#(items.joined(separator: ","))]}"#
  }
}

@Suite("Global extension promotion") @MainActor
struct GlobalExtensionPromotionTests {
  @Test func promotionInstallsAcrossProfilesAndRecordsTheCatalogEntry() async throws {
    let fixture = try GlobalExtensionFixture()
    defer { fixture.cleanUp() }

    try await fixture.model.promote(extensionID: extensionID, from: fixture.first, pinned: false)

    #expect(await fixture.home.extensionIDs == [extensionID])
    #expect(try await fixture.reopenedHome().extensionIDs == [extensionID])
    #expect(fixture.model.isGlobal(extensionID))
    let installed = await fixture.transport.calls.filter { $0.1 == .manage }.map(\.0)
    #expect(Set(installed) == [fixture.first, fixture.second])
  }

  @Test func promotionRefusesAnExtensionThatIsNotInstalledInTheActingProfile() async throws {
    let fixture = try GlobalExtensionFixture()
    defer { fixture.cleanUp() }

    await #expect(throws: GlobalExtensionError.notInstalled) {
      try await fixture.model.promote(
        extensionID: extensionID, from: fixture.second, pinned: false)
    }
    #expect(await fixture.home.extensionIDs.isEmpty)
  }

  @Test func promotingAPinnedExtensionPinsItGlobally() async throws {
    let fixture = try GlobalExtensionFixture()
    defer { fixture.cleanUp() }

    try await fixture.model.promote(extensionID: extensionID, from: fixture.first, pinned: true)

    #expect(fixture.model.pinnedIDs == [extensionID])
    #expect(try await fixture.reopenedHome().snapshot.pinned == [extensionID])
  }

  @Test func demotionRemovesTheCatalogEntryAndItsPin() async throws {
    let fixture = try GlobalExtensionFixture()
    defer { fixture.cleanUp() }
    try await fixture.model.promote(extensionID: extensionID, from: fixture.first, pinned: true)
    let callsBefore = await fixture.transport.calls.count

    try await fixture.model.demote(extensionID: extensionID, from: fixture.first)

    #expect(await fixture.home.extensionIDs.isEmpty)
    #expect(
      try await fixture.reopenedHome().snapshot
        == ShaarExtensionCatalogSnapshot(ids: [], pinned: []))
    #expect(!fixture.model.isGlobal(extensionID))
    #expect(fixture.model.pinnedIDs.isEmpty)
    // Demotion leaves every profile's copy alone: nothing is uninstalled or installed.
    let later = await fixture.transport.calls.dropFirst(callsBefore)
    #expect(later.allSatisfy { $0.1 == .list || $0.1 == .setGlobal })
  }

  @Test func promotionSeedsSharedStorageFromTheActingProfileBeforeInstalling() async throws {
    let fixture = try GlobalExtensionFixture()
    defer { fixture.cleanUp() }

    try await fixture.model.promote(extensionID: extensionID, from: fixture.first, pinned: false)

    let requests = await fixture.transport.globalSetRequests
    #expect(requests.count == 1)
    #expect(requests.first?.profile == fixture.first)
    #expect(requests.first?.action == "promote")
    #expect(requests.first?.extensionID == extensionID)
    #expect(requests.first?.ids == [extensionID])
    let operations = await fixture.transport.calls.map(\.1)
    let seeded = try #require(operations.firstIndex(of: .setGlobal))
    let installed = try #require(operations.firstIndex(of: .manage))
    #expect(seeded < installed)
  }

  @Test func promotionSendsTheWholeGlobalSetNotOnlyTheNewExtension() async throws {
    let fixture = try GlobalExtensionFixture(
      catalog:
        #"{"schemaVersion":2,"intents":[{"id":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","approvedVersion":"3.0"}]}"#
    )
    defer { fixture.cleanUp() }

    try await fixture.model.promote(extensionID: extensionID, from: fixture.first, pinned: false)

    let ids = await fixture.transport.globalSetRequests.first?.ids
    #expect(ids == [extensionID, otherID])
  }

  @Test func overlappingPromotesKeepTheEngineSetInStepWithTheCatalog() async throws {
    let transport = HoldingGlobalSetTransport()
    let adapter = ShaarExtensionsAdapter(shaar: transport)
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let home = try ShaarExtensionHome(fileURL: file, adapter: adapter)
    let profile = UUID()
    let model = SharedExtensionSettingsModel(
      home: home, adapter: adapter, profiles: { [profile: "Personal"] })

    let first = Task {
      try await model.promote(extensionID: extensionID, from: profile, pinned: false)
    }
    await transport.waitForFirstGlobalSet()
    let second = Task {
      try await model.promote(extensionID: otherID, from: profile, pinned: false)
    }
    // Unserialized, the second promote would read the catalog and reach the engine in here.
    for _ in 0..<200 { await Task.yield() }
    #expect(await transport.globalSets.count == 1)
    await transport.releaseFirstGlobalSet()
    try await first.value
    try await second.value

    let sets = await transport.globalSets
    #expect(sets.count == 2)
    #expect(sets.first == [extensionID])
    #expect(Set(sets.last ?? []) == [extensionID, otherID])
    #expect(Set(await home.extensionIDs) == [extensionID, otherID])
  }

  @Test func promotionStopsBeforeInstallingWhenSharedStorageCannotBeSeeded() async throws {
    let fixture = try GlobalExtensionFixture(globalSet: .fails)
    defer { fixture.cleanUp() }

    await #expect(throws: (any Error).self) {
      try await fixture.model.promote(
        extensionID: extensionID, from: fixture.first, pinned: false)
    }

    #expect(await fixture.home.extensionIDs.isEmpty)
    #expect(!fixture.model.isGlobal(extensionID))
    #expect(await fixture.transport.calls.allSatisfy { $0.1 != .manage })
  }

  @Test func promotionStillWorksOnAnEngineWithoutSharedStorage() async throws {
    let fixture = try GlobalExtensionFixture(globalSet: .unsupported)
    defer { fixture.cleanUp() }

    try await fixture.model.promote(extensionID: extensionID, from: fixture.first, pinned: false)

    #expect(await fixture.home.extensionIDs == [extensionID])
    #expect(fixture.model.isGlobal(extensionID))
  }

  @Test func demotionAsksTheEngineToRestoreEveryHolderAndSendsTheRemainingSet() async throws {
    let fixture = try GlobalExtensionFixture(
      catalog:
        #"{"schemaVersion":2,"intents":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","approvedVersion":"1.2"},{"id":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","approvedVersion":"3.0"}]}"#
    )
    defer { fixture.cleanUp() }

    try await fixture.model.demote(extensionID: extensionID, from: fixture.second)

    let request = try #require(await fixture.transport.globalSetRequests.last)
    #expect(request.profile == fixture.second)
    #expect(request.action == "demote")
    #expect(request.extensionID == extensionID)
    #expect(request.ids == [otherID])
    #expect(await fixture.home.extensionIDs == [otherID])
  }

  @Test func demotionKeepsTheCatalogEntryWhenStorageCannotBeRestored() async throws {
    let fixture = try GlobalExtensionFixture(
      catalog:
        #"{"schemaVersion":2,"intents":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","approvedVersion":"1.2"}]}"#,
      globalSet: .fails)
    defer { fixture.cleanUp() }
    await fixture.model.loadCatalog()

    await #expect(throws: (any Error).self) {
      try await fixture.model.demote(extensionID: extensionID, from: fixture.first)
    }

    #expect(await fixture.home.extensionIDs == [extensionID])
    #expect(fixture.model.isGlobal(extensionID))
  }

  @Test func startupTellsTheEngineTheGlobalSetOncePerSession() async throws {
    let fixture = try GlobalExtensionFixture(
      catalog:
        #"{"schemaVersion":2,"intents":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","approvedVersion":"1.2"}]}"#
    )
    defer { fixture.cleanUp() }

    await fixture.model.reconcile(profileID: fixture.first)
    await fixture.model.reconcile(profileID: fixture.second)

    let requests = await fixture.transport.globalSetRequests
    #expect(requests.count == 1)
    #expect(requests.first?.action == "sync")
    #expect(requests.first?.ids == [extensionID])
    #expect(requests.first?.profile == fixture.first)
  }

  @Test func startupTellsTheEngineAnEmptySetWhenNothingIsGlobal() async throws {
    let fixture = try GlobalExtensionFixture()
    defer { fixture.cleanUp() }

    await fixture.model.reconcile(profileID: fixture.first)

    #expect(await fixture.transport.globalSetRequests.first?.ids == [])
  }

  @Test func startupRetriesTheEngineSyncAfterAFailure() async throws {
    let fixture = try GlobalExtensionFixture(globalSet: .fails)
    defer { fixture.cleanUp() }

    await fixture.model.reconcile(profileID: fixture.first)
    await fixture.model.reconcile(profileID: fixture.second)

    #expect(await fixture.transport.globalSetRequests.count == 2)
  }

  @Test func startupDoesNotRepeatTheSyncOnAnEngineWithoutSharedStorage() async throws {
    let fixture = try GlobalExtensionFixture(globalSet: .unsupported)
    defer { fixture.cleanUp() }

    await fixture.model.reconcile(profileID: fixture.first)
    await fixture.model.reconcile(profileID: fixture.second)

    #expect(await fixture.transport.globalSetRequests.count == 1)
  }

  @Test func globalPinPropagatesToEveryProfileAndPersists() async throws {
    let fixture = try GlobalExtensionFixture(
      catalog:
        #"{"schemaVersion":2,"intents":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","approvedVersion":"1.2"}]}"#
    )
    defer { fixture.cleanUp() }
    await fixture.model.loadCatalog()
    let runtime = PinRuntime()
    let preferences = BrowserPreferencesStore(fileURL: nil)
    let first = ExtensionManagerModel.shared(
      runtime: runtime, preferences: preferences, profileID: fixture.first,
      globalExtensions: fixture.model)
    let second = ExtensionManagerModel.shared(
      runtime: runtime, preferences: preferences, profileID: fixture.second,
      globalExtensions: fixture.model)

    first.setPinned(extensionID, pinned: true)
    #expect(first.pinnedIDs == [extensionID])
    #expect(second.pinnedIDs == [extensionID])
    #expect(preferences.pinnedExtensionIDs(for: fixture.first).isEmpty)

    await fixture.model.flushPins()
    #expect(try await fixture.reopenedHome().snapshot.pinned == [extensionID])
    let restarted = SharedExtensionSettingsModel(
      home: try fixture.reopenedHome(), adapter: fixture.adapter, profiles: { [:] })
    await restarted.loadCatalog()
    #expect(restarted.pinnedIDs == [extensionID])

    second.setPinned(extensionID, pinned: false)
    #expect(first.pinnedIDs.isEmpty)
    await fixture.model.flushPins()
    #expect(try await fixture.reopenedHome().snapshot.pinned.isEmpty)
  }

  @Test func profileOnlyPinsStayPerProfile() async throws {
    let fixture = try GlobalExtensionFixture()
    defer { fixture.cleanUp() }
    let runtime = PinRuntime()
    let preferences = BrowserPreferencesStore(fileURL: nil)
    let first = ExtensionManagerModel.shared(
      runtime: runtime, preferences: preferences, profileID: fixture.first,
      globalExtensions: fixture.model)
    let second = ExtensionManagerModel.shared(
      runtime: runtime, preferences: preferences, profileID: fixture.second,
      globalExtensions: fixture.model)

    first.setPinned(extensionID, pinned: true)

    #expect(first.pinnedIDs == [extensionID])
    #expect(second.pinnedIDs.isEmpty)
    #expect(fixture.model.pinnedIDs.isEmpty)
  }

  @Test func settingGlobalMovesTheProfilePinToTheSharedPin() async throws {
    let fixture = try GlobalExtensionFixture()
    defer { fixture.cleanUp() }
    let runtime = PinRuntime()
    let preferences = BrowserPreferencesStore(fileURL: nil)
    let first = ExtensionManagerModel.shared(
      runtime: runtime, preferences: preferences, profileID: fixture.first,
      globalExtensions: fixture.model)
    let second = ExtensionManagerModel.shared(
      runtime: runtime, preferences: preferences, profileID: fixture.second,
      globalExtensions: fixture.model)
    first.setPinned(extensionID, pinned: true)

    await first.setGlobal(extensionID, global: true)?.value
    #expect(first.isGlobal(extensionID))
    #expect(fixture.model.pinnedIDs == [extensionID])
    #expect(second.pinnedIDs == [extensionID])
    #expect(preferences.pinnedExtensionIDs(for: fixture.first).isEmpty)

    await first.setGlobal(extensionID, global: false)?.value
    #expect(!first.isGlobal(extensionID))
    #expect(first.pinnedIDs == [extensionID])
    #expect(second.pinnedIDs.isEmpty)
    #expect(preferences.pinnedExtensionIDs(for: fixture.first) == [extensionID])
  }

  @Test func promotingFromAnUnpinnedProfileKeepsAPinAnotherProfileHad() async throws {
    let fixture = try GlobalExtensionFixture(secondHasExtension: true)
    defer { fixture.cleanUp() }
    let preferences = BrowserPreferencesStore(fileURL: nil)
    preferences.setExtension(extensionID, pinned: true, for: fixture.second)
    let first = ExtensionManagerModel.shared(
      runtime: PinRuntime(), preferences: preferences, profileID: fixture.first,
      globalExtensions: fixture.model)

    await first.setGlobal(extensionID, global: true)?.value

    #expect(fixture.model.pinnedIDs == [extensionID])
    #expect(try await fixture.reopenedHome().snapshot.pinned == [extensionID])
    #expect(preferences.pinnedExtensionIDs(for: fixture.first).isEmpty)
    #expect(preferences.pinnedExtensionIDs(for: fixture.second).isEmpty)
  }

  @Test func demotingAGloballyPinnedExtensionPinsItInEveryProfileThatHoldsIt() async throws {
    let fixture = try GlobalExtensionFixture(secondHasExtension: true)
    defer { fixture.cleanUp() }
    let preferences = BrowserPreferencesStore(fileURL: nil)
    let runtime = PinRuntime()
    let first = ExtensionManagerModel.shared(
      runtime: runtime, preferences: preferences, profileID: fixture.first,
      globalExtensions: fixture.model)
    let second = ExtensionManagerModel.shared(
      runtime: runtime, preferences: preferences, profileID: fixture.second,
      globalExtensions: fixture.model)
    first.setPinned(extensionID, pinned: true)
    await first.setGlobal(extensionID, global: true)?.value
    #expect(second.pinnedIDs == [extensionID])

    await first.setGlobal(extensionID, global: false)?.value

    #expect(preferences.pinnedExtensionIDs(for: fixture.first) == [extensionID])
    #expect(preferences.pinnedExtensionIDs(for: fixture.second) == [extensionID])
    #expect(second.pinnedIDs == [extensionID])
  }

  @Test func demotingAnUnpinnedGlobalExtensionLeavesEveryProfileUnpinned() async throws {
    let fixture = try GlobalExtensionFixture(secondHasExtension: true)
    defer { fixture.cleanUp() }
    let preferences = BrowserPreferencesStore(fileURL: nil)
    let first = ExtensionManagerModel.shared(
      runtime: PinRuntime(), preferences: preferences, profileID: fixture.first,
      globalExtensions: fixture.model)
    await first.setGlobal(extensionID, global: true)?.value

    await first.setGlobal(extensionID, global: false)?.value

    #expect(preferences.allPinnedExtensionIDs().isEmpty)
  }

  @Test func clearingAPinRemovesItFromEveryProfile() {
    let preferences = BrowserPreferencesStore(fileURL: nil)
    let first = UUID()
    let second = UUID()
    preferences.setExtension(extensionID, pinned: true, forProfiles: [first, second])
    preferences.setExtension(otherID, pinned: true, for: second)

    preferences.clearExtensionPin(extensionID)

    #expect(preferences.pinnedExtensionIDs(for: first).isEmpty)
    #expect(preferences.pinnedExtensionIDs(for: second) == [otherID])
  }

  @Test func aFailedPinSaveRestoresTheSavedPinsAndReportsTheError() async throws {
    let fixture = try GlobalExtensionFixture(
      catalog:
        #"{"schemaVersion":2,"intents":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","approvedVersion":"1.2"}],"pinned":[]}"#
    )
    defer { fixture.cleanUp() }
    await fixture.model.loadCatalog()
    // A directory where the catalog file belongs makes the next atomic save fail.
    try FileManager.default.removeItem(at: fixture.file)
    try FileManager.default.createDirectory(at: fixture.file, withIntermediateDirectories: false)

    fixture.model.setPinned(extensionID, pinned: true)
    #expect(fixture.model.pinnedIDs == [extensionID])
    await fixture.model.flushPins()

    #expect(fixture.model.pinnedIDs.isEmpty)
    #expect(
      fixture.model.error == SettingsL10n.string("Could not update the extension. Try again."))
  }

  @Test func onlyWebStoreOrGlobalExtensionsOfferAScopeChange() async throws {
    let fixture = try GlobalExtensionFixture(
      catalog:
        #"{"schemaVersion":2,"intents":[{"id":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","approvedVersion":"2.0"}]}"#
    )
    defer { fixture.cleanUp() }
    await fixture.model.loadCatalog()
    let model = ExtensionManagerModel.shared(
      runtime: PinRuntime(), preferences: BrowserPreferencesStore(fileURL: nil),
      profileID: fixture.first, globalExtensions: fixture.model)
    func item(_ id: String, fromWebStore: Bool) -> ManagedExtension {
      ManagedExtension(
        id: id, name: "Example", version: "1.0", description: "", enabled: true,
        mayDisable: true, permissions: [], hostPermissions: [], fromWebStore: fromWebStore)
    }

    #expect(model.canChangeScope(of: item(extensionID, fromWebStore: true)))
    #expect(!model.canChangeScope(of: item(extensionID, fromWebStore: false)))
    #expect(model.canChangeScope(of: item(otherID, fromWebStore: false)))
  }

  @Test func listRowsCarryTheWebStoreFlagAndDefaultToFalse() throws {
    let reply: [String: Any] = [
      "schemaVersion": 1,
      "extensions": [
        [
          "id": extensionID, "name": "Store", "version": "1.0", "source": 4,
          "fromWebStore": true,
        ],
        ["id": otherID, "name": "Unpacked", "version": "1.0", "source": 4, "fromWebStore": false],
        ["id": String(repeating: "c", count: 32), "name": "Old", "version": "1.0", "source": 4],
      ],
    ]
    let json = try #require(
      String(data: try JSONSerialization.data(withJSONObject: reply), encoding: .utf8))
    let rows = try #require(ARCVisibleShaarExtensionRows(json))
    let data = try JSONSerialization.data(withJSONObject: rows)
    let items = try JSONDecoder().decode([ManagedExtension].self, from: data)
    #expect(items.map(\.fromWebStore) == [true, false, false])
  }

  @Test func removingOneProfilesCopyKeepsTheGlobalPin() async throws {
    let fixture = try GlobalExtensionFixture(
      catalog:
        #"{"schemaVersion":2,"intents":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","approvedVersion":"1.2"}],"pinned":["aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"]}"#
    )
    defer { fixture.cleanUp() }
    await fixture.model.loadCatalog()
    let first = ExtensionManagerModel.shared(
      runtime: PinRuntime(), preferences: BrowserPreferencesStore(fileURL: nil),
      profileID: fixture.first, globalExtensions: fixture.model)

    first.remove(extensionID)

    #expect(first.pinnedIDs == [extensionID])
  }

  @Test @MainActor func profilePinsAreListedOncePerExtension() {
    let preferences = BrowserPreferencesStore(fileURL: nil)
    preferences.setExtension(extensionID, pinned: true, for: UUID())
    preferences.setExtension(extensionID, pinned: true, for: UUID())
    preferences.setExtension(otherID, pinned: true, for: UUID())

    let all = preferences.allPinnedExtensionIDs()

    #expect(Set(all) == [extensionID, otherID])
    #expect(all.count == 2)
  }
}

@Suite("Global extension catalog file")
struct GlobalExtensionCatalogFileTests {
  private func home(writing json: String) throws -> (ShaarExtensionHome, URL) {
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    try Data(json.utf8).write(to: file)
    let adapter = ShaarExtensionsAdapter(shaar: SettingsExtensionsTransport(profiles: [:]))
    return (try ShaarExtensionHome(fileURL: file, adapter: adapter), file)
  }

  @Test func catalogWithoutPinnedFieldStillLoads() async throws {
    let (home, file) = try home(
      writing:
        #"{"schemaVersion":2,"intents":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","approvedVersion":"1.2"}]}"#
    )
    defer { try? FileManager.default.removeItem(at: file) }

    let snapshot = await home.snapshot
    #expect(snapshot == ShaarExtensionCatalogSnapshot(ids: [extensionID], pinned: []))
  }

  @Test func pinsOutsideTheCatalogAreDroppedAndOrderIsKept() async throws {
    let (home, file) = try home(
      writing:
        #"{"schemaVersion":2,"intents":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","approvedVersion":"1.2"},{"id":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","approvedVersion":"2.0"}],"pinned":["bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","cccccccccccccccccccccccccccccccc","aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"]}"#
    )
    defer { try? FileManager.default.removeItem(at: file) }

    #expect(await home.snapshot.pinned == [otherID, extensionID])
    try await home.setPinned([extensionID, "cccccccccccccccccccccccccccccccc"])
    #expect(await home.snapshot.pinned == [extensionID])
  }

  @Test func catalogWithoutPinsAdoptsProfilePinsOnce() async throws {
    let (home, file) = try home(
      writing:
        #"{"schemaVersion":2,"intents":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","approvedVersion":"1.2"}]}"#
    )
    defer { try? FileManager.default.removeItem(at: file) }

    try await home.adoptLegacyPins([otherID, extensionID, extensionID])
    #expect(await home.snapshot.pinned == [extensionID])
    try await home.adoptLegacyPins([])
    #expect(await home.snapshot.pinned == [extensionID])
  }

  @Test @MainActor func settingsRowsShowTheScopeControlOnlyWhereScopeCanChange() async throws {
    let fixture = try GlobalExtensionFixture(
      catalog:
        #"{"schemaVersion":2,"intents":[{"id":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","approvedVersion":"2.0"}],"pinned":["bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"]}"#
    )
    defer { fixture.cleanUp() }
    await fixture.model.loadCatalog()
    func item(_ id: String, _ name: String, fromWebStore: Bool) -> ManagedExtension {
      ManagedExtension(
        id: id, name: name, version: "1.0", description: "", enabled: true,
        mayDisable: true, permissions: [], hostPermissions: [], fromWebStore: fromWebStore)
    }
    let unpacked = String(repeating: "c", count: 32)
    let model = ExtensionManagerModel(
      profileID: fixture.first,
      extensions: [
        item(extensionID, "Store", fromWebStore: true),
        item(otherID, "Global", fromWebStore: true),
        item(unpacked, "Local", fromWebStore: false),
      ],
      globalExtensions: fixture.model, preferences: BrowserPreferencesStore(fileURL: nil))

    let list = ExtensionManagerList(
      model: model, canRun: false, run: { _ in }, showDetails: { _ in })
    let host = NSHostingView(rootView: list)
    host.frame = NSRect(x: 0, y: 0, width: 720, height: 240)
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)

    #expect(host.fittingSize.height > 0)
    #expect(model.pinnedIDs == [otherID])
    #expect(model.canChangeScope(of: item(extensionID, "Store", fromWebStore: true)))
    #expect(!model.canChangeScope(of: item(unpacked, "Local", fromWebStore: false)))
  }
}

private let globalCatalog =
  #"{"schemaVersion":2,"intents":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","approvedVersion":"1.2"}]}"#

extension SettingsExtensionsTransport {
  /// Manage requests in call order: the profile and the action ("install", "uninstall", ...).
  fileprivate var manageActions: [(profile: UUID, action: String)] {
    calls.filter { $0.1 == .manage }.compactMap { call in
      let body = try? JSONSerialization.jsonObject(with: call.2) as? [String: Any]
      return (body?["action"] as? String).map { (call.0, $0) }
    }
  }

  fileprivate func listCount(for profileID: UUID) -> Int {
    calls.filter { $0.0 == profileID && $0.1 == .list }.count
  }
}

@Suite("Global extension profile opt-out") @MainActor
struct GlobalExtensionOptOutTests {
  @Test func turningItOffInAllProfilesKeepsItInstalledAndShared() async throws {
    let fixture = try GlobalExtensionFixture(secondHasExtension: true, catalog: globalCatalog)
    defer { fixture.cleanUp() }

    await fixture.model.turnOffEverywhere(extensionID: extensionID)

    let changes = await fixture.transport.manageActions
    #expect(Set(changes.map(\.profile)) == [fixture.first, fixture.second])
    #expect(changes.map(\.action) == ["setEnabled", "setEnabled"])
    #expect(fixture.model.isGlobal(extensionID))
  }

  @Test func removingFromOneProfileKeepsItGlobalAndSkipsThatProfileOnReconcile() async throws {
    let fixture = try GlobalExtensionFixture(secondHasExtension: true, catalog: globalCatalog)
    defer { fixture.cleanUp() }
    await fixture.model.loadCatalog()

    try await fixture.model.removeFromProfile(extensionID: extensionID, profileID: fixture.second)
    await fixture.model.reconcile(profileID: fixture.second)
    await fixture.model.reconcile(profileID: fixture.first)

    let actions = await fixture.transport.manageActions
    #expect(actions.filter { $0.action == "uninstall" }.map(\.profile) == [fixture.second])
    #expect(actions.filter { $0.action == "install" }.map(\.profile) == [fixture.first])
    #expect(fixture.model.isGlobal(extensionID))
    #expect(await fixture.home.extensionIDs == [extensionID])
  }

  @Test func theOptOutSurvivesARelaunch() async throws {
    let fixture = try GlobalExtensionFixture(secondHasExtension: true, catalog: globalCatalog)
    defer { fixture.cleanUp() }
    try await fixture.home.optOut(extensionID, profileID: fixture.second)

    let relaunched = try fixture.reopenedHome()
    #expect(await relaunched.isOptedOut(extensionID, profileID: fixture.second))
    #expect(await !relaunched.isOptedOut(extensionID, profileID: fixture.first))
    let details = await relaunched.reconcileDetails(profileID: fixture.second)
    #expect(details.isEmpty)
    #expect(await fixture.transport.manageActions.isEmpty)
    let other = await relaunched.reconcileDetails(profileID: fixture.first)
    #expect(other.keys.sorted() == [extensionID])
  }

  @Test func theOptedOutProfileShowsAsRemovedNotInstalling() async throws {
    let fixture = try GlobalExtensionFixture(secondHasExtension: false, catalog: globalCatalog)
    defer { fixture.cleanUp() }
    await fixture.model.loadCatalog()
    try await fixture.home.optOut(extensionID, profileID: fixture.second)

    await fixture.model.reload()

    let row = try #require(fixture.model.rows.first)
    #expect(row.profiles[fixture.second]?.optedOut == true)
    #expect(row.profiles[fixture.first]?.optedOut == false)
    #expect(row.profiles[fixture.first]?.enabled == true)
  }

  @Test func addingBackInstallsTheExtensionAgain() async throws {
    let fixture = try GlobalExtensionFixture(secondHasExtension: true, catalog: globalCatalog)
    defer { fixture.cleanUp() }
    await fixture.model.loadCatalog()
    try await fixture.model.removeFromProfile(extensionID: extensionID, profileID: fixture.second)

    await fixture.model.addBack(extensionID: extensionID, profileID: fixture.second)

    #expect(await !fixture.home.isOptedOut(extensionID, profileID: fixture.second))
    let actions = await fixture.transport.manageActions
    #expect(actions.map(\.action) == ["uninstall", "install"])
    #expect(try await fixture.reopenedHome().snapshot.optOuts.isEmpty)
  }

  @Test func aFailedUninstallDoesNotLeaveAnOptOutBehind() async throws {
    let transport = SettingsExtensionsTransport(
      profiles: [:], rejectManage: true, globalSet: .applies)
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    try Data(globalCatalog.utf8).write(to: file)
    let adapter = ShaarExtensionsAdapter(shaar: transport)
    let home = try ShaarExtensionHome(fileURL: file, adapter: adapter)
    let profile = UUID()
    let model = SharedExtensionSettingsModel(
      home: home, adapter: adapter, profiles: { [profile: "Work"] })

    await #expect(throws: (any Error).self) {
      try await model.removeFromProfile(extensionID: extensionID, profileID: profile)
    }

    #expect(await !home.isOptedOut(extensionID, profileID: profile))
  }

  @Test func reconcileListsOnlyTheReconciledProfile() async throws {
    let fixture = try GlobalExtensionFixture(secondHasExtension: true, catalog: globalCatalog)
    defer { fixture.cleanUp() }
    await fixture.model.reload()
    let secondListsBefore = await fixture.transport.listCount(for: fixture.second)

    await fixture.model.reconcile(profileID: fixture.first)

    #expect(await fixture.transport.listCount(for: fixture.second) == secondListsBefore)
    #expect(await fixture.transport.listCount(for: fixture.first) == 2)
    // The other profile keeps the state its last list gave.
    #expect(fixture.model.rows.first?.profiles[fixture.second]?.enabled == true)
    #expect(fixture.model.rows.first?.profiles[fixture.first]?.enabled == true)
  }

  @Test func reconcileBeforeAnyReloadStillShowsTheReconciledProfile() async throws {
    let fixture = try GlobalExtensionFixture(secondHasExtension: true, catalog: globalCatalog)
    defer { fixture.cleanUp() }

    await fixture.model.reconcile(profileID: fixture.first)

    let row = try #require(fixture.model.rows.first)
    #expect(row.profiles[fixture.first]?.enabled == true)
    #expect(row.profiles[fixture.second]?.enabled == nil)
    #expect(await fixture.transport.listCount(for: fixture.second) == 0)
  }

  @Test func demotionForgetsTheOptOuts() async throws {
    let fixture = try GlobalExtensionFixture(secondHasExtension: true, catalog: globalCatalog)
    defer { fixture.cleanUp() }
    await fixture.model.loadCatalog()
    try await fixture.home.optOut(extensionID, profileID: fixture.second)

    try await fixture.model.demote(extensionID: extensionID, from: fixture.first)

    #expect(try await fixture.reopenedHome().snapshot.optOuts.isEmpty)
  }

  @Test func optOutsForExtensionsOutsideTheCatalogAreDropped() async throws {
    let profile = UUID().uuidString
    let fixture = try GlobalExtensionFixture(
      catalog:
        #"{"schemaVersion":2,"intents":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","approvedVersion":"1.2"}],"optOuts":{"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa":["\#(profile)","not-a-uuid"],"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb":["\#(profile)"]}}"#
    )
    defer { fixture.cleanUp() }

    let snapshot = await fixture.home.snapshot

    #expect(snapshot.optOuts == [extensionID: [try #require(UUID(uuidString: profile))]])
  }

  @Test func aNewInstallIntentSkipsProfilesThatOptedOut() async throws {
    let fixture = try GlobalExtensionFixture(secondHasExtension: true, catalog: globalCatalog)
    defer { fixture.cleanUp() }
    try await fixture.home.optOut(extensionID, profileID: fixture.second)

    _ = try await fixture.home.recordApprovedInstall(
      extensionID, approvedVersion: "1.2", profileIDs: [fixture.first, fixture.second])

    #expect(await fixture.transport.manageActions.map(\.profile) == [fixture.first])
  }

  @Test func removeEverywhereUninstallsEveryCopyAndStopsBeingGlobal() async throws {
    let fixture = try GlobalExtensionFixture(secondHasExtension: true, catalog: globalCatalog)
    defer { fixture.cleanUp() }
    await fixture.model.loadCatalog()
    try await fixture.home.optOut(extensionID, profileID: fixture.second)

    try await fixture.model.removeEverywhere(extensionID: extensionID, from: fixture.first)

    let uninstalled = await fixture.transport.manageActions
      .filter { $0.action == "uninstall" }.map(\.profile)
    #expect(Set(uninstalled) == [fixture.first, fixture.second])
    #expect(await fixture.home.extensionIDs.isEmpty)
    #expect(try await fixture.reopenedHome().snapshot.optOuts.isEmpty)
    #expect(!fixture.model.isGlobal(extensionID))
    let request = try #require(await fixture.transport.globalSetRequests.last)
    #expect(request.action == "demote")
  }

  @Test func removeEverywhereKeepsTheExtensionGlobalWhenTheEngineRefusesToDemote() async throws {
    let fixture = try GlobalExtensionFixture(
      secondHasExtension: true, catalog: globalCatalog, globalSet: .fails)
    defer { fixture.cleanUp() }
    await fixture.model.loadCatalog()

    await #expect(throws: (any Error).self) {
      try await fixture.model.removeEverywhere(extensionID: extensionID, from: fixture.first)
    }

    #expect(await fixture.transport.manageActions.isEmpty)
    #expect(await fixture.home.extensionIDs == [extensionID])
  }

  @Test func removeEverywhereReportsCopiesThatCouldNotBeRemoved() async throws {
    let transport = SettingsExtensionsTransport(profiles: [:], rejectManage: true)
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    try Data(globalCatalog.utf8).write(to: file)
    let adapter = ShaarExtensionsAdapter(shaar: transport)
    let home = try ShaarExtensionHome(fileURL: file, adapter: adapter)
    let profile = UUID()
    let model = SharedExtensionSettingsModel(
      home: home, adapter: adapter, profiles: { [profile: "Work"] })
    await model.loadCatalog()

    await model.removeEverywhereReportingError(extensionID: extensionID, from: profile)

    #expect(model.error != nil)
    #expect(await home.extensionIDs.isEmpty)
  }

  @Test func theProfileDetailsRemoveActionOptsOutOfAGlobalExtension() async throws {
    let fixture = try GlobalExtensionFixture(secondHasExtension: true, catalog: globalCatalog)
    defer { fixture.cleanUp() }
    await fixture.model.loadCatalog()
    let manager = ExtensionManagerModel(
      profileID: fixture.second, extensions: [], globalExtensions: fixture.model,
      preferences: BrowserPreferencesStore(fileURL: nil))

    await manager.remove(extensionID)?.value

    #expect(await fixture.home.isOptedOut(extensionID, profileID: fixture.second))
    #expect(await fixture.transport.manageActions.map(\.action) == ["uninstall"])
  }

  @Test func theProfileDetailsRemoveEverywhereActionRemovesTheCatalogEntry() async throws {
    let fixture = try GlobalExtensionFixture(secondHasExtension: true, catalog: globalCatalog)
    defer { fixture.cleanUp() }
    await fixture.model.loadCatalog()
    let manager = ExtensionManagerModel(
      profileID: fixture.first, extensions: [], globalExtensions: fixture.model,
      preferences: BrowserPreferencesStore(fileURL: nil))

    await manager.removeEverywhere(extensionID)?.value

    #expect(await fixture.home.extensionIDs.isEmpty)
    #expect(manager.status == nil)
  }

  @Test func theGlobalListOffersAddBackAndRemoveEverywhere() async throws {
    let fixture = try GlobalExtensionFixture(secondHasExtension: false, catalog: globalCatalog)
    defer { fixture.cleanUp() }
    await fixture.model.loadCatalog()
    try await fixture.home.optOut(extensionID, profileID: fixture.second)
    await fixture.model.reload()

    let host = NSHostingView(rootView: SharedExtensionSettingsSection(model: fixture.model))
    host.frame = NSRect(x: 0, y: 0, width: 720, height: 240)
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)

    #expect(host.fittingSize.height > 0)
    #expect(
      SharedExtensionSettingsSection.removeEverywhereLabel(extensionName: "Example")
        .contains("Example"))
    #expect(
      SharedExtensionSettingsSection.addBackLabel(extensionName: "Example", profileName: "Work")
        .contains("Work"))
  }
}

@Suite("Global extension removal reporting") @MainActor
struct GlobalExtensionRemovalReportingTests {
  private func manager(
    _ fixture: GlobalExtensionFixture, profile: UUID, global: Bool = true
  ) -> ExtensionManagerModel {
    ExtensionManagerModel(
      profileID: profile, extensions: [],
      globalExtensions: global ? fixture.model : nil,
      preferences: BrowserPreferencesStore(fileURL: nil))
  }

  private func host(_ view: some View) throws -> NSHostingView<some View> {
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(x: 0, y: 0, width: 720, height: 320)
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    return host
  }

  private func firstRow(_ fixture: GlobalExtensionFixture) throws -> SharedExtensionSettingsRow {
    try #require(fixture.model.rows.first)
  }

  @Test func removingAProfileOnlyExtensionReturnsNoGlobalTask() async throws {
    let fixture = try GlobalExtensionFixture(secondHasExtension: true, catalog: globalCatalog)
    defer { fixture.cleanUp() }
    let profileOnly = manager(fixture, profile: fixture.first, global: false)

    #expect(profileOnly.remove(extensionID) == nil)
    #expect(profileOnly.removeEverywhere(extensionID) == nil)
    #expect(await fixture.transport.manageActions.isEmpty)
  }

  @Test func aFailedRemovalFromOneProfileIsShownAndLeavesNoOptOut() async throws {
    let fixture = try GlobalExtensionFixture(
      secondHasExtension: true, catalog: globalCatalog, rejectManage: true)
    defer { fixture.cleanUp() }
    await fixture.model.loadCatalog()
    let manager = manager(fixture, profile: fixture.second)

    await manager.remove(extensionID)?.value

    #expect(
      manager.status
        == SettingsL10n.string("Could not remove the extension from this profile. Try again."))
    #expect(await !fixture.home.isOptedOut(extensionID, profileID: fixture.second))
    #expect(fixture.model.isGlobal(extensionID))
  }

  @Test func removingEverywhereWhenTheEngineRefusesShowsTheGeneralFailure() async throws {
    let fixture = try GlobalExtensionFixture(
      secondHasExtension: true, catalog: globalCatalog, globalSet: .fails)
    defer { fixture.cleanUp() }
    await fixture.model.loadCatalog()
    let manager = manager(fixture, profile: fixture.first)

    await manager.removeEverywhere(extensionID)?.value

    #expect(
      manager.status
        == SettingsL10n.string(
          "Could not remove the extension from all profiles. Try again."))
    #expect(fixture.model.isGlobal(extensionID))
  }

  @Test func removingEverywhereWithStuckCopiesAsksForTheRestToBeRemovedByHand() async throws {
    let fixture = try GlobalExtensionFixture(
      secondHasExtension: true, catalog: globalCatalog, rejectManage: true)
    defer { fixture.cleanUp() }
    await fixture.model.loadCatalog()
    let manager = manager(fixture, profile: fixture.first)

    await manager.removeEverywhere(extensionID)?.value

    #expect(
      manager.status
        == SettingsL10n.string(
          "Could not remove the extension from every profile. Remove the rest in each profile."))
    #expect(!fixture.model.isGlobal(extensionID))
  }

  @Test func theFailureTextSeparatesIncompleteRemovalFromOtherErrors() {
    let incomplete = SharedExtensionSettingsModel.removeEverywhereFailure(
      GlobalExtensionError.removalIncomplete)
    let other = SharedExtensionSettingsModel.removeEverywhereFailure(
      GlobalExtensionError.notInstalled)

    #expect(incomplete != other)
  }

  @Test func theSettingsListShowsNoErrorWhenRemovalSucceeds() async throws {
    let fixture = try GlobalExtensionFixture(secondHasExtension: true, catalog: globalCatalog)
    defer { fixture.cleanUp() }
    await fixture.model.loadCatalog()

    await fixture.model.removeEverywhereReportingError(
      extensionID: extensionID, from: fixture.first)

    #expect(fixture.model.error == nil)
    #expect(await fixture.home.extensionIDs.isEmpty)
  }

  @Test func theSettingsListShowsTheIncompleteRemovalFailure() async throws {
    let fixture = try GlobalExtensionFixture(
      secondHasExtension: true, catalog: globalCatalog, rejectManage: true)
    defer { fixture.cleanUp() }
    await fixture.model.loadCatalog()

    await fixture.model.removeEverywhereReportingError(
      extensionID: extensionID, from: fixture.first)

    #expect(
      fixture.model.error
        == SettingsL10n.string(
          "Could not remove the extension from every profile. Remove the rest in each profile."))
  }

  @Test func addingBackKeepsTheOptOutAndShowsAnErrorWhenTheCatalogCannotBeSaved() async throws {
    let fixture = try GlobalExtensionFixture(secondHasExtension: true, catalog: globalCatalog)
    defer { fixture.cleanUp() }
    await fixture.model.loadCatalog()
    try await fixture.home.optOut(extensionID, profileID: fixture.second)
    // A directory where the catalog file belongs makes the atomic save fail.
    try FileManager.default.removeItem(at: fixture.file)
    try FileManager.default.createDirectory(at: fixture.file, withIntermediateDirectories: false)

    await fixture.model.addBack(extensionID: extensionID, profileID: fixture.second)

    #expect(await fixture.home.isOptedOut(extensionID, profileID: fixture.second))
    #expect(
      fixture.model.error == SettingsL10n.string("Could not update the extension. Try again."))
    #expect(await fixture.transport.manageActions.isEmpty)
  }

  @Test func theGlobalListShowsEachProfileStateAndTheRemoveEverywhereControl() async throws {
    let fixture = try GlobalExtensionFixture(secondHasExtension: false, catalog: globalCatalog)
    defer { fixture.cleanUp() }
    await fixture.model.loadCatalog()
    try await fixture.home.optOut(extensionID, profileID: fixture.second)
    await fixture.model.reload()
    let section = SharedExtensionSettingsSection(model: fixture.model)

    let rendered = try host(section)

    #expect(rendered.fittingSize.height > 0)
    #expect(try firstRow(fixture).profiles[fixture.second]?.optedOut == true)
  }

  @Test func theRemoveEverywhereConfirmationRendersItsButtonAndMessage() async throws {
    let fixture = try GlobalExtensionFixture(secondHasExtension: true, catalog: globalCatalog)
    defer { fixture.cleanUp() }
    await fixture.model.reload()
    let section = SharedExtensionSettingsSection(model: fixture.model)

    let rendered = try host(section.removeEverywhereButton(for: try firstRow(fixture)))

    #expect(rendered.fittingSize.width > 0)
    #expect(!SharedExtensionSettingsSection.removeEverywhereMessage.isEmpty)
  }

  @Test func confirmingRemoveEverywhereActsFromAProfileThatHasTheExtension() async throws {
    let fixture = try GlobalExtensionFixture(secondHasExtension: true, catalog: globalCatalog)
    defer { fixture.cleanUp() }
    await fixture.model.reload()
    let section = SharedExtensionSettingsSection(model: fixture.model)
    let row = try firstRow(fixture)

    await section.removeEverywhere(row)

    #expect(await fixture.home.extensionIDs.isEmpty)
    #expect(
      Set(await fixture.transport.manageActions.map(\.profile)) == [fixture.first, fixture.second])
  }

  @Test func theActingProfilePrefersOneThatHoldsTheExtension() throws {
    let holder = UUID()
    let empty = UUID()
    let row = SharedExtensionSettingsRow(
      id: extensionID, name: "Example", version: "1",
      profiles: [
        empty: .init(name: "A", enabled: nil, pending: false, failed: false),
        holder: .init(name: "B", enabled: true, pending: false, failed: false),
      ])
    let none = SharedExtensionSettingsRow(
      id: extensionID, name: "Example", version: "1",
      profiles: [empty: .init(name: "A", enabled: nil, pending: false, failed: false)])
    let nobody = SharedExtensionSettingsRow(
      id: extensionID, name: "Example", version: "1", profiles: [:])

    #expect(SharedExtensionSettingsSection.actingProfileID(for: row) == holder)
    #expect(SharedExtensionSettingsSection.actingProfileID(for: none) == empty)
    #expect(SharedExtensionSettingsSection.actingProfileID(for: nobody) != holder)
  }

  @Test func addBackFromTheListInstallsAgain() async throws {
    let fixture = try GlobalExtensionFixture(secondHasExtension: false, catalog: globalCatalog)
    defer { fixture.cleanUp() }
    await fixture.model.loadCatalog()
    try await fixture.home.optOut(extensionID, profileID: fixture.second)
    await fixture.model.reload()
    let section = SharedExtensionSettingsSection(model: fixture.model)

    await section.addBack(try firstRow(fixture), profileID: fixture.second)

    #expect(await !fixture.home.isOptedOut(extensionID, profileID: fixture.second))
    #expect(await fixture.transport.manageActions.map(\.profile) == [fixture.second])
  }

  @Test func theProfileDetailsOfferBothRemovalChoicesForAGlobalExtension() async throws {
    let fixture = try GlobalExtensionFixture(secondHasExtension: true, catalog: globalCatalog)
    defer { fixture.cleanUp() }
    await fixture.model.loadCatalog()
    let globalManager = manager(fixture, profile: fixture.first)
    let localManager = manager(fixture, profile: fixture.first, global: false)
    let globalItem = detailsItem()
    var backCalls = 0
    let global = ExtensionDetails(
      model: globalManager, item: globalItem, back: { backCalls += 1 })
    let local = ExtensionDetails(model: localManager, item: globalItem, back: {})

    _ = try host(global.removalButtons)
    _ = try host(local.removalButtons)
    global.removeFromThisProfile()
    await Task.yield()

    #expect(global.removalMessage != local.removalMessage)
    #expect(backCalls == 1)
  }

  @Test func onlyAnExtensionFromTheStoreCanBeAddedAgain() throws {
    let fixture = try GlobalExtensionFixture()
    defer { fixture.cleanUp() }
    func message(fromWebStore: Bool) -> String {
      ExtensionDetails(
        model: manager(fixture, profile: fixture.first, global: false),
        item: detailsItem(fromWebStore: fromWebStore), back: {}
      ).removalMessage
    }

    #expect(
      message(fromWebStore: false) == SettingsL10n.string("Its data in this profile is deleted."))
    #expect(
      message(fromWebStore: true)
        == SettingsL10n.string(
          "Its data in this profile is deleted. You can add it again from the Chrome Web Store."))
  }

  @Test func removingFromAllProfilesInTheDetailsGoesBack() async throws {
    let fixture = try GlobalExtensionFixture(secondHasExtension: true, catalog: globalCatalog)
    defer { fixture.cleanUp() }
    await fixture.model.loadCatalog()
    var backCalls = 0
    let details = ExtensionDetails(
      model: manager(fixture, profile: fixture.first), item: detailsItem(),
      back: { backCalls += 1 })

    details.removeFromAllProfiles()

    #expect(backCalls == 1)
  }

  private func detailsItem(fromWebStore: Bool = false) -> ManagedExtension {
    ManagedExtension(
      id: extensionID, name: "Example", version: "1.2", description: "", enabled: true,
      mayDisable: true, permissions: [], hostPermissions: [], fromWebStore: fromWebStore)
  }
}
