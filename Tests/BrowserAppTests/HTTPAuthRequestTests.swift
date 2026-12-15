// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct HTTPAuthRequestTests {
  private func challenges(_ ids: [String], in store: BrowserStore) throws -> [HTTPAuthRequest] {
    let tab = try #require(store.session.selectedSpace.selectedTab)
    return try ids.map { id in
      let request = try #require(
        HTTPAuthRequest(payload: [
          "id": id, "tabID": tab.id.uuidString,
          "profileID": store.session.selectedSpace.profileID.uuidString,
          "windowID": "window-1", "host": "example.test", "realm": "Members",
        ]))
      #expect(store.requestHTTPAuth(request))
      return request
    }
  }

  private func storeWithOpenTab() -> BrowserStore {
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://example.test/protected")!))
    return store
  }

  @Test func closingTheTabDismissesEveryChallengeWithoutAnswering() throws {
    let store = storeWithOpenTab()
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let requests = try challenges(["auth-1", "auth-2"], in: store)
    var decisions = 0
    store.onHTTPAuthDecision = { _, _, _ in decisions += 1 }
    #expect(store.sheet?.id == requests[0].sheetID)

    store.dismissHTTPAuth(forTabID: UUID())
    #expect(store.sheet?.id == requests[0].sheetID)
    #expect(store.consentRequests.count == 2)

    store.dismissHTTPAuth(forTabID: tab.id)
    #expect(store.sheet == nil)
    #expect(store.consentRequests.isEmpty)
    #expect(decisions == 0)

    store.resolveHTTPAuth(requests[0], username: "member", password: "secret")
    #expect(decisions == 0)
  }

  @Test func engineCancelDismissesOnlyThatChallengeAndPresentsTheNext() throws {
    let store = storeWithOpenTab()
    let requests = try challenges(["auth-1", "auth-2", "auth-3"], in: store)
    var decisions = 0
    store.onHTTPAuthDecision = { _, _, _ in decisions += 1 }

    store.dismissHTTPAuth("auth-3")
    #expect(store.sheet?.id == requests[0].sheetID)
    #expect(store.consentRequests.map(\.id) == [requests[0].sheetID, requests[1].sheetID])

    store.dismissHTTPAuth("auth-1")
    #expect(store.sheet?.id == requests[1].sheetID)
    #expect(store.consentRequests.map(\.id) == [requests[1].sheetID])

    store.dismissHTTPAuth("unknown")
    #expect(store.sheet?.id == requests[1].sheetID)

    store.resolveHTTPAuth(requests[0], username: "late", password: "late")
    store.resolveHTTPAuth(requests[2], username: "late", password: "late")
    #expect(decisions == 0)
    #expect(store.sheet?.id == requests[1].sheetID)

    store.dismissHTTPAuth("auth-2")
    #expect(store.sheet == nil)
    #expect(store.consentRequests.isEmpty)
    #expect(decisions == 0)
  }

  @Test func selectedChallengeSubmitsCredentialsOnlyOnce() throws {
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://example.test/protected")!))
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let request = try #require(
      HTTPAuthRequest(payload: [
        "id": "auth-1", "tabID": tab.id.uuidString,
        "profileID": store.session.selectedSpace.profileID.uuidString,
        "windowID": "window-1", "host": "example.test", "realm": "Members",
      ]))
    var decisions: [(String?, String?)] = []
    store.onHTTPAuthDecision = { _, username, password in
      decisions.append((username, password))
    }
    #expect(store.requestHTTPAuth(request))
    #expect(store.sheet?.id == request.sheetID)
    store.resolveHTTPAuth(request, username: "member", password: "secret")
    store.resolveHTTPAuth(request, username: "again", password: "again")
    #expect(decisions.count == 1)
    #expect(decisions[0].0 == "member")
    #expect(decisions[0].1 == "secret")
    #expect(store.sheet == nil)
  }

  @Test func parsesBoundedBasicAuthPromptFields() throws {
    let id = UUID().uuidString
    let tab = UUID().uuidString
    let profile = UUID().uuidString
    let request = try #require(
      HTTPAuthRequest(
        payload: [
          "id": id, "tabID": tab, "profileID": profile, "windowID": "window-1",
          "host": "example.test", "realm": "Members",
        ]))
    #expect(request.host == "example.test")
    #expect(request.realm == "Members")
    #expect(request.sheetID == "http-auth-\(id)")
  }

  @Test func rejectsMalformedOrOversizedPromptFields() {
    let base: [String: Any] = [
      "id": "1", "tabID": UUID().uuidString, "profileID": UUID().uuidString,
      "windowID": "window-1",
      "host": "example.test", "realm": "Members",
    ]
    #expect(HTTPAuthRequest(payload: base) != nil)
    #expect(HTTPAuthRequest(payload: base.merging(["host": ""]) { _, new in new }) == nil)
    #expect(
      HTTPAuthRequest(
        payload: base.merging(["realm": String(repeating: "x", count: 513)]) { _, new in new })
        == nil)
    #expect(HTTPAuthRequest(payload: base.merging(["id": ""]) { _, new in new }) == nil)
  }
}
