// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct PageFindStateTests {
  @Test(arguments: ["?lang=fr", "/chapter/2"])
  func findSurvivesHistoryChangesWithoutRestartingTheSearch(path: String) throws {
    var session = BrowserSession.fresh()
    let opened = session.open(URL(string: "https://find.example/article")!)
    let id = try #require(opened)
    let store = BrowserStore(session: session)
    var requests: [Bool] = []
    store.onFindRequest = { _, forward in
      requests.append(forward)
      return true
    }
    store.showPageFind()
    store.updatePageFindQuery("text")
    let initial = try #require(store.pageFind)
    store.receiveFindResult(
      tabID: id, requestID: initial.requestID, count: 3, active: 1, final: false)
    let address = try #require(
      URL(string: path, relativeTo: session.selectedPage?.tab.url)?.absoluteURL)
    store.nativeTabChanged(id, url: address, title: "Chapter")
    let current = try #require(store.pageFind)
    #expect(current.id == initial.id && current.focusRequest == initial.focusRequest)
    #expect(current.query == "text" && current.matchCount == 3)
    #expect(store.keyboardHolder == .findField)
    #expect(requests == [true])
    store.receiveFindResult(
      tabID: id, requestID: initial.requestID, count: 4, active: 2, final: true)
    #expect(store.pageFind?.matchCount == 4)
    store.movePageFind(forward: false)
    let previous = try #require(store.pageFind)
    store.receiveFindResult(
      tabID: id, requestID: previous.requestID, count: 4, active: 1, final: true)
    store.movePageFind(forward: true)
    store.updatePageFindQuery("texts")
    #expect(requests == [true, false, true, true])
    #expect(store.pageFind?.query == "texts")
  }
}
