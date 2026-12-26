// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

struct CommandPanel: View {
  static let displayName = "Nativ"
  static let searchFieldIdentifier = "command-search"
  static var localizedDisplayName: String { ShellL10n.string(displayName) }
  static var searchPrompt: String {
    "\(localizedDisplayName) · \(ShellL10n.string("Search or enter address"))"
  }
  static var accessibilityDescription: String {
    "\(localizedDisplayName). \(ShellL10n.string("Search tabs, spaces, or the web"))"
  }
  @Bindable var store: BrowserStore
  let resultsHeight: CGFloat
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.layoutDirection) private var layoutDirection
  @FocusState private var searchIsFocused: Bool
  @FocusState private var focusedFilter: CommandFilter?
  @State private var movedSelection = false
  @Namespace private var selectionNamespace

  var body: some View {
    VStack(spacing: 0) {
      searchRow
      if !store.commandSections.results.isEmpty {
        Divider()
        resultsList
        Divider()
        footer
      }
    }
    .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 17))
    .clipShape(RoundedRectangle(cornerRadius: 17))
    .overlay {
      RoundedRectangle(cornerRadius: 17)
        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 1)
    }
    .shadow(color: .black.opacity(0.18), radius: 30, y: 16)
    .onChange(of: store.commandQuery) { _, _ in
      movedSelection = false
    }
    .onChange(of: store.commandFilter) { _, _ in
      movedSelection = true
    }
    .onKeyPress(.upArrow) {
      if focusedFilter != nil {
        searchIsFocused = true
        return .handled
      }
      if store.commandSections.results.isEmpty {
        focusedFilter = .actions
        return .handled
      }
      moveSelection(by: -1)
      return .handled
    }
    .onKeyPress(.downArrow) {
      if focusedFilter != nil {
        searchIsFocused = true
        return .handled
      }
      if store.commandSections.results.isEmpty {
        focusedFilter = .tabs
        return .handled
      }
      moveSelection(by: 1)
      return .handled
    }
    .onKeyPress(.tab, phases: .down) { press in
      if focusedFilter == nil, !press.modifiers.contains(.shift),
        store.activateCommandProviderKeyword()
      {
        return .handled
      }
      moveFocus(by: press.modifiers.contains(.shift) ? -1 : 1)
      return .handled
    }
    .onKeyPress(.leftArrow) {
      guard focusedFilter != nil else { return .ignored }
      moveFilterFocus(movingRight: false)
      return .handled
    }
    .onKeyPress(.rightArrow) {
      guard focusedFilter != nil else { return .ignored }
      moveFilterFocus(movingRight: true)
      return .handled
    }
    .onKeyPress(.return, phases: .down) { press in
      if let focusedFilter {
        applyFilter(focusedFilter)
        return .handled
      }
      guard press.modifiers.contains(.command) else { return .ignored }
      acceptCommandInNewTab()
      return .handled
    }
    .onExitCommand { store.dismissCommand() }
    .accessibilityLabel(Self.accessibilityDescription)
  }

  private var searchRow: some View {
    HStack(spacing: 12) {
      Image(systemName: "magnifyingglass")
        .font(.system(size: 19, weight: .light))
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      TextField(Self.searchPrompt, text: $store.commandQuery)
        .textFieldStyle(.plain)
        .font(.system(size: 20))
        .onKeyPress(.escape) {
          guard store.stopCurrentPage() else { return .ignored }
          return .handled
        }
        .focused($searchIsFocused)
        .background(
          WindowTextFieldFocusAnchor(
            focusRequest: store.commandFocusRequest,
            identifier: Self.searchFieldIdentifier,
            label: Self.searchPrompt,
            canFocus: { [store] in Self.canFocus(store: store) },
            expectedText: { [store] in store.commandQuery },
            selectAllIfMatching: { [store] in
              store.commandEditsCurrentURL ? store.commandQuery : nil
            },
            onFocused: {
              if focusedFilter != nil { focusedFilter = nil }
            },
            onSettled: { [store, request = store.commandFocusRequest] in
              // Command-T in an open panel asks again. The new keys wait for an empty field.
              guard request == store.commandFocusRequest else { return }
              store.earlyKeys.deliver { store.keyboardHolder }
            }
          )
        )
        .onSubmit { acceptCommand() }
        .accessibilityLabel(Self.searchPrompt)
        .accessibilityIdentifier(Self.searchFieldIdentifier)
      filterButtons
    }
    .padding(.horizontal, 16)
    .frame(height: BrowserChromeLayout.commandSearchHeight)
  }

  static func canFocus(store: BrowserStore) -> Bool {
    store.keyboardHolder == .commandPanel
  }

  private var filterButtons: some View {
    HStack(spacing: 6) {
      ForEach(CommandFilter.allCases) { filter in
        filterButton(filter)
      }
    }
  }

  private func filterButton(_ filter: CommandFilter) -> some View {
    let isSelected = store.commandFilter == filter
    return Button {
      applyFilter(filter)
    } label: {
      Image(systemName: filter.symbol)
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(isSelected ? Color.white : Color.primary)
        .frame(width: 36, height: 36)
        .background(
          isSelected ? Color.accentColor : Color.primary.opacity(0.07), in: Circle()
        )
        .overlay {
          Circle().strokeBorder(
            Color.accentColor.opacity(focusedFilter == filter ? 0.8 : 0), lineWidth: 2)
        }
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .focusable()
    .focused($focusedFilter, equals: filter)
    .onKeyPress(.return) {
      applyFilter(filter)
      return .handled
    }
    .help(filter.title)
    .accessibilityLabel(filter.title)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityIdentifier("command-filter-\(filter.rawValue)")
  }

  private func applyFilter(_ filter: CommandFilter) {
    store.commandFilter = store.commandFilter == filter ? nil : filter
    searchIsFocused = true
  }

  private func moveFocus(by offset: Int) {
    let next = CommandPanelKeyboard.nextFocus(from: focusedFilter, by: offset)
    searchIsFocused = next == nil
    focusedFilter = next
  }

  private func moveFilterFocus(movingRight: Bool) {
    guard let current = focusedFilter else { return }
    focusedFilter = CommandPanelKeyboard.nextFilter(
      from: current, movingRight: movingRight, layoutDirection: layoutDirection)
  }

  private var resultsList: some View {
    let sections = store.commandSections
    let results = sections.results
    let selection = store.commandSelection
    return ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 2) {
          ForEach(IndexedSection.list(sections)) { item in
            if !item.section.title.isEmpty {
              CommandSectionHeader(title: item.section.title)
            }
            ForEach(Array(item.section.results.enumerated()), id: \.element.id) { offset, result in
              row(result, isSelected: item.start + offset == selection)
            }
          }
        }
        .padding(8)
        // New results replace the rows in place; only the panel's resize animates.
        .transaction(value: results.map(\.id)) { $0.animation = nil }
      }
      .frame(height: resultsHeight)
      .onChange(of: selection) { _, index in
        guard results.indices.contains(index) else { return }
        proxy.scrollTo(results[index].id)
      }
    }
  }

  private func row(_ result: CommandResult, isSelected: Bool) -> some View {
    CommandResultButton(
      store: store, result: result, subtitle: subtitle(for: result),
      favicon: result.isLocalServer ? nil : favicon(for: result.action),
      actionHint: isSelected ? actionLabel(for: result) : nil, isSelected: isSelected,
      selectionNamespace: selectionNamespace
    )
    .id(result.id)
  }

  /// Only keyboard moves animate, so the highlight slides between rows without animating the
  /// rows themselves.
  private func moveSelection(by amount: Int) {
    movedSelection = true
    withAnimation(reduceMotion ? nil : .spring(duration: 0.2, bounce: 0.1)) {
      store.moveCommandSelection(by: amount)
    }
  }

  private var footer: some View {
    HStack {
      Text(Self.localizedDisplayName)
      Label(store.profileName, systemImage: "person.crop.circle")
      Spacer()
      ShellL10n.text("⇥ filter    ↑↓ select    ↩ open")
    }
    .font(.system(size: 10))
    .foregroundStyle(.secondary)
    .padding(.horizontal, 16)
    .padding(.vertical, 11)
  }

  private func acceptCommand() {
    if store.commandEditsCurrentURL, !movedSelection,
      let url = NavigationInput.destination(
        for: store.commandQuery,
        searchEngine: store.preferences.searchEngine(for: store.session.selectedSpace.profileID))
    {
      if let privatePage = store.privatePage,
        privatePage.navigateCurrentPage(to: url) || privatePage.pendingHTTP != nil
      {
        store.dismissCommand()
        return
      }
      if store.engine?.navigateCurrentPage(to: url) == true {
        store.dismissCommand()
        return
      }
    }
    store.acceptCommand()
  }

  func acceptCommandInNewTab() {
    guard let action = store.selectedCommandResult?.action else { return }
    if case .tab(_, let tabID) = action, let page = store.session.page(forTabID: tabID) {
      store.perform(.open(page.tab.url))
    } else if case .favorite(let profileID, let favoriteID) = action,
      profileID == store.session.selectedSpace.profileID,
      let favorite = store.session.favorites.first(where: {
        $0.id == favoriteID && $0.profileID == profileID
      })
    {
      let url = store.session.favoritePage(for: favoriteID)?.tab.url ?? favorite.originalURL
      store.perform(.open(url))
    } else if store.commandEditsCurrentURL, !movedSelection,
      let url = NavigationInput.destination(
        for: store.commandQuery,
        searchEngine: store.preferences.searchEngine(for: store.session.selectedSpace.profileID))
    {
      store.perform(.open(url))
    } else {
      store.perform(action)
    }
  }

  private func favicon(for action: CommandAction) -> NSImage? {
    let tabID: UUID
    switch action {
    case .tab(_, let id):
      guard store.session.spaces.contains(where: { $0.tabs.contains(where: { $0.id == id }) })
      else { return nil }
      tabID = id
    case .favorite(let profileID, let favoriteID):
      guard
        store.session.favorites.contains(where: { $0.id == favoriteID && $0.profileID == profileID }
        ),
        let page = store.session.favoritePage(for: favoriteID),
        store.session.profileID(forTabID: page.tab.id) == profileID
      else { return nil }
      tabID = page.tab.id
    default:
      return nil
    }
    return store.engine?.favicons[tabID]
  }

  private func subtitle(for result: CommandResult) -> String {
    guard case .tab(let spaceID, _) = result.action,
      let space = store.session.spaces.first(where: { $0.id == spaceID }),
      space.profileID != store.session.selectedSpace.profileID,
      let profile = store.session.profiles.first(where: { $0.id == space.profileID })
    else { return result.subtitle }
    return ShellL10n.format(
      "%@ · %@ profile", arguments: [.string(result.subtitle), .string(profile.name)])
  }

  private func actionLabel(for result: CommandResult) -> String {
    switch result.action {
    case .tab: ShellL10n.string("Switch to Tab")
    case .favorite: ShellL10n.string("Open Favorite")
    case .space: ShellL10n.string("Switch Space")
    case .folder: ShellL10n.string("Open Folder")
    case .reopen: ShellL10n.string("Reopen Tab")
    case .bookmark: ShellL10n.string("Open Bookmark")
    case .history: ShellL10n.string("Open")
    case .command: ShellL10n.string("Run Action")
    case .providerSearch: ShellL10n.string("Search Provider")
    case .open(let url):
      ShellL10n.string(isWebSearch(url) ? "Search Web" : "Open")
    }
  }

  func isWebSearch(_ url: URL) -> Bool {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      return false
    }
    return BrowserSearchEngine.allCases.contains { engine in
      let endpoint = engine.searchEndpoint
      guard let expected = URLComponents(string: endpoint.url),
        components.scheme == expected.scheme, components.host == expected.host,
        components.path == expected.path
      else { return false }
      return components.queryItems?.contains {
        $0.name == endpoint.queryName && !($0.value ?? "").isEmpty
      } == true
    }
  }
}

