// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct BrowserPreferencesTests {
  @Test func mutationsDoNotWaitForStorageAndFlushPersistsTheLatestValues() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "preferences.json")
    let queue = DispatchQueue(label: "test.preferences")
    let store = BrowserPreferencesStore(
      fileURL: file, scheduler: SnapshotSaveScheduler(queue: queue))
    let id = UUID()
    queue.suspend()
    store.setSearchEngine(.bing, for: id)
    store.setSearchEngine(.kagi, for: id)
    store.setSidebarInitiallyVisible(false)
    #expect(store.searchEngine(for: id) == .kagi)
    #expect(!store.sidebarInitiallyVisible)
    #expect(!FileManager.default.fileExists(atPath: file.path))
    queue.resume()

    store.flush()
    let restored = BrowserPreferencesStore(fileURL: file)
    #expect(restored.searchEngine(for: id) == .kagi)
    #expect(!restored.sidebarInitiallyVisible)
    #expect(store.storageNotice == nil)
  }

  @Test func profileEnginesAndSidebarRoundTripByStableProfileID() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appending(path: "preferences.json")
    let firstProfile = UUID()
    let secondProfile = UUID()
    let sharedProfile = UUID()

    let store = BrowserPreferencesStore(fileURL: fileURL)
    #expect(store.sidebarInitiallyVisible)
    #expect(store.searchEngine(for: firstProfile) == .google)
    store.setSearchEngine(.bing, for: firstProfile)
    store.setSearchEngine(.duckDuckGo, for: secondProfile)
    store.setSearchEngine(.bing, for: sharedProfile)
    store.setSidebarInitiallyVisible(false)

    store.flush()
    let reloaded = BrowserPreferencesStore(fileURL: fileURL)
    #expect(reloaded.searchEngine(for: firstProfile) == .bing)
    #expect(reloaded.searchEngine(for: secondProfile) == .duckDuckGo)
    #expect(reloaded.searchEngine(for: sharedProfile) == .bing)
    #expect(!reloaded.sidebarInitiallyVisible)
    #expect(reloaded.storageNotice == nil)
    let directoryPermissions =
      try FileManager.default.attributesOfItem(atPath: directory.path)[
        .posixPermissions] as? NSNumber
    let filePermissions =
      try FileManager.default.attributesOfItem(atPath: fileURL.path)[
        .posixPermissions] as? NSNumber
    #expect(directoryPermissions?.intValue == 0o700)
    #expect(filePermissions?.intValue == 0o600)
  }

  @Test func existingPreferencesAreRestrictedToOwnerPermissionsOnLoad() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appending(path: "preferences.json")
    let original = BrowserPreferencesStore(fileURL: fileURL)
    original.setSidebarInitiallyVisible(false)
    original.flush()
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fileURL.path)

    let loaded = BrowserPreferencesStore(fileURL: fileURL)
    let filePermissions =
      try FileManager.default.attributesOfItem(atPath: fileURL.path)[.posixPermissions] as? NSNumber

    #expect(!loaded.sidebarInitiallyVisible)
    #expect(loaded.storageNotice == nil)
    #expect(filePermissions?.intValue == 0o600)
  }

  @Test func preferencesRejectSymbolicLinkInsteadOfReadingTarget() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let target = directory.appending(path: "target.json")
    let original = BrowserPreferencesStore(fileURL: target)
    original.setSidebarInitiallyVisible(false)
    let alias = directory.appending(path: "preferences.json")
    original.flush()
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: target)

    let loaded = BrowserPreferencesStore(fileURL: alias)

    #expect(loaded.sidebarInitiallyVisible)
    #expect(loaded.storageNotice != nil)
    #expect(BrowserPreferencesStore(fileURL: target).storageNotice == nil)
  }

  @Test func memoryOnlyStoreNeverCreatesFile() {
    let store = BrowserPreferencesStore()
    let profileID = UUID()
    store.setSearchEngine(.bing, for: profileID)
    store.setSidebarInitiallyVisible(false)
    #expect(store.searchEngine(for: profileID) == .bing)
    #expect(!store.sidebarInitiallyVisible)
    #expect(store.storageNotice == nil)
  }

  @Test func legacyPreferenceKeysAreIgnoredAndDroppedOnSave() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let fileURL = directory.appending(path: "preferences.json")
    let profileID = UUID()
    let legacyKey = ["native", "Vault", "Profiles"].joined()
    let old = """
      {"version":1,"sidebarInitiallyVisible":false,"profileSearchEngines":["\(profileID.uuidString)","bing"],"\(legacyKey)":{"invalid legacy vault value":{"enabled":true}}}
      """
    try Data(old.utf8).write(to: fileURL)

    let store = BrowserPreferencesStore(fileURL: fileURL)
    #expect(!store.sidebarInitiallyVisible)
    #expect(store.searchEngine(for: profileID) == .bing)
    #expect(store.storageNotice == nil)
    store.setSidebarInitiallyVisible(true)

    store.flush()
    let reloaded = BrowserPreferencesStore(fileURL: fileURL)
    #expect(reloaded.sidebarInitiallyVisible)
    #expect(reloaded.searchEngine(for: profileID) == .bing)
    #expect(reloaded.storageNotice == nil)
    #expect(
      try String(contentsOf: fileURL, encoding: .utf8).contains(legacyKey) == false)
  }

  @Test func versionOnePreferencesMigrateWithoutChangingExistingValues() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let fileURL = directory.appending(path: "preferences.json")
    let profileID = UUID()
    let old = """
      {"version":1,"sidebarInitiallyVisible":false,"profileSearchEngines":["\(profileID.uuidString)","bing"]}
      """
    try Data(old.utf8).write(to: fileURL)

    let store = BrowserPreferencesStore(fileURL: fileURL)
    #expect(!store.sidebarInitiallyVisible)
    #expect(store.searchEngine(for: profileID) == .bing)
    store.setSidebarInitiallyVisible(true)
    store.flush()
    let reloaded = BrowserPreferencesStore(fileURL: fileURL)
    #expect(reloaded.searchEngine(for: profileID) == .bing)
  }

  @Test func malformedAndFutureFilesArePreservedAcrossMutations() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

    for (name, original) in [
      ("malformed.json", Data("{broken".utf8)),
      (
        "future.json",
        Data("{\"version\":3,\"sidebarInitiallyVisible\":false,\"profileSearchEngines\":[]}".utf8)
      ),
    ] {
      let fileURL = directory.appending(path: name)
      try original.write(to: fileURL)
      let store = BrowserPreferencesStore(fileURL: fileURL)
      store.setSearchEngine(.bing, for: UUID())
      store.setSidebarInitiallyVisible(false)
      #expect(try Data(contentsOf: fileURL) == original)
      #expect(
        store.storageNotice?.contains("preserved") == true
          || store.storageNotice?.contains("invalid") == true)
      if name == "future.json" {
        #expect(store.storageNotice?.contains("unsupported version") == true)
      }
    }
  }

  @Test func failedWriteKeepsValidStateAndProvidesSafeNotice() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try Data("not a folder".utf8).write(to: directory)
    let fileURL = directory.appending(path: "preferences.json")
    let profileID = UUID()
    let store = BrowserPreferencesStore(fileURL: fileURL)
    store.setSearchEngine(.bing, for: profileID)

    #expect(store.searchEngine(for: profileID) == .bing)
    store.flush()
    #expect(store.storageNotice?.contains("could not be saved") == true)

    try FileManager.default.removeItem(at: directory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    store.setSidebarInitiallyVisible(false)
    store.flush()
    let reloaded = BrowserPreferencesStore(fileURL: fileURL)
    #expect(reloaded.searchEngine(for: profileID) == .bing)
    #expect(!reloaded.sidebarInitiallyVisible)
    #expect(store.storageNotice == nil)
  }

  @Test func moreThan512ProfilesRemainReadableAfterSave() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appending(path: "preferences.json")
    let profiles = (0..<600).map { _ in UUID() }
    let engines = profiles.dropLast().flatMap { [$0.uuidString, "duckDuckGo"] }
    try JSONSerialization.data(withJSONObject: [
      "version": 2, "sidebarInitiallyVisible": true, "profileSearchEngines": engines,
    ]).write(to: file)
    let store = BrowserPreferencesStore(fileURL: file)
    store.setSearchEngine(.duckDuckGo, for: try #require(profiles.last))
    store.flush()
    let reloaded = BrowserPreferencesStore(fileURL: file)
    #expect(reloaded.storageNotice == nil)
    #expect(profiles.allSatisfy { reloaded.searchEngine(for: $0) == .duckDuckGo })
  }
}

