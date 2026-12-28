// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import Foundation
import Testing
import XCTest

@testable import ArcusisBrowser

@MainActor
final class ProfileDeletionPersistenceTests: XCTestCase {
  func testProfileDirectoryIsRemovedAfterBackendConfirmsDeletion() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = try BrowserWorkspaceStore(
      file: WorkspaceFile(
        url: root.appending(path: "workspace.json"),
        legacySessionURL: root.appending(path: "legacy.json")))
    let profileID = try XCTUnwrap(workspace.workspace.catalog.profiles.first?.id)
    let destinationID = try XCTUnwrap(
      workspace.workspace.catalog.profiles.first(where: { $0.id != profileID })?.id)
    let profileDirectory = root.appending(path: "Profile \(profileID.uuidString)")
    try FileManager.default.createDirectory(at: profileDirectory, withIntermediateDirectories: true)
    let runtime = ProfileDirectoryRuntime(directory: profileDirectory)
    let backend = ProfileSettingsStub()
    let state = BrowserSettingsState(
      workspace: workspace, preferences: BrowserPreferencesStore(), runtime: runtime,
      profileBackend: backend)

    try await state.deleteProfile(profileID, movingSpacesTo: destinationID)

    XCTAssertFalse(FileManager.default.fileExists(atPath: profileDirectory.path))
    XCTAssertFalse(workspace.workspace.catalog.profiles.contains { $0.id == profileID })
    XCTAssertEqual(backend.calls.map(\.0), ["load", "delete"])
  }

  func testProfileDirectoryRemovalIsIdempotentWhenAlreadyRemoved() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    try FileManager.default.removeItem(at: directory)
    try await ProfileDataDirectoryRemoval.removeIfPresent(at: directory)

    XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
  }

  func testProfileDirectoryRemovalAcceptsChromiumRemovingItConcurrently() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    try await ProfileDataDirectoryRemoval.removeIfPresent(
      at: directory,
      removeItem: { url in
        try FileManager.default.removeItem(at: url)
        throw CocoaError(.fileNoSuchFile)
      })

    XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
  }

  func testRecreatedProfileDirectoryIsRemovedAgain() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let recreate = Task {
      try await Task.sleep(for: .milliseconds(30))
      try FileManager.default.createDirectory(
        at: directory.appending(path: "BudgetDatabase"), withIntermediateDirectories: true)
    }
    try await recreate.value
    await ProfileDataDirectoryRemoval.removeIfRecreated(
      at: directory, checks: 4, interval: .milliseconds(20))

    XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
  }

  func testDirectoryRemovalFailureDoesNotUndoCompletedProfileDeletion() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = try BrowserWorkspaceStore(
      file: WorkspaceFile(
        url: root.appending(path: "workspace.json"),
        legacySessionURL: root.appending(path: "legacy.json")))
    let profileID = try XCTUnwrap(workspace.workspace.catalog.profiles.first?.id)
    let destinationID = try XCTUnwrap(
      workspace.workspace.catalog.profiles.first(where: { $0.id != profileID })?.id)
    let profileDirectory = root.appending(path: "Profile \(profileID.uuidString)")
    try FileManager.default.createDirectory(at: profileDirectory, withIntermediateDirectories: true)
    let preferences = BrowserPreferencesStore()
    preferences.setSearchEngine(.duckDuckGo, for: profileID)
    let backend = ProfileSettingsStub()
    let state = BrowserSettingsState(
      workspace: workspace, preferences: preferences,
      runtime: ProfileDirectoryRuntime(directory: profileDirectory), profileBackend: backend,
      removeProfileDirectory: { _ in throw CocoaError(.fileWriteNoPermission) })

    try await state.deleteProfile(profileID, movingSpacesTo: destinationID)

    XCTAssertFalse(workspace.workspace.catalog.profiles.contains { $0.id == profileID })
    XCTAssertEqual(preferences.searchEngine(for: profileID), .google)
    XCTAssertEqual(backend.calls.map(\.0), ["load", "delete"])
    XCTAssertTrue(FileManager.default.fileExists(atPath: profileDirectory.path))
    XCTAssertEqual(
      state.deletionNotice,
      SettingsL10n.string(
        "The profile was deleted, but some of its files could not be removed from this Mac."))
  }

  /// The engine has deleted the data by then, so the profile must not stay in the list without it.
  func testSpacesGoToAnotherProfileWhenTheChosenOneWentAwayMeanwhile() async throws {
    let state = try SettingsFixture.state(profiles: 3)
    let ids = state.profiles.map(\.id)
    let spaces = state.profiles[0].spaces.map(\.id)
    state.selectProfile(ids[0])
    state.onPrepareProfileDeletion = { _ in
      try state.workspace.deleteProfile(ids[1], movingSpacesTo: nil)
    }
    var finished: [Bool] = []
    state.onFinishProfileDeletion = { finished.append($1) }

    try await state.deleteProfile(ids[0], movingSpacesTo: ids[1])

    XCTAssertEqual(state.profiles.map(\.id), [ids[2]])
    XCTAssertTrue(Set(state.profiles[0].spaces.map(\.id)).isSuperset(of: spaces))
    XCTAssertEqual(state.selectedProfileID, ids[2])
    XCTAssertEqual(finished, [true])
  }

  func testTheLastProfileStaysAndTheCallerLearnsWhy() async throws {
    let state = try SettingsFixture.state(profiles: 2)
    let ids = state.profiles.map(\.id)
    state.onPrepareProfileDeletion = { _ in
      try state.workspace.deleteProfile(ids[1], movingSpacesTo: nil)
    }
    do {
      try await state.deleteProfile(ids[0], movingSpacesTo: ids[1])
      XCTFail("Shaar cannot be left without a profile")
    } catch {
      XCTAssertTrue(error is LastProfileError, "\(error)")
    }
    XCTAssertEqual(state.profiles.map(\.id), [ids[0]])
  }

  func testProfileDirectoryIsRemovedThenSaveErrorRethrownWhenPreferencesCannotBeSaved()
    async throws
  {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = try BrowserWorkspaceStore(
      file: WorkspaceFile(
        url: root.appending(path: "workspace.json"),
        legacySessionURL: root.appending(path: "legacy.json")))
    let profileID = try XCTUnwrap(workspace.workspace.catalog.profiles.first?.id)
    let destinationID = try XCTUnwrap(
      workspace.workspace.catalog.profiles.first(where: { $0.id != profileID })?.id)
    let profileDirectory = root.appending(path: "Profile \(profileID.uuidString)")
    try FileManager.default.createDirectory(at: profileDirectory, withIntermediateDirectories: true)
    let preferencesURL = root.appending(path: "preferences.json")
    let preferences = BrowserPreferencesStore(fileURL: preferencesURL)
    preferences.setSearchEngine(.duckDuckGo, for: profileID)
    let state = BrowserSettingsState(
      workspace: workspace, preferences: preferences,
      runtime: ProfileDirectoryRuntime(directory: profileDirectory),
      profileBackend: ProfileSettingsStub())
    state.onFinishProfileDeletion = { _, _ in
      try? FileManager.default.removeItem(at: preferencesURL)
      try? FileManager.default.createDirectory(
        at: preferencesURL, withIntermediateDirectories: false)
    }

    do {
      try await state.deleteProfile(profileID, movingSpacesTo: destinationID)
      XCTFail("Deletion must report that preferences could not be saved")
    } catch {}

    XCTAssertFalse(FileManager.default.fileExists(atPath: profileDirectory.path))
    XCTAssertFalse(workspace.workspace.catalog.profiles.contains { $0.id == profileID })
  }

  func testPreferencesSaveKeepsPreviousFileAsBackup() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "preferences.json")
    let preferences = BrowserPreferencesStore(fileURL: file)

    preferences.setSidebarInitiallyVisible(false)
    preferences.flush()
    let first = try Data(contentsOf: file)
    preferences.setSidebarInitiallyVisible(true)
    preferences.flush()

    XCTAssertNil(preferences.storageNotice)
    XCTAssertEqual(try Data(contentsOf: file.appendingPathExtension("backup")), first)
    XCTAssertNotEqual(try Data(contentsOf: file), first)
  }

  func testWorkspaceWriteFailureDoesNotStartProfileDeletion() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = WorkspaceFile(
      url: root.appending(path: "workspace.json"),
      legacySessionURL: root.appending(path: "legacy.json"))
    let workspace = try BrowserWorkspaceStore(file: file)
    try workspace.flushSaves()
    let original = try Data(contentsOf: file.url)
    let before = workspace.workspace
    let profileID = try XCTUnwrap(before.catalog.profiles.first?.id)

    try FileManager.default.removeItem(at: file.url)
    try FileManager.default.createDirectory(at: file.url, withIntermediateDirectories: false)
    defer {
      try? FileManager.default.removeItem(at: file.url)
      try? original.write(to: file.url)
    }

    let backend = ProfileSettingsStub()
    let state = BrowserSettingsState(
      workspace: workspace, preferences: BrowserPreferencesStore(), profileBackend: backend)
    do {
      try await state.deleteProfile(profileID, movingSpacesTo: before.catalog.profiles.last?.id)
      XCTFail("Deletion must fail when the workspace cannot be persisted")
    } catch {}

    XCTAssertEqual(workspace.workspace, before)
    XCTAssertFalse(backend.calls.contains { $0.0 == "delete" })
    try FileManager.default.removeItem(at: file.url)
    try original.write(to: file.url)
    XCTAssertEqual(try file.load(), before)
  }

  func testDeletingIdleWorkProfileWithEmptySpaceRemovesProfileAndSpace() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = try BrowserWorkspaceStore(
      file: WorkspaceFile(
        url: root.appending(path: "workspace.json"),
        legacySessionURL: root.appending(path: "legacy.json")))
    let workProfile = try XCTUnwrap(
      workspace.workspace.catalog.profiles.first(where: { $0.name == "Work" }))
    let personalProfile = try XCTUnwrap(
      workspace.workspace.catalog.profiles.first(where: { $0.id != workProfile.id }))
    XCTAssertEqual(
      workspace.workspace.catalog.spaces.filter { $0.profileID == workProfile.id }.count, 1)
    let profileDirectory = root.appending(path: "Profile \(workProfile.id.uuidString.lowercased())")
    try FileManager.default.createDirectory(at: profileDirectory, withIntermediateDirectories: true)
    let runtime = ProfileDirectoryRuntime(directory: profileDirectory)
    let backend = ProfileSettingsStub()
    let state = BrowserSettingsState(
      workspace: workspace, preferences: BrowserPreferencesStore(), runtime: runtime,
      profileBackend: backend)
    var events: [String] = []
    state.onPrepareProfileDeletion = { id in
      XCTAssertEqual(id, workProfile.id)
      events.append("prepare")
    }
    state.onFinishProfileDeletion = { id, deleted in
      XCTAssertEqual(id, workProfile.id)
      events.append("finish:\(deleted)")
    }

    try await state.deleteProfile(workProfile.id, movingSpacesTo: nil)

    XCTAssertEqual(events, ["prepare", "finish:true"])
    XCTAssertEqual(backend.calls.map(\.0), ["load", "delete"])
    XCTAssertFalse(workspace.workspace.catalog.profiles.contains { $0.id == workProfile.id })
    XCTAssertTrue(workspace.workspace.catalog.profiles.contains { $0.id == personalProfile.id })
    XCTAssertTrue(
      workspace.workspace.catalog.spaces.filter { $0.profileID == workProfile.id }.isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: profileDirectory.path))
  }

  func testDeleteEngineProfileNormalizesUUIDCasingAndRejectsMalformedIDs() async throws {
    let runtime = ProfileDeletionCasingRuntime()
    let id = UUID()

    try await runtime.deleteEngineProfileID(id.uuidString.lowercased())
    XCTAssertEqual(runtime.deletedProfileIDs, [id.uuidString])

    do {
      try await runtime.deleteEngineProfileID("not-a-uuid")
      XCTFail("Expected malformed profile ID to fail")
    } catch {}
    XCTAssertEqual(runtime.deletedProfileIDs, [id.uuidString])
  }
}

