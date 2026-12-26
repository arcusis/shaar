// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import Testing

@testable import ArcusisBrowser

@MainActor @Suite(.serialized)
struct SidebarVoiceOverAccessibilityTests {
  @Test func panesKeepTheirOwnNamesAndActionsWhenTitlesDoNotFit() throws {
    let first = UUID()
    let second = UUID()
    var selections: [UUID] = []
    var separated: [UUID] = []
    var closed: [UUID] = []
    let row = SidebarSplitRow(
      segments: [
        .init(id: first, title: "Mail", pageTitle: "Mail", favicon: nil, isPinned: true),
        .init(
          id: second, title: " ", favicon: nil, address: "https://news.example",
          status: SidebarTabStatus(isSleeping: true)),
      ], focusedID: first, isSelected: true,
      onSelect: { selections.append($0) }, onClose: { closed.append($0) },
      onUnsplit: { separated.append($0) },
      onDrag: { .tab(sessionID: UUID(), sourceSpaceID: UUID(), tabID: $0) })
    let page = UnseenPage(row, size: NSSize(width: 100, height: 36))
    defer { page.close() }
    #expect(page.host.window?.isVisible == false)
    let buttons = page.elements.filter { $0.role == .button }
    #expect(buttons.count == 2)
    let one = try #require(page.element("sidebar-split-pane-\(first)"))
    let two = try #require(page.element("sidebar-split-pane-\(second)"))
    #expect(one.text == "Mail, Pinned, pane 1")
    #expect(two.text == "https://news.example, Sleeping, pane 2")
    #expect(one.isSelected && !two.isSelected)
    #expect(page.elements.count { $0.text.contains("Mail") } == 1)
    #expect(page.elements.contains { $0.text == "Split View, 2 tabs" })
    page.press(two) { !selections.isEmpty }
    #expect(selections == [second])
    #expect(two.actions.map(\.name).contains("Separate from Split"))
    #expect(two.actions.map(\.name).contains("Close tab"))
    _ = two.actions.first { $0.name == "Separate from Split" }?.handler?()
    _ = one.actions.first { $0.name == "Close tab" }?.handler?()
    page.settle()
    #expect(separated == [second])
    #expect(closed == [first])
    #expect(selections == [second])
  }

  @Test func foldersAndAudioTrackTheCorrectTab() throws {
    let store = BrowserStore(
      sessionFile: nil, session: try CountedSidebar.session(tabCount: 24, spaceCount: 2))
    let tabs = store.session.selectedSpace.tabs
    let page = UnseenPage(BrowserSidebar(store: store), size: NSSize(width: 220, height: 960))
    defer { page.close() }
    let folder = try #require(page.button("Folder 0, pinned folder"))
    #expect(folder.value as? String == "expanded")
    page.press(folder) { store.session.selectedSpace.folders[0].isCollapsed }
    #expect(page.button("Folder 0, pinned folder")?.value as? String == "collapsed")

    store.media.update(tabs[4].id, state: .init(playbackState: .playing))
    store.media.update(tabs[1].id, state: .init(playbackState: .playing, muted: true))
    store.noteTabSleeping(tabs[3].id)
    page.settle()
    let first = try #require(page.element("sidebar-split-pane-\(tabs[3].id)"))
    let second = try #require(page.element("sidebar-split-pane-\(tabs[4].id)"))
    #expect(first.text.contains("Sleeping"))
    #expect(!second.text.contains("Sleeping"))
    #expect(second.value as? String == "Playing audio")
    #expect(page.element("sidebar-tab-select-\(tabs[1].id)")?.value as? String == "Muted")
    store.media.update(tabs[4].id, state: .init(playbackState: .playing, volume: 0))
    page.settle()
    #expect(page.element("sidebar-split-pane-\(tabs[4].id)")?.value as? String != "Playing audio")
  }

  @Test func historyHasOneNameAndAnActionWithoutHovering() throws {
    let store = BrowserStore(session: .fresh())
    store.showsHistoryPage = true
    let page = UnseenPage(SidebarHistoryRow(store: store), size: NSSize(width: 220, height: 40))
    defer { page.close() }
    let history = try #require(page.button("History"))
    #expect(history.isSelected)
    #expect(history.actions.map(\.name).contains("Close History"))
  }

