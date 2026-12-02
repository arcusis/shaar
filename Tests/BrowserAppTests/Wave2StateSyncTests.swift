// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct Wave2StateSyncTests {
  @Test func concurrentPermissionFramesKeepTheirConsentRequestsCurrent() throws {
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://example.test/page")!))
    let tab = try #require(store.session.selectedPage?.tab)
    let profileID = store.session.selectedSpace.profileID
    let origin = URL(string: "https://example.test")!
    let firstFrame = String(repeating: "a", count: 32)
    let secondFrame = String(repeating: "b", count: 32)
    let first = try #require(
      WebsitePermissionRequest(
        id: "frame-one", profileID: profileID, tabID: tab.id, pageURL: tab.url,
        requestingOrigin: origin, kinds: [.notifications], frameID: firstFrame))
    let second = try #require(
      WebsitePermissionRequest(
        id: "frame-two", profileID: profileID, tabID: tab.id, pageURL: tab.url,
        requestingOrigin: origin, kinds: [.notifications], frameID: secondFrame))
    store.rememberPermissionFrame(tab.id, frameID: firstFrame, origin: origin)
    store.rememberPermissionFrame(tab.id, frameID: secondFrame, origin: origin)
    var decisions: [String: Bool] = [:]
    store.onWebsitePermissionDecision = { id, accepted in decisions[id] = accepted }

    #expect(store.requestWebsitePermission(first))
    #expect(store.requestWebsitePermission(second))
    #expect(store.websitePermissionIsCurrent(first))
    #expect(store.websitePermissionIsCurrent(second))
    store.resolveWebsitePermission(first.id, accepted: true)
    store.resolveWebsitePermission(second.id, accepted: true)

    #expect(decisions == [first.id: true, second.id: true])
  }

  @Test func deadSharedModelsArePrunedOnRegistrationAndRefresh() {
    let countBefore = ExtensionManagerModel.modelEntryCountForTesting
    let runtime = Wave2ExtensionRuntime()
    let preferences = BrowserPreferencesStore(
      fileURL: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json"))
    var model: ExtensionManagerModel? = ExtensionManagerModel.shared(
      runtime: runtime, preferences: preferences, profileID: UUID())
    #expect(ExtensionManagerModel.modelEntryCountForTesting == countBefore + 1)

    model = nil
    ExtensionManagerModel.refreshInstalled()

    #expect(ExtensionManagerModel.modelEntryCountForTesting == countBefore)
  }
}

@MainActor
private final class Wave2ExtensionRuntime: ARCShaarRuntime {
  override func submitExtensionManage(
    forProfileID profileID: String, tabID: String?, payload: [String: Any],
    completion: @escaping (String?, Int) -> Void
  ) {
    completion(nil, 1)
  }
}