@Suite @MainActor
struct ProfileDeletionEngineTests {
  @Test func deletingProfileClosesLiveRegularTabsBeforeEngineDelete() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = try BrowserWorkspaceStore(
      file: WorkspaceFile(
        url: root.appending(path: "workspace.json"),
        legacySessionURL: root.appending(path: "legacy.json")))
    let windowID = try #require(workspace.workspace.windows.first?.id)
    let workProfile = try #require(
      workspace.workspace.catalog.profiles.first(where: { $0.name == "Work" }))
    let workSpace = try #require(
      workspace.workspace.catalog.spaces.first(where: { $0.profileID == workProfile.id }))
    let store = try #require(workspace.stores[windowID])
    store.perform(.space(workSpace.id))
    store.perform(.open(URL(string: "https://example.test/work")!))
    let workTab = try #require(store.session.selectedPage?.tab.id)

    let profileDirectory = root.appending(path: "Profile \(workProfile.id.uuidString.lowercased())")
    try FileManager.default.createDirectory(at: profileDirectory, withIntermediateDirectories: true)
    let runtime = ProfileDeletionTabRuntime()
    runtime.directory = profileDirectory
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: windowID.uuidString, store: store,
      presentsNativePanels: false)
    defer { engine.suspensionTask?.cancel() }
    store.library.onLoad = nil
    engine.reconcile()
    #expect(await eventually { engine.liveTabs.contains(workTab) })
    #expect(runtime.liveTabIDs(forProfileID: workProfile.id) == [workTab.uuidString])

    let backend = ProfileDeletionCheckingBackend { id in
      #expect(runtime.liveTabIDs(forProfileID: id).isEmpty)
    }
    let state = BrowserSettingsState(
      workspace: workspace, preferences: BrowserPreferencesStore(), runtime: runtime,
      profileBackend: backend)
    state.onPrepareProfileDeletion = { id in
      await engine.prepareForProfileDeletion(id)
    }
    state.onFinishProfileDeletion = { id, deleted in
      engine.finishProfileDeletion(id, deleted: deleted)
    }

    try await state.deleteProfile(workProfile.id, movingSpacesTo: nil)

    #expect(backend.deletedIDs == [workProfile.id])
    #expect(!engine.liveTabs.contains(workTab))
    #expect(runtime.liveTabIDs(forProfileID: workProfile.id).isEmpty)
    #expect(!workspace.workspace.catalog.profiles.contains { $0.id == workProfile.id })
  }

  @Test func failedEngineDeleteResumesReconciliationAndRestoresProfileTabs() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = try BrowserWorkspaceStore(
      file: WorkspaceFile(
        url: root.appending(path: "workspace.json"),
        legacySessionURL: root.appending(path: "legacy.json")))
    let windowID = try #require(workspace.workspace.windows.first?.id)
    let workProfile = try #require(
      workspace.workspace.catalog.profiles.first(where: { $0.name == "Work" }))
    let workSpace = try #require(
      workspace.workspace.catalog.spaces.first(where: { $0.profileID == workProfile.id }))
    let store = try #require(workspace.stores[windowID])
    store.perform(.space(workSpace.id))
    store.perform(.open(URL(string: "https://example.test/work")!))
    let workTab = try #require(store.session.selectedPage?.tab.id)

    let profileDirectory = root.appending(path: "Profile \(workProfile.id.uuidString.lowercased())")
    try FileManager.default.createDirectory(at: profileDirectory, withIntermediateDirectories: true)
    let runtime = ProfileDeletionTabRuntime()
    runtime.directory = profileDirectory
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: windowID.uuidString, store: store,
      presentsNativePanels: false)
    defer { engine.suspensionTask?.cancel() }
    store.library.onLoad = nil
    engine.reconcile()
    #expect(await eventually { engine.liveTabs.contains(workTab) })

    let backend = ProfileDeletionCheckingBackend { _ in
      throw CocoaError(.fileWriteUnknown)
    }
    let state = BrowserSettingsState(
      workspace: workspace, preferences: BrowserPreferencesStore(), runtime: runtime,
      profileBackend: backend)
    state.onPrepareProfileDeletion = { id in
      await engine.prepareForProfileDeletion(id)
    }
    state.onFinishProfileDeletion = { id, deleted in
      engine.finishProfileDeletion(id, deleted: deleted)
    }

    await #expect(throws: (any Error).self) {
      try await state.deleteProfile(workProfile.id, movingSpacesTo: nil)
    }

    #expect(workspace.workspace.catalog.profiles.contains { $0.id == workProfile.id })
    #expect(engine.liveTabs.contains(workTab))
    #expect(runtime.liveTabIDs(forProfileID: workProfile.id) == [workTab.uuidString])
  }
}