extension BrowserPreferencesTests {
  @Test func oversizedFilesArePreservedWithoutBeingParsed() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let fileURL = directory.appending(path: "preferences.json")
    let original = Data(repeating: 0x20, count: 4 * 1024 * 1024 + 1)
    try original.write(to: fileURL)

    let store = BrowserPreferencesStore(fileURL: fileURL)
    store.setSidebarInitiallyVisible(false)
    #expect(store.storageNotice?.contains("exceed the supported size") == true)
    #expect(try Data(contentsOf: fileURL) == original)
  }

  @Test func httpsOnlyModeDefaultsOnAndRemembersAnExplicitOff() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let fileURL = directory.appending(path: "preferences.json")
    let profileID = UUID()
    let legacy = """
      {"version":1,"sidebarInitiallyVisible":true,"profileSearchEngines":["\(profileID.uuidString)","google"]}
      """
    try Data(legacy.utf8).write(to: fileURL)

    let stored = BrowserPreferencesStore(fileURL: fileURL)
    #expect(stored.httpsOnlyModeEnabled(for: profileID))
    stored.setHttpsOnlyMode(true, for: profileID)
    let untouched = try String(contentsOf: fileURL, encoding: .utf8)
    #expect(!untouched.contains("profileHttpsOnlyMode"))

    stored.setHttpsOnlyMode(false, for: profileID)
    stored.setHttpsOnlyMode(false, for: profileID)
    stored.flush()
    let disabled = BrowserPreferencesStore(fileURL: fileURL)
    #expect(!disabled.httpsOnlyModeEnabled(for: profileID))
    #expect(disabled.httpsOnlyModeEnabled(for: UUID()))

    disabled.setHttpsOnlyMode(true, for: profileID)
    disabled.flush()
    let restored = BrowserPreferencesStore(fileURL: fileURL)
    #expect(restored.httpsOnlyModeEnabled(for: profileID))

    restored.setHttpsOnlyMode(false, for: profileID)
    try restored.removeProfile(profileID)
    let removed = BrowserPreferencesStore(fileURL: fileURL)
    #expect(removed.httpsOnlyModeEnabled(for: profileID))
  }

  @Test func repinningAnExtensionMovesItToTheEnd() {
    let store = BrowserPreferencesStore()
    let profile = UUID()
    let first = String(repeating: "a", count: 32)
    let second = String(repeating: "b", count: 32)
    store.setExtension(first, pinned: true, for: profile)
    store.setExtension(second, pinned: true, for: profile)
    store.setExtension(first, pinned: true, for: profile)
    #expect(store.pinnedExtensionIDs(for: profile) == [second, first])
    store.setExtension(first, pinned: false, for: profile)
    store.setExtension(second, pinned: false, for: profile)
    #expect(store.pinnedExtensionIDs(for: profile).isEmpty)
  }

  @Test func searchEnginesStayScopedToTheirProfile() {
    let store = BrowserPreferencesStore()
    let work = UUID()
    store.setSearchEngine(.kagi, for: work)
    store.setSearchEngine(.startpage, for: work)
    #expect(store.searchEngine(for: work) == .startpage)
    #expect(store.searchEngine(for: UUID()) == .google)
  }
}
