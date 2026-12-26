// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import Testing
import WebKit

@testable import ArcusisBrowser

/// A suite of its own, because WebKitDataTests makes a store for every test. Without the fix this ends
/// the process, but only when nothing used WebKit before, so run it alone to see that.
@MainActor
struct WebKitFirstUseTests {
  @Test func clearingWorksBeforeAnyWebKitPageWasOpen() async {
    let unused = UUID()
    await WebKitProfileData().clear(.cache, of: unused)
    #expect(await !WebKitProfileData().savedStores().contains(unused))
  }
}

@Suite(.serialized) @MainActor
struct WebKitDataTests {
  private let profileID = UUID()
  private let store = WKWebsiteDataStore.nonPersistent()

  private var data: WebKitProfileData {
    WebKitProfileData(savedStores: { [profileID] }, store: { _ in store })
  }

  private func addCookies(_ hosts: String...) async throws {
    for host in hosts {
      let cookie = HTTPCookie(properties: [
        .name: "session", .value: host, .domain: host, .path: "/",
        .expires: Date(timeIntervalSinceNow: 3_600),
      ])
      await store.httpCookieStore.setCookie(try #require(cookie))
    }
  }

  private func cookies() async -> [String] {
    await store.httpCookieStore.allCookies().map(\.domain).sorted()
  }

  // MARK: Clearing

  @Test func clearingTouchesOnlyThePickedKind() async throws {
    try await addCookies("player.example")
    await data.clear(.cache, of: profileID)
    #expect(await cookies() == ["player.example"])
    await data.clear(.siteData, of: profileID)
    #expect(await cookies().isEmpty)
    #expect(WebKitDataKind.siteData.types.contains(WKWebsiteDataTypeLocalStorage))
    #expect(WebKitDataKind.siteData.types.isDisjoint(with: WebKitDataKind.cache.types))
    #expect(WebKitDataKind.cookies.types == [WKWebsiteDataTypeCookies])
  }

  @Test(arguments: [WebKitDataKind.cookies, .siteData])
  func clearingOneSiteLeavesTheOthers(_ kind: WebKitDataKind) async throws {
    try await addCookies(
      "player.example", "other.example",
      "notplayer.example")
    await data.clear(kind, of: profileID, site: "www.player.example")
    #expect(await cookies() == ["notplayer.example", "other.example"])
  }

  @Test func aSiteMatchesItsOwnRecordOnly() {
    #expect(WebKitProfileData.record("Example.com", holdsDataOf: "www.example.com"))
    #expect(WebKitProfileData.record("example.com", holdsDataOf: "example.com"))
    #expect(!WebKitProfileData.record("example.com", holdsDataOf: "notexample.com"))
    #expect(!WebKitProfileData.record("www.example.com", holdsDataOf: "example.com"))
  }

  @Test func aProfileThatNeverUsedWebKitGetsNoStore() async {
    var made = 0
    let data = WebKitProfileData(
      savedStores: { [] },
      store: { _ in
        made += 1
        return .nonPersistent()
      })
    await data.clear(.siteData, of: profileID)
    #expect(made == 0)
  }

  @Test func clearingInSettingsCoversWebKit() async throws {
    let backend = EngineProfileSettings(
      runtime: ClearingRuntime(), httpsOnlyMode: { _ in true }, webKitData: data)
    try await addCookies("player.example")
    try await backend.clearCache(profileID)
    #expect(await cookies() == ["player.example"])
    try await backend.clearSiteData(profileID)
    #expect(await cookies().isEmpty)
  }

  @Test func anErrorInChromiumIsReportedAfterWebKitIsCleared() async throws {
    let runtime = ClearingRuntime()
    runtime.failure = CocoaError(.fileWriteUnknown)
    var cleared: [UUID] = []
    let data = WebKitProfileData(
      savedStores: { [profileID] },
      store: {
        cleared.append($0)
        return store
      })
    let backend = EngineProfileSettings(
      runtime: runtime, httpsOnlyMode: { _ in true }, webKitData: data)
    try await addCookies("player.example")
    await #expect(throws: CocoaError.self) { try await backend.clearSiteData(profileID) }
    #expect(await cookies().isEmpty)
    await #expect(throws: CocoaError.self) { try await backend.clearCache(profileID) }
    #expect(cleared == [profileID, profileID])
  }

  // MARK: Deleted profiles

  @Test func aStoreThatCannotBeRemovedIsTriedAgain() async {
    let preferences = BrowserPreferencesStore()
    preferences.updateWebKit { $0.storesToRemove = [profileID] }
    var isInUse = true
    var removed: [UUID] = []
    let data = WebKitProfileData(
      savedStores: { [profileID] },
      removeStore: {
        if isInUse { throw CocoaError(.fileWriteUnknown) }
        removed.append($0)
      })
    await data.removeDeletedStores(noting: preferences) { _ in false }
    #expect(preferences.webKit.storesToRemove == [profileID])
    isInUse = false
    await data.removeDeletedStores(noting: preferences) { _ in false }
    #expect(removed == [profileID])
    #expect(preferences.webKit.storesToRemove.isEmpty)
  }

  @Test func theStoreOfAnExistingProfileIsNeverRemoved() async {
    let preferences = BrowserPreferencesStore()
    let deleted = UUID()
    let gone = UUID()
    preferences.updateWebKit { $0.storesToRemove = [profileID, deleted, gone] }
    var removed: [UUID] = []
    let data = WebKitProfileData(
      savedStores: { [profileID, deleted] }, removeStore: { removed.append($0) })
    await data.removeDeletedStores(noting: preferences) { $0 == profileID }
    #expect(removed == [deleted])
    #expect(preferences.webKit.storesToRemove.isEmpty)
  }

  // MARK: Preferences

  @Test func choicesSwitchAndNoticesSurviveARestart() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "preferences.json")
    let netflix = try #require(URL(string: "https://www.netflix.com/browse"))
    let other = UUID()
    let first = BrowserPreferencesStore(fileURL: file)
    #expect(first.webKit.opensListedSites)
    #expect(first.pageEngineRules(for: profileID).engine(for: netflix) == .webKit)
    first.choosePageEngine(.chromium, for: netflix, profileID: profileID)
    #expect(!first.hasSeenWebKitNotice(for: netflix, profileID: profileID))
    first.noteWebKitNotice(for: netflix, profileID: profileID)
    first.updateWebKit { $0.storesToRemove = [other] }

