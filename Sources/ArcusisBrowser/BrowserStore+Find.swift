// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import CoreGraphics
import Foundation

extension BrowserStore {
  var canFindCurrentPage: Bool {
    sheet == nil && !showsHistoryPage
      && session.selectedPage.map { rendererFailures[$0.tab.id] == nil } == true
  }

  func showPageFind() {
    if let tabID = session.selectedPage?.tab.id,
      let inspector = engine?.inspectors[tabID] ?? privatePage?.inspectors[tabID],
      InspectorFindRouting.routeFind(
        inspector: inspector, window: inspector.presentation.hostView?.window ?? NSApp.keyWindow)
    {
      return
    }
    if engine?.fileViewerPane.handleFindShortcut() == true {
      return
    }
    guard canFindCurrentPage, let tab = session.selectedPage?.tab else { return }
    if engine?.handleNativeFileFindShortcut(tab.id) == true { return }
    closeLibraryDrawer()
    dismissCommand()
    engine?.dismissExtensionList()
    if var current = pageFind, current.matches(session) {
      current.focusRequest = UUID()
      pageFind = current
    } else {
      dismissPageFind()
      pageFind = PageFindState(
        profileID: session.selectedSpace.profileID, tabID: tab.id)
    }
    earlyKeys.start(for: .findField)
  }

  func updatePageFindQuery(_ query: String) {
    guard var current = pageFind, current.matches(session), current.query != query else { return }
    if !current.unavailable,
      current.query.compare(query, options: .caseInsensitive) == .orderedSame
    {
      current.query = query
      pageFind = current
      return
    }
    current.query = query
    current.matchCount = nil
    current.activeMatch = 0
    current.activeMatchRect = nil
    current.unavailable = false
    issueFind(current, forward: true)
  }

  func movePageFind(forward: Bool) {
    guard let current = pageFind, current.matches(session), current.canMove else { return }
    issueFind(current, forward: forward)
  }

  private func issueFind(_ value: PageFindState, forward: Bool) {
    var current = value
    current.requestID = UUID()
    current.searching = !current.query.isEmpty
    pageFind = current
    if current.query.isEmpty {
      onStopFinding?(current.tabID)
    } else if onFindRequest?(current, forward) != true {
      current.searching = false
      current.unavailable = true
      pageFind = current
    }
  }

  func receiveFindResult(
    tabID: UUID, requestID: UUID, count: Int, active: Int, final: Bool,
    activeMatchRect: CGRect? = nil
  ) {
    guard var current = pageFind, current.matches(session), current.tabID == tabID,
      current.requestID == requestID, !current.query.isEmpty
    else { return }
    if count >= 0 { current.matchCount = count }
    if active >= 0 { current.activeMatch = active }
    if let count = current.matchCount { current.activeMatch = min(current.activeMatch, count) }
    if current.matchCount == 0 {
      current.activeMatchRect = nil
    } else if let activeMatchRect {
      current.activeMatchRect = activeMatchRect
    }
    current.searching = !final
    pageFind = current
  }

  /// For a page that reports whether a match exists, but not how many there are.
  func receiveFindMatch(
    tabID: UUID, requestID: UUID, found: Bool, activeMatchRect: CGRect? = nil
  ) {
    guard pageFind?.requestID == requestID else { return }
    pageFind?.countsMatches = false
    receiveFindResult(
      tabID: tabID, requestID: requestID, count: found ? 1 : 0, active: 0, final: true,
      activeMatchRect: found ? activeMatchRect : nil)
  }

  func dismissPageFind(for tabID: UUID) {
    if pageFind?.tabID == tabID { dismissPageFind() }
  }

  func dismissPageFind() {
    guard let current = pageFind else { return }
    pageFind = nil
    earlyKeys.fieldClosed()
    onStopFinding?(current.tabID)
  }
}