  @Test(arguments: ["en_US", "he_IL"])
  func visitTimeBelongsToThePageButton(locale: String) throws {
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let visit = HistoryVisit(address: "https://news.example/", title: "news.example", date: date)
    let day = HistoryDays.list(
      visits: [visit], closedTabs: [], openTabIDs: [], filter: HistoryFilter(profileID: UUID()),
      times: date..<date.addingTimeInterval(1))
    let text = HistoryDateText(calendar: .current, today: date, locale: Locale(identifier: locale))
    let row = HistoryRow(
      page: try #require(day.first?.pages.first), icon: nil, spaceName: nil, search: "",
      isSelected: true, isCompact: false, text: text,
      colors: HistoryColors(space: BrowserSession.fresh().selectedSpace, scheme: .light),
      actions: HistoryRowActions(
        open: { _ in }, openInBackground: { _ in }, reopen: { _ in }, delete: { _ in },
        deleteWebsite: { _ in }, showWebsite: { _ in }, copyLink: { _ in }))
    let page = UnseenPage(row, size: NSSize(width: 700, height: HistoryRow.height))
    defer { page.close() }
    let label = ShellL10n.format(
      "%@, %@", arguments: [.string("news.example"), .string(text.dayAndMonth(date))])
    let button = try #require(page.button(label))
    #expect(button.value as? String == text.time(date))
    #expect(!page.has(text.time(date)))
    #expect(page.button("Delete from History") != nil)
  }

  @Test func hebrewPaneCountsAndTabStates() {
    for (count, label) in [
      (1, "תצוגה מפוצלת, לשונית אחת"), (2, "תצוגה מפוצלת, שתי לשוניות"),
      (3, "תצוגה מפוצלת, 3 לשוניות"),
    ] {
      #expect(
        BrowserLocalization.plural(
          "Split View, %d tabs", count: count, table: "Shell", language: .hebrew)
          == label)
    }
    for (key, expected) in [
      ("Playing audio", "משמיעה שמע"), ("Muted", "מושתקת"), ("expanded", "מורחבת"),
      ("collapsed", "מכווצת"), ("Browser toolbar", "סרגל הכלים של הדפדפן"),
    ] {
      #expect(BrowserLocalization.string(key, table: "Shell", language: .hebrew) == expected)
    }
    #expect(
      PanelsL10n.string("Mini window toolbar", language: .hebrew) == "סרגל הכלים של חלון המיני")
  }

  @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft])
  func toolbarOrder(direction: LayoutDirection) throws {
    let store = BrowserStore(session: .fresh())
    store.sidebarIsVisible = false
    let chrome = UnseenPage(
      BrowserChromeSurface(store: store, engine: nil).environment(\.layoutDirection, direction),
      size: NSSize(width: 800, height: 44))
    defer { chrome.close() }
    let names = chrome.elements.filter { $0.role == .button }.map(\.text)
    #expect(
      Array(names.prefix(4)) == [
        "Show sidebar (Command-S)", "Back", "Forward", "Reload (Command-R)",
      ])
    #expect(chrome.elements.contains { $0.text == "Browser toolbar" })
    #expect(chrome.element("browser.chrome.address") != nil)
    store.showsHistoryPage = true
    chrome.settle()
    let history = try #require(chrome.element("browser.chrome.history"))
    #expect(history.text == "History")
    #expect(history.role?.rawValue == "AXHeading")
    store.showsHistoryPage = false

    let mini = MiniBrowserWindow(
      store: store, engine: nil, destinations: store.session.spaces,
      destination: store.session.selectedSpaceID, onNavigate: { _ in },
      onDestination: { _ in true }, onOpen: {})
    let page = UnseenPage(
      mini.environment(\.layoutDirection, direction), size: NSSize(width: 680, height: 520))
    defer { page.close() }
    let order = ["Mini window toolbar", "Enter address", "Space", "Open in Space"]
    #expect(page.elements.map(\.text).filter(order.contains) == order)
    #expect(
      page.elements.contains {
        $0.role?.rawValue == "AXHeading" && $0.text == "Enter an address to get started"
      })
    #expect(page.host.window?.isVisible == false)
  }
}