@MainActor
private final class ProfileDirectoryRuntime: ARCShaarRuntime {
  private let directory: URL

  init(directory: URL) {
    self.directory = directory
    super.init()
  }

  override func profileDataDirectory(forProfileID profileID: String) -> URL? {
    directory
  }
}

private final class ProfileDeletionTabRuntime: ARCChromiumRuntime, @unchecked Sendable {
  nonisolated(unsafe) var directory: URL?
  nonisolated(unsafe) var tabWindows: [String: String] = [:]
  nonisolated(unsafe) var tabProfiles: [String: String] = [:]

  override func profileDataDirectory(forProfileID profileID: String) -> URL? {
    directory
  }

  override func isWindowOpenID(_ windowID: String) -> Bool {
    true
  }

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    completion(nil)
  }

  override func openTabID(
    _ tabID: String, profileID: String, windowID: String, url: String
  ) throws {
    tabWindows[tabID] = windowID
    tabProfiles[tabID] = profileID
  }

  override func windowID(forTabID tabID: String) -> String? {
    tabWindows[tabID]
  }

  override func profileID(forTabID tabID: String) -> String? {
    tabProfiles[tabID]
  }

  override func placeTabIDs(
    _ tabIDs: [String], pinnedIDs: [String], profileID: String, windowID: String
  ) -> Bool {
    true
  }

  override func discardTabID(_ tabID: String) {
    let windowID = tabWindows.removeValue(forKey: tabID)
    tabProfiles.removeValue(forKey: tabID)
    if let windowID {
      onTabClosed?(tabID, windowID)
    }
  }

  override func extensions(forProfileID profileID: String) -> [[String: Any]] { [] }

  override func refreshDownloads(forProfileID profileID: String) {}

  func liveTabIDs(forProfileID profileID: UUID) -> [String] {
    tabProfiles.compactMap { tabID, owner in
      owner.caseInsensitiveCompare(profileID.uuidString) == .orderedSame ? tabID : nil
    }
  }
}