    first.flush()
    let second = BrowserPreferencesStore(fileURL: file)
    #expect(second.pageEngineChoices(for: profileID).sites == ["netflix.com"])
    #expect(second.pageEngineRules(for: profileID).engine(for: netflix) == .chromium)
    #expect(second.pageEngineRules(for: other).engine(for: netflix) == .webKit)
    #expect(second.hasSeenWebKitNotice(for: netflix, profileID: profileID))
    #expect(!second.hasSeenWebKitNotice(for: netflix, profileID: other))
    second.setOpensListedSitesInWebKit(false)
    try second.removeProfile(profileID)

    let third = BrowserPreferencesStore(fileURL: file)
    #expect(!third.webKit.opensListedSites)
    #expect(third.webKit.choices.isEmpty)
    #expect(third.webKit.seenNotices[profileID] == nil)
    #expect(third.webKit.storesToRemove == [other])
  }

  /// Written before the other fields existed. The rest of the file has to stay readable too.
  @Test func anOlderDocumentKeepsWhatItHas() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "preferences.json")
    let first = BrowserPreferencesStore(fileURL: file)
    first.setHttpsOnlyMode(false, for: profileID)
    first.setOpensListedSitesInWebKit(false)
    first.flush()
    var document = try #require(
      try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    for older in [["opensListedSites": false], [:]] {
      document["webKit"] = older
      try JSONSerialization.data(withJSONObject: document).write(to: file)
      let second = BrowserPreferencesStore(fileURL: file)
      #expect(!second.httpsOnlyModeEnabled(for: profileID))
      #expect(second.webKit.opensListedSites == older.isEmpty)
      #expect(second.webKit.choices.isEmpty && second.webKit.seenNotices.isEmpty)
      #expect(second.webKit.storesToRemove.isEmpty)
    }
  }

  /// The saved switch may be off, so nothing moves while it cannot be read.
  @Test func unreadablePreferencesMoveNothing() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try Data("not preferences".utf8).write(to: file)
    let preferences = BrowserPreferencesStore(fileURL: file)
    let netflix = try #require(URL(string: "https://www.netflix.com/"))
    #expect(preferences.pageEngineRules(for: profileID).engine(for: netflix) == .chromium)
  }

  // MARK: The host

  @Test func deletingAProfileRemovesItsStoreAndKeepsTheOthers() async throws {
    let deleted = UUID()
    let kept = UUID()
    try await saveWebKitCookies(forProfiles: [deleted, kept])
    let preferences = BrowserPreferencesStore()
    preferences.updateWebKit { $0.storesToRemove = [deleted, kept] }
    try await removeDeletedWebKitStores(noting: preferences) { $0 == kept }
    let saved = await WKWebsiteDataStore.allDataStoreIdentifiers
    #expect(!saved.contains(deleted))
    #expect(saved.contains(kept))
    preferences.updateWebKit { $0.storesToRemove = [kept] }
    try await removeDeletedWebKitStores(noting: preferences) { _ in false }
    #expect(await !WKWebsiteDataStore.allDataStoreIdentifiers.contains(kept))
  }

  /// The app ends after the profile is deleted and before WebKit lets go of its data.
  @Test func theStoreOfADeletedProfileGoesAfterARestart() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "preferences.json")
    let deleted = UUID()
    try await saveWebKitCookies(forProfiles: [deleted])
    let before = BrowserPreferencesStore(fileURL: file)
    before.updateWebKit { $0.storesToRemove.insert(deleted) }
    try before.removeProfile(deleted)
    let inUse = WebKitProfileData(removeStore: { _ in throw CocoaError(.fileWriteUnknown) })
    await inUse.removeDeletedStores(noting: before) { _ in false }
    #expect(await WKWebsiteDataStore.allDataStoreIdentifiers.contains(deleted))

    let after = BrowserPreferencesStore(fileURL: file)
    #expect(after.webKit.storesToRemove == [deleted])
    try await removeDeletedWebKitStores(noting: after) { _ in false }
    #expect(await !WKWebsiteDataStore.allDataStoreIdentifiers.contains(deleted))
    after.flush()
    #expect(BrowserPreferencesStore(fileURL: file).webKit.storesToRemove.isEmpty)
  }
}

private final class ClearingRuntime: ARCChromiumRuntime, @unchecked Sendable {
  nonisolated(unsafe) var failure: Error?

  override func clearProfileSiteData(
    forProfileID profileID: String, completion: @escaping @MainActor (Error?) -> Void
  ) {
    MainActor.assumeIsolated { completion(failure) }
  }

  override func clearCache(
    forProfileID profileID: String, completion: @escaping @MainActor (Error?) -> Void
  ) {
    MainActor.assumeIsolated { completion(failure) }
  }
}
