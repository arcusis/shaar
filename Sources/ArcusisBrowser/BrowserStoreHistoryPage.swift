// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore

/// What the History page needs from outside its window.
struct HistoryCommands {
  /// Nil with an engine that does not know history by day.
  let makeSource: () -> (any HistorySource)?
  let clear: () -> Void
  let showSettings: () -> Void
}

extension BrowserStore {
  /// The page, or the Library with an engine that does not know history by day.
  func showHistory() {
    guard !isPrivate, sheet == nil else { return }
    guard let page = historyPage ?? makeHistoryPage() else { return showLibrary(.history) }
    dismissCommand()
    dismissPageFind()
    closeLibraryDrawer()
    engine?.extensionPanel = nil
    if historyPage == nil {
      historyPage = page
      page.open()
    } else if !showsHistoryPage {
      page.show(profileID: session.selectedSpace.profileID)
      page.historyChanged()
    }
    showsHistoryPage = true
  }

  private func makeHistoryPage() -> HistoryPageModel? {
    historyCommands?.makeSource().map {
      HistoryPageModel(source: $0, profileID: session.selectedSpace.profileID)
    }
  }

  func historyChanged(ofProfile profileID: UUID) {
    guard showsHistoryPage, let historyPage, historyPage.filter.profileID == profileID else {
      return
    }
    historyPage.historyChanged()
  }

  func historyClearing(ofProfile profileID: UUID) {
    guard let historyPage, historyPage.filter.profileID == profileID else { return }
    historyPage.historyClearing()
  }

  func closeHistoryPage() {
    historyPage?.deleteNow()
    historyPage = nil
    showsHistoryPage = false
  }

  /// The page closes with its profile. A tab that is chosen takes the place of the page, and the
  /// page keeps its row. If the tab behind the page is closed, another one is chosen by itself,
  /// and the page stays.
  func updateHistoryPage(after previous: BrowserSession) {
    if let page = historyPage, !session.profiles.contains(where: { $0.id == page.filter.profileID })
    {
      closeHistoryPage()
    }
    guard showsHistoryPage else { return }
    let tabBehind = previous.selectedPage?.tab.id
    if session.selectedSpaceID == previous.selectedSpaceID {
      guard session.selectedPage?.tab.id != tabBehind else { return }
      if let tabBehind, session.page(forTabID: tabBehind) == nil { return }
    }
    showsHistoryPage = false
  }

  /// Whether a command of the menu is for the page. Nil if the page does not change it.
  func historyPageCanPerform(_ command: BrowserMenuCommand) -> Bool? {
    switch command {
    case .find, .closeTab, .reload: true
    case .back: session.selectedPage != nil
    case .forward, .hardReload, .stopLoading, .findNext, .findPrevious: false
    default: nil
    }
  }

  /// False if the command is not for the page.
  func performOnHistoryPage(_ command: BrowserMenuCommand) -> Bool {
    switch command {
    case .find: historyPage?.startSearch()
    case .closeTab: closeHistoryPage()
    case .reload: historyPage?.open()
    case .back: showsHistoryPage = false
    default: return false
    }
    return true
  }

  /// Opens the page in a Space of its profile, the one in front if it is of that profile.
  func openHistoryPage(_ page: HistoryDayPage, inBackground: Bool) {
    guard sheet == nil, let profileID = historyPage?.filter.profileID,
      let url = LibraryAddress.destination(page.id.address),
      let space = ([session.selectedSpace] + session.spaces).first(where: {
        $0.profileID == profileID
      })
    else { return }
    _ = openTab(url, in: space.id, isSelected: !inBackground)
  }

  func copyHistoryLink(_ page: HistoryDayPage) {
    if let url = URL(string: page.id.address) { _ = copyURL(url) }
  }

  func historyIcon(for page: HistoryDayPage, profileID: UUID) -> NSImage? {
    faviconCache?.icon(forHost: page.website, profileID: profileID)
  }
}