enum CommandPanelKeyboard {
  static func nextFocus(from current: CommandFilter?, by offset: Int) -> CommandFilter? {
    CommandFilter.cycled(from: current, by: offset)
  }

  static func nextFilter(
    from current: CommandFilter, movingRight: Bool, layoutDirection: LayoutDirection
  ) -> CommandFilter {
    let filters = CommandFilter.allCases
    let index = filters.firstIndex(of: current) ?? 0
    let movesForward = movingRight != (layoutDirection == .rightToLeft)
    let offset = movesForward ? 1 : -1
    return filters[(index + offset + filters.count) % filters.count]
  }
}

/// A launcher row built from values, so moving the selection re-renders only the rows it leaves
/// and enters.
private struct CommandResultButton: View {
  let store: BrowserStore
  let result: CommandResult
  let subtitle: String
  let favicon: NSImage?
  let actionHint: String?
  let isSelected: Bool
  let selectionNamespace: Namespace.ID

  var body: some View {
    Button {
      store.perform(result.action)
    } label: {
      CommandResultRow(
        result: result, subtitle: subtitle, favicon: favicon, actionHint: actionHint
      )
      .background {
        if isSelected { selectionHighlight }
      }
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }

  /// One shared highlight that slides between rows as the selection moves.
  private var selectionHighlight: some View {
    RoundedRectangle(cornerRadius: 8)
      .fill(Color.accentColor.opacity(0.15))
      .overlay {
        RoundedRectangle(cornerRadius: 8)
          .strokeBorder(Color.accentColor.opacity(0.38), lineWidth: 1)
      }
      .matchedGeometryEffect(id: "selection", in: selectionNamespace)
  }
}

/// A section with the flat index of its first row, so keyboard selection spans sections.
private struct IndexedSection: Identifiable {
  let section: CommandSection
  let start: Int
  var id: String { section.id }

  static func list(_ sections: [CommandSection]) -> [IndexedSection] {
    var start = 0
    return sections.map { section in
      defer { start += section.results.count }
      return IndexedSection(section: section, start: start)
    }
  }
}