@MainActor
private final class ProfileDeletionCheckingBackend: ProfileSettingsBackend {
  let onDelete: (UUID) throws -> Void
  private(set) var deletedIDs: [UUID] = []

  init(onDelete: @escaping (UUID) throws -> Void) {
    self.onDelete = onDelete
  }

  func loadProfile(_ id: UUID) async throws {}
  func clearSiteData(_ id: UUID) async throws {}
  func clearCache(_ id: UUID) async throws {}
  func permissionOrigins(_ id: UUID) async throws -> [String] { [] }
  func permissions(_ id: UUID, origin: String) async throws -> [String: NSDictionary] { [:] }
  func resetPermissions(_ id: UUID, origin: String) async throws {}
  func thirdPartyCookiesBlocked(_ id: UUID) -> Bool? { false }
  func setThirdPartyCookiesBlocked(_ blocked: Bool, profileID: UUID) async throws {}
  func deleteProfile(_ id: UUID) async throws {
    try onDelete(id)
    deletedIDs.append(id)
  }
}

private final class ProfileDeletionCasingRuntime: ARCShaarRuntime {
  private(set) var deletedProfileIDs: [String] = []

  @objc(shaarDeleteProfileID:completion:)
  func interceptShaarDeleteProfileID(
    _ profileID: String, completion: ((Error?) -> Void)?
  ) -> Bool {
    deletedProfileIDs.append(profileID)
    completion?(nil)
    return true
  }
}
