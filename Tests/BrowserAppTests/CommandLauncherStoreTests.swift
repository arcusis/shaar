// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserTestSupport
import Testing

@testable import ArcusisBrowser
@testable import BrowserCore

@MainActor
private final class LauncherCommandState {
  var available: [LauncherCommand]

  init(_ available: [LauncherCommand]) {
    self.available = available
  }
}

@Suite(.keyboardTurn) @MainActor
struct CommandLauncherTypingTests {
  @Test func returningFromAFilterContinuesTheExistingQuery() async throws {
    let store = BrowserStore()
    store.showCommand()
    let page = UnseenPage(
      CommandPanel(store: store, resultsHeight: 280), size: NSSize(width: 640, height: 400))
    defer { page.close() }
    let window = try #require(page.host.window)
    #expect(!window.isVisible)
    try #require(await eventually { window.firstResponder is NSTextView })
    page.type("café")
    #expect(store.commandQuery == "café")
    #expect(window.makeFirstResponder(nil))
    page.settle()
    page.press(try #require(page.element("command-filter-tabs"))) {
      store.commandFilter == .tabs
    }
    try #require(await eventually { window.firstResponder is NSTextView })
    let editor = try #require(window.firstResponder as? NSTextView)
    #expect(store.commandFilter == .tabs)
    editor.insertText(" noir", replacementRange: editor.selectedRange())
    page.settle()
    #expect(store.commandQuery == "café noir")
    #expect(!window.isVisible)
  }
}

@Suite @MainActor
struct CommandLauncherStoreTests {
  @Test func typingAfterFilteringAnAddressUsesOnlyTheCurrentScope() throws {
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://notes.example")!))
    store.showAddressEditor()
    #expect(store.submitsTypedAddress)
    store.commandQuery = "not"
    store.commandFilter = .tabs
    store.commandQuery += "es"
    #expect(!store.submitsTypedAddress)
    #expect(store.selectedCommandResult?.title == "notes.example")
    store.commandFilter = .bookmarks
    #expect(store.commandQuery == "notes")
    #expect(!store.submitsTypedAddress)
    store.acceptCommand()
    #expect(store.commandIsOpen)
    #expect(store.session.selectedSpace.tabs.count == 1)
    store.commandFilter = nil
    #expect(store.submitsTypedAddress)
    #expect(store.selectedCommandResult?.isOpen == true)
  }

  @Test func repeatedFieldWritesAndChangingActionsCannotRedirectReturn() {
    let commands = ["Open A", "Open B", "Open C"].map {
      LauncherCommand(id: $0, title: $0, detail: "", symbol: "square")
    }
    let state = LauncherCommandState(commands)
    let store = BrowserStore()
    var ran: [String] = []
    store.launcherActions = LauncherActions(available: { state.available }, run: { ran.append($0) })
    store.showCommand()
    store.commandFilter = .actions
    store.commandQuery = "Op"
    store.moveCommandSelection(by: 1)
    store.commandQuery = "Op"
    store.commandFilter = .actions
    #expect(store.selectedCommandResult?.action == .command("Open B"))
    state.available.remove(at: 1)
    store.acceptCommand()
    #expect(ran.isEmpty)
    #expect(store.commandIsOpen)
    store.commandQuery += "en C"
    store.acceptCommand()
    #expect(ran == ["Open C"])
  }

  @Test func addressEditorSelectsCurrentURLForEditing() throws {
    let store = BrowserStore()
    let url = URL(string: "https://current.example/path")!
    store.perform(.open(url))

    store.showAddressEditor()

    #expect(store.commandIsOpen)
    #expect(store.commandEditsCurrentURL)
    #expect(store.commandQuery == url.absoluteString)
  }

  @Test func actionsAppearOnlyWhenAHostCanRunThem() {
    let store = BrowserStore()
    store.showCommand()
    store.commandFilter = .actions
    #expect(store.results.isEmpty)

    store.launcherActions = LauncherActions(available: { LauncherCommands.catalog }, run: { _ in })
    #expect(store.results.map(\.action).contains(.command(BrowserMenuCommand.splitView.rawValue)))
  }

