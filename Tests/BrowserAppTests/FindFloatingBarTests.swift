// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Foundation
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct FindFloatingBarTests {
  private func store() -> BrowserStore {
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://example.com/page")!))
    return store
  }

  @Test func defaultPresentationStyleIsFloatingCapsule() {
    #expect(FindPresentationStyle.current == .floatingCapsule)
    #expect(FindFloatingBar.barHeight == 36)
    #expect(FindFloatingBar.overlayAlignment == .topTrailing)
    #expect(FindFloatingBar.closeShortcut == .cancelAction)
    #expect(FindFloatingBar.queryFieldIdentifier == PageFindBar.queryFieldIdentifier)
  }

  @Test func compactStatusFormatsActiveAndTotalMatchesWithSlash() throws {
    let store = store()
    store.onFindRequest = { _, _ in true }
    store.showPageFind()
    #expect(FindFloatingBar.compactStatus(for: try #require(store.pageFind)) == "")

    store.updatePageFindQuery("typography")
    let searching = try #require(store.pageFind)
    #expect(FindFloatingBar.compactStatus(for: searching) == searching.status)

    store.receiveFindResult(
      tabID: searching.tabID, requestID: searching.requestID, count: 14, active: 3, final: true)
    let matched = try #require(store.pageFind)
    #expect(FindFloatingBar.compactStatus(for: matched) == "3 / 14")

    store.receiveFindResult(
      tabID: matched.tabID, requestID: matched.requestID, count: 0, active: 0, final: true)
    let empty = try #require(store.pageFind)
    #expect(FindFloatingBar.compactStatus(for: empty) == empty.status)
  }

  @Test func submitMovesForwardForReturnAndBackwardForShiftReturn() {
    #expect(FindFloatingBar.submitMovesForward(modifiers: []))
    #expect(FindFloatingBar.submitMovesForward(modifiers: [.command]))
    #expect(!FindFloatingBar.submitMovesForward(modifiers: [.shift]))
    #expect(!FindFloatingBar.submitMovesForward(modifiers: [.shift, .command]))
  }

  @Test func overlayShowsOnSinglePageAndHidesInLegacyOrFullscreenModes() throws {
    let store = store()
    store.showPageFind()
    let find = try #require(store.pageFind)

    #expect(FindFloatingOverlay.visibleFindState(store: store)?.id == find.id)
    #expect(FindFloatingOverlay.visibleFindState(store: store, style: .legacyBar) == nil)
    #expect(FindFloatingOverlay.visibleFindState(store: store, paneTabID: find.tabID) == nil)
  }

  @Test func overlayInSplitViewBelongsOnlyToSearchedPane() throws {
    let store = store()
    let firstID = try #require(store.session.selectedSpace.selectedTabID)
    store.perform(.open(URL(string: "https://example.com/second")!))
    let secondID = try #require(store.session.selectedSpace.selectedTabID)
    #expect(firstID != secondID)
    store.splitTabs(firstID, secondID)
    #expect(store.selectedSplit != nil)
    let searchedID = try #require(store.session.selectedSpace.selectedTabID)
    let siblingID = searchedID == firstID ? secondID : firstID

    store.showPageFind()
    let find = try #require(store.pageFind)
    #expect(find.tabID == searchedID)

    #expect(FindFloatingOverlay.visibleFindState(store: store) == nil)
    #expect(
      FindFloatingOverlay.visibleFindState(store: store, paneTabID: searchedID)?.id == find.id)
    #expect(FindFloatingOverlay.visibleFindState(store: store, paneTabID: siblingID) == nil)
  }

  @Test func floatingBarUpdatesMovesAndGuardsAgainstStaleSessions() throws {
    let store = store()
    var requests: [(PageFindState, Bool)] = []
    store.onFindRequest = { state, forward in
      requests.append((state, forward))
      return true
    }
    var stopped: [UUID] = []
    store.onStopFinding = { stopped.append($0) }

    store.showPageFind()
    let state = try #require(store.pageFind)
    let bar = FindFloatingBar(store: store, state: state)

    bar.updateQuery("needle")
    let current = try #require(store.pageFind)
    store.receiveFindResult(
      tabID: current.tabID, requestID: current.requestID, count: 4, active: 2, final: true)
    bar.move(forward: false)
    #expect(requests.count == 2)
    #expect(requests[0].1)
    #expect(!requests[1].1)

    bar.close()
    #expect(store.pageFind == nil)
    #expect(stopped == [current.tabID])

    // Stale bar actions after close must be ignored.
    bar.updateQuery("stale")
    bar.move(forward: true)
    #expect(store.pageFind == nil)
    #expect(requests.count == 2)
  }
}
