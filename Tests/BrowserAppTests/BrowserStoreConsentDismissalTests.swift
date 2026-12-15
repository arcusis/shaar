// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct BrowserStoreConsentDismissalTests {
  private func openStore() throws -> (store: BrowserStore, tab: BrowserTab) {
    let store = BrowserStore()
    store.perform(.open(try #require(URL(string: "https://example.test/protected"))))
    let tab = try #require(store.session.selectedSpace.selectedTab)
    return (store, tab)
  }

  private func authRequest(id: String, tab: BrowserTab, store: BrowserStore) throws
    -> HTTPAuthRequest
  {
    try #require(
      HTTPAuthRequest(payload: [
        "id": id, "tabID": tab.id.uuidString,
        "profileID": store.session.selectedSpace.profileID.uuidString,
        "windowID": "window-1", "host": "example.test", "realm": "Members",
      ]))
  }

  private func chooserRequest(id: String, tab: BrowserTab, store: BrowserStore) throws
    -> DeviceChooserRequest
  {
    DeviceChooserRequest(
      id: id, tabID: tab.id, profileID: store.session.selectedSpace.profileID, pageURL: tab.url,
      origin: try #require(URL(string: "https://example.test")), transport: .usb, options: [],
      bluetoothUnavailable: false, canGrant: false)
  }

  @Test func engineDismissalClearsOnlyThePromptItNamesAndShowsTheNext() throws {
    let (store, tab) = try openStore()
    let first = try authRequest(id: "first", tab: tab, store: store)
    let second = try authRequest(id: "second", tab: tab, store: store)
    var decisions = 0
    store.onHTTPAuthDecision = { _, _, _ in decisions += 1 }
    #expect(store.requestHTTPAuth(first))
    #expect(store.requestHTTPAuth(second))
    #expect(store.sheet?.id == first.sheetID)

    store.dismissHTTPAuth("unknown")
    #expect(store.sheet?.id == first.sheetID)

    store.dismissHTTPAuth("first")

    #expect(store.sheet?.id == second.sheetID)
    #expect(store.consentRequests.map(\.id) == [second.sheetID])
    #expect(decisions == 0)
  }

  @Test func dismissingAQueuedPromptLeavesThePresentedOneOpen() throws {
    let (store, tab) = try openStore()
    let first = try authRequest(id: "first", tab: tab, store: store)
    let second = try authRequest(id: "second", tab: tab, store: store)
    #expect(store.requestHTTPAuth(first))
    #expect(store.requestHTTPAuth(second))

    store.dismissHTTPAuth("second")

    #expect(store.sheet?.id == first.sheetID)
    #expect(store.consentRequests.map(\.id) == [first.sheetID])
  }

  @Test func closingATabDismissesItsPromptsWithoutSendingADecision() throws {
    let (store, tab) = try openStore()
    var decisions = 0
    store.onHTTPAuthDecision = { _, _, _ in decisions += 1 }
    store.dismissHTTPAuth(forTabID: tab.id)
    #expect(store.consentRequests.isEmpty)

    #expect(store.requestHTTPAuth(try authRequest(id: "one", tab: tab, store: store)))
    #expect(store.requestHTTPAuth(try authRequest(id: "two", tab: tab, store: store)))
    store.dismissHTTPAuth(forTabID: UUID())
    #expect(store.consentRequests.count == 2)

    store.dismissHTTPAuth(forTabID: tab.id)

    #expect(store.consentRequests.isEmpty)
    #expect(store.sheet == nil)
    #expect(decisions == 0)
  }

  @Test func rejectedCredentialsReachChromiumAsADecline() throws {
    let (store, tab) = try openStore()
    let request = try authRequest(id: "decline", tab: tab, store: store)
    var decisions: [(String?, String?)] = []
    store.onHTTPAuthDecision = { _, username, password in decisions.append((username, password)) }
    #expect(store.requestHTTPAuth(request))

    store.resolveHTTPAuth(request, username: nil, password: nil)

    #expect(decisions.count == 1)
    #expect(decisions[0].0 == nil)
    #expect(decisions[0].1 == nil)
    #expect(store.sheet == nil)
  }

  @Test func engineDismissedChooserClearsTheSheetWithoutADecision() throws {
    let (store, tab) = try openStore()
    let first = try chooserRequest(id: "first", tab: tab, store: store)
    let second = try chooserRequest(id: "second", tab: tab, store: store)
    var decisions = 0
    store.onDeviceChooserDecision = { _, _ in decisions += 1 }
    #expect(store.requestDeviceChooser(first))
    #expect(store.requestDeviceChooser(second))

    store.dismissDeviceChooserFromEngine("missing")
    #expect(store.sheet?.id == first.sheetID)
    store.dismissDeviceChooserFromEngine("first")

    #expect(store.sheet?.id == second.sheetID)
    #expect(decisions == 0)
  }

  @Test func resolvingAChooserWithoutAGrantReportsNoOption() throws {
    let (store, tab) = try openStore()
    let request = try chooserRequest(id: "deny", tab: tab, store: store)
    var reported: [String?] = []
    store.onDeviceChooserDecision = { _, optionID in reported.append(optionID) }
    #expect(store.requestDeviceChooser(request))

    store.resolveDeviceChooser("deny", optionID: "device-1")
    store.resolveDeviceChooser("deny", optionID: "device-1")

    #expect(reported.count == 1)
    #expect(reported[0] == nil)
    #expect(store.sheet == nil)
  }
}