  @Test func providerSearchesUseOnlyTheSelectedProfilesConnectedProvider() throws {
    let store = BrowserStore()
    let profileID = store.session.selectedSpace.profileID
    store.showCommand()
    store.commandQuery = "quarterly plan"
    #expect(!store.results.contains { if case .providerSearch = $0.action { true } else { false } })

    store.preferences.setAccount(
      ConnectedAccount(provider: .google, email: "work@example.test"), for: profileID)
    #expect(!store.results.contains { if case .providerSearch = $0.action { true } else { false } })
    store.commandQuery = "gmail"
    #expect(store.activateCommandProviderKeyword())
    store.commandQuery = "gmail quarterly plan"
    let googleRows = store.results.filter {
      if case .providerSearch = $0.action { return true }
      return false
    }
    #expect(googleRows.map(\.subtitle) == ["Gmail"])

    store.preferences.setAccount(
      ConnectedAccount(provider: .microsoft, email: "work@example.test"), for: profileID)
    store.commandQuery = "outlook"
    #expect(store.activateCommandProviderKeyword())
    store.commandQuery = "outlook quarterly plan"
    let microsoftRows = store.results.filter {
      if case .providerSearch = $0.action { return true }
      return false
    }
    #expect(microsoftRows.map(\.subtitle) == ["Outlook"])

    store.preferences.removeAccount(.google, for: profileID)
    store.preferences.removeAccount(.microsoft, for: profileID)
    store.preferences.setAccount(
      ConnectedAccount(provider: .apple, email: "work@example.test"), for: profileID)
    #expect(!store.results.contains { if case .providerSearch = $0.action { true } else { false } })
  }

  @Test func everyConnectedProviderOffersItsOwnSearchAtTheSameTime() throws {
    let store = BrowserStore()
    let profileID = store.session.selectedSpace.profileID
    for provider in [AccountProvider.google, .microsoft, .apple] {
      store.preferences.setAccount(
        ConnectedAccount(provider: provider, email: "work@example.test"), for: profileID)
    }
    store.showCommand()

    for (keyword, service) in [("gmail", "Gmail"), ("outlook", "Outlook")] {
      store.commandQuery = keyword
      #expect(store.activateCommandProviderKeyword())
      store.commandQuery = "\(keyword) quarterly plan"
      let rows = store.results.filter {
        if case .providerSearch = $0.action { return true }
        return false
      }
      #expect(rows.map(\.subtitle) == [service])
    }
    store.preferences.removeAccount(.google, for: profileID)
    store.commandQuery = "gmail"
    #expect(!store.activateCommandProviderKeyword())
  }

