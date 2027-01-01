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

  @Test func floatingBarConstantsAndIdentifiers() {
    #expect(FindFloatingBar.barHeight == 36)
    #expect(FindFloatingBar.overlayAlignment == .topTrailing)
    #expect(FindFloatingBar.closeShortcut == .cancelAction)
    #expect(FindFloatingBar.queryFieldIdentifier == "page-find-query")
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

  @Test func overlayShowsOnSinglePageAndHidesInSplitOrFullscreenModes() throws {
    let store = store()
    store.showPageFind()
    let find = try #require(store.pageFind)

    #expect(FindFloatingOverlay.visibleFindState(store: store)?.id == find.id)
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

  @Test func staleBarActionsCannotChangeAnotherFindSession() throws {
    let store = store()
    var requests = 0
    store.onFindRequest = { _, _ in
      requests += 1
      return true
    }
    store.showPageFind()
    let stale = try #require(store.pageFind)
    let bar = FindFloatingBar(store: store, state: stale)
    store.cycleSpace(by: 1)
    store.perform(.open(URL(string: "https://example.org/replacement")!))
    store.showPageFind()
    store.updatePageFindQuery("current query")
    let current = try #require(store.pageFind)
    store.receiveFindResult(
      tabID: current.tabID, requestID: current.requestID, count: 2, active: 1, final: true)

    bar.updateQuery("stale query")
    bar.move(forward: true)
    bar.close()

    #expect(store.pageFind?.id == current.id)
    #expect(store.pageFind?.query == "current query")
    #expect(requests == 1)
  }

  @Test func closingStaleBarPreservesReplacementFindSession() throws {
    let store = store()
    let tabID = try #require(store.session.selectedSpace.selectedTabID)
    store.showPageFind()
    let staleState = try #require(store.pageFind)

    store.nativeTabChanged(
      tabID, url: URL(string: "https://example.com/page?revision=2")!, title: "Updated")
    #expect(store.pageFind?.id == staleState.id)
    store.nativeDocumentCommitted(tabID, profileID: staleState.profileID)
    store.showPageFind()
    let replacement = try #require(store.pageFind)
    #expect(replacement.id != staleState.id)
    var stoppedTabs: [UUID] = []
    store.onStopFinding = { stoppedTabs.append($0) }

    FindFloatingBar(store: store, state: staleState).close()

    #expect(store.pageFind?.id == replacement.id)
    #expect(stoppedTabs.isEmpty)
  }

  @Test func narrowPaneShrinksCapsuleToFit300ptWithoutOverflow() throws {
    #expect(
      FindFloatingBar.effectiveMaxWidth(forAvailableWidth: nil) == FindFloatingBar.maxBarWidth)
    #expect(
      FindFloatingBar.effectiveMaxWidth(forAvailableWidth: 800) == FindFloatingBar.maxBarWidth)
    let narrowMax = FindFloatingBar.effectiveMaxWidth(forAvailableWidth: 300)
    #expect(narrowMax == 300 - FindFloatingBar.leadingMinimumInset - FindFloatingBar.trailingInset)
    #expect(narrowMax == 274)

    let store = store()
    store.onFindRequest = { _, _ in true }
    store.showPageFind()
    store.updatePageFindQuery("albatross")
    let searching = try #require(store.pageFind)
    store.receiveFindResult(
      tabID: searching.tabID, requestID: searching.requestID, count: 0, active: 0, final: true)
    let noMatches = try #require(store.pageFind)

    let host = NSHostingView(
      rootView: FindFloatingBar(store: store, state: noMatches, availableWidth: 300))
    host.layoutSubtreeIfNeeded()
    #expect(host.fittingSize.width <= narrowMax)
    #expect(host.fittingSize.height == FindFloatingBar.barHeight)
  }

  @Test func activeMatchOcclusionMovesCapsuleAwayFromOccludedCorner() throws {
    let widePane = CGSize(width: 900, height: 600)
    let capsuleWidth = FindFloatingBar.effectiveMaxWidth(forAvailableWidth: widePane.width)

    // Clear match below the capsule keeps default top-trailing alignment.
    #expect(
      FindFloatingBar.resolvedAlignment(
        for: CGRect(x: 640, y: 180, width: 80, height: 20),
        in: widePane,
        capsuleWidth: capsuleWidth,
        layoutDirection: .leftToRight
      ) == .topTrailing)

    // Match in top-right (LTR) shifts capsule to top-leading.
    #expect(
      FindFloatingBar.resolvedAlignment(
        for: CGRect(x: 720, y: 20, width: 80, height: 18),
        in: widePane,
        capsuleWidth: capsuleWidth,
        layoutDirection: .leftToRight
      ) == .topLeading)

    // Match in top-left (RTL, where top-trailing is on the left) shifts capsule to top-leading (right).
    #expect(
      FindFloatingBar.resolvedAlignment(
        for: CGRect(x: 40, y: 20, width: 80, height: 18),
        in: widePane,
        capsuleWidth: capsuleWidth,
        layoutDirection: .rightToLeft
      ) == .topLeading)

    // In a narrow 300pt pane where top-trailing and top-leading overlap, fall back to bottom-trailing.
    let narrowPane = CGSize(width: 300, height: 600)
    let narrowWidth = FindFloatingBar.effectiveMaxWidth(forAvailableWidth: narrowPane.width)
    #expect(
      FindFloatingBar.resolvedAlignment(
        for: CGRect(x: 120, y: 20, width: 60, height: 18),
        in: narrowPane,
        capsuleWidth: narrowWidth,
        layoutDirection: .leftToRight
      ) == .bottomTrailing)

    // Store persists and clears activeMatchRect across results.
    let store = store()
    store.onFindRequest = { _, _ in true }
    store.showPageFind()
    store.updatePageFindQuery("needle")
    let find = try #require(store.pageFind)
    let matchRect = CGRect(x: 710, y: 22, width: 70, height: 18)
    store.receiveFindResult(
      tabID: find.tabID, requestID: find.requestID, count: 3, active: 1, final: true,
      activeMatchRect: matchRect)
    #expect(store.pageFind?.activeMatchRect == matchRect)

    store.receiveFindResult(
      tabID: find.tabID, requestID: find.requestID, count: 0, active: 0, final: true)
    #expect(store.pageFind?.activeMatchRect == nil)
  }
}