  @Test func providerSearchOpensInTheSelectedSpaceAndClosesCommandT() throws {
    let store = BrowserStore()
    let profileID = store.session.selectedSpace.profileID
    store.preferences.setAccount(
      ConnectedAccount(provider: .google, email: "work@example.test"), for: profileID)
    store.showCommand()
    store.commandQuery = "gmail"
    #expect(store.activateCommandProviderKeyword())
    store.commandQuery = "gmail quarterly plan"

    #expect(store.selectedCommandResult?.title == "Search Gmail for “quarterly plan”")
    store.acceptCommand()

    #expect(
      store.session.selectedPage?.tab.url.absoluteString
        == "https://mail.google.com/mail/u/0/#search/quarterly%20plan")
    #expect(!store.commandIsOpen)
  }

  @Test func actionsListOnlyWhatTheHostEnablesUnderItsCurrentTitle() {
    let store = BrowserStore()
    let closeTab = LauncherCommand(
      id: BrowserMenuCommand.closeTab.rawValue, title: "Close tab", detail: "Tabs", symbol: "x")
    let reopen = LauncherCommand(
      id: BrowserMenuCommand.reopenClosed.rawValue, title: "Reopen last closed tab",
      detail: "Tabs", symbol: "arrow.uturn.backward")
    let commandState = LauncherCommandState([closeTab])
    store.launcherActions = LauncherActions(available: { commandState.available }, run: { _ in })
    store.showCommand()
    store.commandFilter = .actions
    #expect(store.results.map(\.title) == ["Close tab"])

    commandState.available = [closeTab.retitled("Close window"), reopen]
    #expect(store.results.map(\.title) == ["Close window", "Reopen last closed tab"])

    commandState.available = []
    #expect(store.results.isEmpty)
  }

  @Test func runningAnActionClosesTheLauncherBeforeTheHostCommand() {
    let store = BrowserStore()
    var ran: [(String, Bool)] = []
    store.launcherActions = LauncherActions(
      available: { LauncherCommands.catalog }, run: { ran.append(($0, store.commandIsOpen)) })
    store.showCommand()

    store.perform(.command(BrowserMenuCommand.newSpace.rawValue))

    #expect(ran.map(\.0) == [BrowserMenuCommand.newSpace.rawValue])
    #expect(ran.map(\.1) == [false])
    #expect(!store.commandIsOpen)
  }

  @Test func plainWordsWithNoHitsStillSearchTheWebOnEnter() throws {
    let store = BrowserStore()
    store.launcherActions = LauncherActions(available: { LauncherCommands.catalog }, run: { _ in })
    store.showCommand()
    store.commandQuery = "history"

    #expect(store.selectedCommandResult?.isOpen == true)
    #expect(store.results.map(\.action).contains(.command(BrowserMenuCommand.history.rawValue)))
    store.acceptCommand()
    let url = try #require(store.session.selectedPage?.tab.url)
    #expect(url.host() == "www.google.com")
  }

  @Test func catalogReusesMenuTitlesAndShortcutsWithoutLauncherCommands() throws {
    let ids = LauncherCommands.catalog.map(\.id)
    for included in [BrowserMenuCommand.newSpace, .settings, .splitView, .sidebar] {
      #expect(ids.contains(included.rawValue))
    }
    for excluded in [BrowserMenuCommand.newTab, .search, .quit, .closeWindow] {
      #expect(!ids.contains(excluded.rawValue))
    }
    let split = try #require(
      LauncherCommands.catalog.first { $0.id == BrowserMenuCommand.splitView.rawValue })
    #expect(split.title == "Split View")
    #expect(split.detail == "Tabs · ⌃⇧=")
    #expect(LauncherCommands.catalog.allSatisfy { !$0.title.hasSuffix("…") })
  }

  @Test func filterChangesResetSelectionAndReopeningClearsTheFilter() {
    let store = BrowserStore()
    for index in 0..<3 {
      store.perform(.open(URL(string: "https://filter-\(index).example")!))
    }
    store.showCommand()
    store.moveCommandSelection(by: 2)
    #expect(store.commandSelection == 2)

    store.cycleCommandFilter(by: 1)
    #expect(store.commandFilter == .tabs)
    #expect(store.commandSelection == 0)
    store.cycleCommandFilter(by: -1)
    #expect(store.commandFilter == nil)

    store.commandFilter = .history
    store.dismissCommand()
    store.showCommand()
    #expect(store.commandFilter == nil)
  }

  @Test func selectionKeepsItsRowWhenResultsChangeAndClampsWhenItIsGone() throws {
    let store = BrowserStore()
    let ids = try (0..<3).map {
      let opened = store.session.open(URL(string: "https://row-\($0).example")!)
      return try #require(opened)
    }
    store.showCommand()
    let target = CommandAction.tab(space: store.session.selectedSpaceID, tab: ids[2])
    let targetIndex = try #require(store.results.firstIndex { $0.action == target })
    store.moveCommandSelection(by: targetIndex)
    #expect(store.selectedCommandResult?.action == target)

    store.session.closeTab(ids[0])
    #expect(store.selectedCommandResult?.action == target)
    #expect(store.commandSelection == targetIndex - 1)

    store.session.closeTab(ids[2])
    #expect(!store.results.contains { $0.action == target })
    #expect(store.commandSelection == min(targetIndex, store.results.count - 1))
  }

  @Test func keyboardSelectionSpansSuggestionSections() throws {
    let store = BrowserStore()
    let opened = store.session.open(URL(string: "https://pinned.example")!)
    let pinned = try #require(opened)
    store.session.togglePin(pinned)
    store.perform(.open(URL(string: "https://open.example")!))
    store.showCommand()
    let sections = store.commandSections
    #expect(sections.map(\.title) == ["Open Tabs", "Favorites & Pinned"])

    store.moveCommandSelection(by: 10)
    #expect(store.commandSelection == store.results.count - 1)
    #expect(
      store.results[store.commandSelection].action
        == .tab(space: store.session.selectedSpaceID, tab: pinned))
    store.acceptCommand()
    #expect(store.session.selectedPage?.tab.id == pinned)
    #expect(!store.commandIsOpen)
  }

  @Test func emptyStateCapsFavoritesAndPinnedTabsSeparately() throws {
    let store = BrowserStore()
    let profileID = store.session.selectedSpace.profileID
    for index in 0..<8 {
      let opened = store.session.open(URL(string: "https://pin-\(index).example")!)
      let id = try #require(opened)
      store.session.togglePin(id)
      store.session.addFavorite(
        profileID: profileID, originalURL: URL(string: "https://fav-\(index).example")!)
    }
    store.showCommand()

    let favorites = try #require(store.commandSections.first { $0.id == "favorites" })
    let kinds = favorites.results.map(\.symbol)
    #expect(kinds.count(where: { $0 == "star.fill" }) == CommandLauncher.suggestedFavoriteLimit)
    #expect(kinds.count(where: { $0 != "star.fill" }) == CommandLauncher.suggestedPinnedLimit)
  }

  @Test func tabsChipListsUpToTheFilteredLimitOfOpenAndClosedTabs() throws {
    let store = BrowserStore()
    var closing: [UUID] = []
    for index in 0..<(CommandLauncher.filteredLimit + 5) {
      let opened = store.session.open(URL(string: "https://chip-\(index).example")!)
      let id = try #require(opened)
      if index < 5 { closing.append(id) }
    }
    for id in closing { store.session.closeTab(id) }
    store.showCommand()
    store.commandFilter = .tabs

    let sections = store.commandSections
    #expect(sections.first { $0.id == "tabs" }?.results.count == CommandLauncher.filteredLimit)
    #expect(sections.first { $0.id == "recently-closed" }?.results.count == 5)
  }
}
