// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

struct LibrarySpacesOverview: View {
  static let cardWidth: CGFloat = 280

  static func spaceSelectionTraits(isSelected: Bool) -> AccessibilityTraits {
    isSelected ? .isSelected : []
  }

  let store: BrowserStore
  let query: String
  let onSelectSpace: (UUID) -> Void
  let onSelectTab: (UUID, UUID) -> Void
  let onEditSpace: (UUID) -> Void
  let onCreateSpace: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var colorScheme
  @State private var selection = LibraryTabSelection()
  @State private var edgeScroll: LibraryEdgeScroll

  init(
    store: BrowserStore,
    query: String,
    onSelectSpace: @escaping (UUID) -> Void,
    onSelectTab: @escaping (UUID, UUID) -> Void,
    onEditSpace: @escaping (UUID) -> Void,
    onCreateSpace: @escaping () -> Void,
    edgeScroll: LibraryEdgeScroll = LibraryEdgeScroll()
  ) {
    _edgeScroll = State(initialValue: edgeScroll)
    self.store = store
    self.query = query
    self.onSelectSpace = onSelectSpace
    self.onSelectTab = onSelectTab
    self.onEditSpace = onEditSpace
    self.onCreateSpace = onCreateSpace
  }

  var body: some View {
    GeometryReader { geometry in
      ScrollView(.horizontal) {
        LazyHStack(spacing: 24) {
          ForEach(visibleSpaces) { space in
            spaceCard(space)
              .id(space.id)
              .frame(width: Self.cardWidth, height: max(0, geometry.size.height - 24))
          }
          Button(action: onCreateSpace) {
            Label(PanelsL10n.string("New Space"), systemImage: "plus")
              .font(.system(size: 14, weight: .semibold))
              .foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, maxHeight: .infinity)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(PanelsL10n.string("New Space"))
          .frame(width: Self.cardWidth, height: max(0, geometry.size.height - 24))
          .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14))
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 8)
        // macOS scrolls the strip at its edges only while something under the pointer takes the
        // drag. This covers the gaps between the cards; a drop there changes nothing.
        .dropDestination(for: SidebarTransfer.self) { _, _ in false }
        .onDropSessionUpdated { edgeScroll.follow($0.phase, over: "strip") }
        .background(LibraryEdgeScrollAnchor(edgeScroll: edgeScroll).accessibilityHidden(true))
      }
      .scrollIndicators(.visible)
      .accessibilityLabel(PanelsL10n.string("Spaces"))
    }
    .background(Color(nsColor: .windowBackgroundColor))
  }

  private var visibleSpaces: [LibrarySpaceCard] {
    LibrarySpacesOverviewModel.cards(in: store.session, query: query)
  }

  private var isSearching: Bool {
    !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private func spaceCard(_ card: LibrarySpaceCard) -> some View {
    LibrarySpaceCardView(
      store: store, card: card, selection: selection, edgeScroll: edgeScroll,
      isSearching: isSearching,
      onSelectSpace: onSelectSpace,
      onSelectTab: onSelectTab, onEditSpace: onEditSpace,
      reduceMotion: reduceMotion, colorScheme: colorScheme)
  }
}

private struct LibrarySpaceCardView: View {
  let store: BrowserStore
  let card: LibrarySpaceCard
  let selection: LibraryTabSelection
  let edgeScroll: LibraryEdgeScroll
  let isSearching: Bool
  let onSelectSpace: (UUID) -> Void
  let onSelectTab: (UUID, UUID) -> Void
  let onEditSpace: (UUID) -> Void
  let reduceMotion: Bool
  let colorScheme: ColorScheme

  private var tint: Color { card.space.themeColor }
  private var isSelected: Bool { store.session.selectedSpaceID == card.space.id }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      content
      footer
    }
    .background(cardBackground)
    .modifier(
      LibrarySpaceDropTarget(
        store: store, spaceID: card.space.id, selection: selection, edgeScroll: edgeScroll,
        reduceMotion: reduceMotion)
    )
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isSelected)
  }

  private var header: some View {
    LibrarySpaceCardHeader(
      store: store, space: card.space, profileName: card.profileName,
      profileSymbol: card.profileSymbol, profileTint: profileTint, onSelectSpace: onSelectSpace,
      onEditSpace: onEditSpace)
  }

  /// Uncolored profiles take the Space's tint so the badge still reads as part of the card.
  private var profileTint: Color {
    card.profileRGB.map(Color.init(spaceRGB:)) ?? tint
  }

  @ViewBuilder
  private var content: some View {
    if card.items.isEmpty {
      VStack(spacing: 9) {
        Image(systemName: "rectangle.stack")
          .font(.system(size: 22, weight: .light)).foregroundStyle(.secondary)
        Text(PanelsL10n.string("No tabs or folders")).font(.callout).foregroundStyle(.secondary)
        Text(PanelsL10n.string("This Space is ready when you are."))
          .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .accessibilityElement(children: .combine)
    } else {
      LibrarySpaceItemsView(
        store: store, card: card, tint: tint, selection: selection, isSearching: isSearching,
        onSelectTab: onSelectTab)
    }
  }

  private var footer: some View {
    HStack {
      HStack {
        Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
        Spacer()
      }
      .contentShape(Rectangle())
      .draggable(store.beginSpaceDrag(card.space.id))
      .accessibilityHidden(true)
      Menu {
        SpaceMenuContent(store: store, space: card.space)
      } label: {
        Image(systemName: "ellipsis")
          .spoken(as: PanelsL10n.format("Space options for %@", .string(card.space.name)))
      }
      .menuStyle(.borderlessButton)
      .fixedSize()
    }
    .font(.system(size: 13, weight: .medium))
    .foregroundStyle(.secondary)
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
  }

  private var cardShape: RoundedRectangle { RoundedRectangle(cornerRadius: 14) }

  /// Every card carries its Space's theme color; the selected one is outlined in it.
  private var cardBackground: some View {
    cardShape
      .fill(tint.opacity(colorScheme == .dark ? 0.22 : 0.16))
      .overlay { cardShape.strokeBorder(tint.opacity(isSelected ? 0.9 : 0), lineWidth: 2) }
  }

}

private struct LibrarySpaceCardHeader: View {
  let store: BrowserStore
  let space: BrowserSpace
  let profileName: String
  let profileSymbol: String
  let profileTint: Color
  let onSelectSpace: (UUID) -> Void
  let onEditSpace: (UUID) -> Void

  var body: some View {
    HStack(spacing: 8) {
      Button {
        guard
          LibrarySpacesOverviewModel.canSelectSpace(
            spaceID: space.id, profileID: space.profileID, in: store.session)
        else { return }
        onSelectSpace(space.id)
      } label: {
        HStack(spacing: 8) {
          SymbolImage(symbol: space.symbol)
            .frame(width: 16)
            .accessibilityHidden(true)
          Text(space.name)
            .font(.system(size: 14, weight: .semibold))
            .lineLimit(1)
          Spacer(minLength: 0)
          Label {
            Text(profileName)
          } icon: {
            SymbolImage(symbol: profileSymbol)
          }
          .font(.system(size: 10, weight: .medium))
          .lineLimit(1)
          .padding(.horizontal, 6)
          .padding(.vertical, 4)
          .background(profileTint.opacity(0.28), in: Capsule())
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .draggable(store.beginSpaceDrag(space.id))
      .help(PanelsL10n.format("Select %@", .string(space.name)))
      .accessibilityLabel(
        PanelsL10n.format("Select Space %@, Profile %@", .string(space.name), .string(profileName))
      )
      .accessibilityAddTraits(
        LibrarySpacesOverview.spaceSelectionTraits(
          isSelected: store.session.selectedSpaceID == space.id))
      Button {
        guard
          LibrarySpacesOverviewModel.canEdit(
            spaceID: space.id, profileID: space.profileID, in: store.session)
        else { return }
        onEditSpace(space.id)
      } label: {
        Image(systemName: "pencil")
          .font(.system(size: 12))
          .frame(width: 22, height: 24)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .foregroundStyle(.secondary)
      .help(PanelsL10n.format("Edit %@", .string(space.name)))
      .accessibilityLabel(PanelsL10n.format("Edit %@", .string(space.name)))
    }
    .padding(.horizontal, 16)
    .padding(.top, 16)
    .padding(.bottom, 10)
  }
}

private struct LibrarySpaceItemsView: View {
  let store: BrowserStore
  let card: LibrarySpaceCard
  let tint: Color
  let selection: LibraryTabSelection
  let isSearching: Bool
  let onSelectTab: (UUID, UUID) -> Void
  @State private var collapsedFolders: Set<UUID> = []

  var body: some View {
    let items = visibleItems
    let firstTodayID = card.firstTodayID
    ScrollView(.vertical) {
      LazyVStack(alignment: .leading, spacing: 3) {
        ForEach(items) { item in
          if item.id == firstTodayID {
            Divider().padding(.vertical, 5)
          }
          row(item)
        }
      }
      .padding(.horizontal, 9)
      .padding(.vertical, 8)
    }
    .scrollIndicators(.automatic)
    .accessibilityLabel(PanelsL10n.format("Tabs and folders in %@", .string(card.space.name)))
    .onChange(of: isSearching) { _, searching in
      if searching { collapsedFolders.removeAll() }
    }
  }

  private var visibleItems: [LibrarySpaceCardItem] {
    guard !collapsedFolders.isEmpty else { return card.items }
    var hiddenDepth: Int?
    return card.items.filter { item in
      let depth: Int
      switch item {
      case .folder(_, let value), .tab(_, let value): depth = value
      }
      if let hidden = hiddenDepth {
        if depth > hidden { return false }
        hiddenDepth = nil
      }
      if case .folder(let folder, _) = item, collapsedFolders.contains(folder.id) {
        hiddenDepth = depth
      }
      return true
    }
  }

  @ViewBuilder
  private func row(_ item: LibrarySpaceCardItem) -> some View {
    switch item {
    case .folder(let folder, let depth):
      Button {
        if collapsedFolders.contains(folder.id) {
          collapsedFolders.remove(folder.id)
        } else {
          collapsedFolders.insert(folder.id)
        }
      } label: {
        HStack(spacing: 8) {
          Image(systemName: collapsedFolders.contains(folder.id) ? "folder" : "folder.fill")
            .frame(width: 16)
          Text(folder.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
          Spacer(minLength: 0)
        }
        .padding(.leading, min(CGFloat(depth) * 13, 52))
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .draggable(
        store.beginSidebarDrag(
          .folder(
            sessionID: store.dragSessionID, sourceSpaceID: card.space.id, folderID: folder.id))
      )
      .contextMenu {
        LibraryMoveToSpaceMenu(store: store, space: card.space) { target in
          store.moveFolder(folder.id, from: card.space.id, to: target)
        }
      }
      .accessibilityLabel(PanelsL10n.format("Folder: %@", .string(folder.name)))
      .accessibilityValue(
        PanelsL10n.string(collapsedFolders.contains(folder.id) ? "Collapsed" : "Expanded"))
    case .tab(let tab, let depth):
      tabButton(tab, depth: depth)
    }
  }

  private func tabButton(_ tab: BrowserTab, depth: Int) -> some View {
    let space = card.space
    let selected =
      store.session.selectedSpaceID == space.id
      && space.selectedFavoriteID == nil && space.selectedTabID == tab.id
    let marked = selection.tabIDs.contains(tab.id)
    return Button {
      press(tab)
    } label: {
      tabLabel(tab, selected: selected)
        .padding(.leading, min(CGFloat(depth) * 13, 52))
        .background(rowFill(selected: selected, marked: marked), in: rowShape)
        .contentShape(rowShape)
    }
    .buttonStyle(.plain)
    .draggable(
      store.beginSidebarDrag(
        .tab(sessionID: store.dragSessionID, sourceSpaceID: space.id, tabID: tab.id))
    ) {
      dragPreview(tab)
    }
    .contextMenu {
      LibraryTabMenu(store: store, space: space, tabID: tab.id, selection: selection)
    }
    .help(
      [tab.displayName, tab.titleBehindName, tab.url.absoluteString].compactMap { $0 }
        .joined(separator: "\n")
    )
    .accessibilityLabel(
      LibrarySpaceItemsAccessibility.tabLabel(
        title: tab.displayName, address: tab.url.absoluteString)
    )
    .accessibilityAddTraits(selected || marked ? .isSelected : [])
  }

  private var rowShape: RoundedRectangle { RoundedRectangle(cornerRadius: 9) }

  private func rowFill(selected: Bool, marked: Bool) -> Color {
    if marked { return Color.accentColor.opacity(0.16) }
    return selected ? tint.opacity(0.12) : .clear
  }

  /// Command and Shift mark tabs, as in any list; a plain click goes to the tab.
  private func press(_ tab: BrowserTab) {
    let modifiers = NSEvent.modifierFlags
    if modifiers.contains(.command) { return selection.toggle(tab.id) }
    if modifiers.contains(.shift) { return selection.extend(to: tab.id, in: visibleTabIDs) }
    let space = card.space
    guard
      LibrarySpacesOverviewModel.canSelectTab(
        spaceID: space.id, profileID: space.profileID, tabID: tab.id, in: store.session)
    else { return }
    onSelectTab(space.id, tab.id)
  }

  private var visibleTabIDs: [UUID] {
    visibleItems.compactMap { item in
      if case .tab(let tab, _) = item { return tab.id }
      return nil
    }
  }

  private func dragPreview(_ tab: BrowserTab) -> some View {
    let count = selection.moving(tab.id).count
    return HStack(spacing: 4) {
      tabLabel(tab, selected: false)
      if count > 1 {
        Text(ShellL10n.plural("%d tabs", count: count))
          .font(.system(size: 11, weight: .semibold))
          .padding(.trailing, 9)
      }
    }
    .frame(width: 262)
    .background(.regularMaterial, in: rowShape)
  }

  private func tabLabel(_ tab: BrowserTab, selected: Bool) -> some View {
    HStack(spacing: 9) {
      if let favicon = store.favicon(for: tab, profileID: card.space.profileID) {
        Image(nsImage: favicon).resizable().scaledToFit().frame(width: 16, height: 16)
      } else {
        Image(systemName: tab.isPinned ? "pin.fill" : "globe")
          .font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 16)
      }
      VStack(alignment: .leading, spacing: 2) {
        Text(
          tab.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? tab.url.absoluteString : tab.displayName
        )
        .font(.system(size: 14)).lineLimit(1)
      }
      Spacer(minLength: 0)
      if selected {
        Image(systemName: "checkmark.circle.fill")
          .font(.system(size: 13)).foregroundStyle(tint).accessibilityLabel(
            PanelsL10n.string("Selected"))
      }
    }
    .padding(.horizontal, 9)
    .padding(.vertical, 7)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

enum LibrarySpaceItemsAccessibility {
  static func tabLabel(title: String, address: String) -> String {
    let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedTitle.isEmpty, title != address else { return address }
    let accessibleTitle = title
    return "\(accessibleTitle), \(address)"
  }
}

enum LibrarySpaceCardItem: Identifiable {
  case folder(BrowserFolder, depth: Int)
  case tab(BrowserTab, depth: Int)

  var id: String {
    switch self {
    case .folder(let folder, _): "folder-\(folder.id)"
    case .tab(let tab, _): "tab-\(tab.id)"
    }
  }
}

struct LibrarySpaceCard: Identifiable {
  let space: BrowserSpace
  let profile: BrowserProfile?
  let items: [LibrarySpaceCardItem]
  let firstTodayID: String?

  init(space: BrowserSpace, profile: BrowserProfile?, items: [LibrarySpaceCardItem]) {
    self.space = space
    self.profile = profile
    self.items = items
    self.firstTodayID =
      items.first { item in
        switch item {
        case .folder(let folder, _): return !folder.isPinned
        case .tab(let tab, _): return !tab.isPinned
        }
      }?.id
  }

  var id: UUID { space.id }
  var profileName: String { profile?.name ?? PanelsL10n.string("Profile") }
  var profileSymbol: String { profile?.displaySymbol ?? BrowserProfile.defaultSymbol }
  var profileRGB: SpaceRGBColor? { profile.flatMap { ProfileColorChoice(profile: $0).rgb } }
}

enum LibrarySpacesOverviewModel {
  static func cards(in session: BrowserSession, query: String) -> [LibrarySpaceCard] {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let profiles = Dictionary(uniqueKeysWithValues: session.profiles.map { ($0.id, $0) })
    return session.spaces.compactMap { space in
      let profile = profiles[space.profileID]
      let spaceMatches =
        needle.isEmpty || contains(space.name, needle) || contains(profile?.name ?? "", needle)
      var items = space.orderedSidebarItems(includingCollapsed: true).compactMap {
        item -> LibrarySpaceCardItem? in
        switch item {
        case .folder(let folder, let depth): return .folder(folder, depth: depth)
        case .tab(let tab, let depth): return .tab(tab, depth: depth)
        }
      }
      if !spaceMatches && !needle.isEmpty {
        let foldersByID = Dictionary(
          space.folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let matchingFolderIDs = Set(space.folders.filter { contains($0.name, needle) }.map(\.id))
        var folderPathCache: [UUID: [UUID]] = [:]
        func folderPathIDs(to id: UUID?) -> [UUID] {
          guard let id else { return [] }
          if let cached = folderPathCache[id] { return cached }
          var path: [UUID] = []
          var next: UUID? = id
          var visited: Set<UUID> = []
          while let current = next,
            let folder = foldersByID[current],
            visited.insert(current).inserted
          {
            path.append(current)
            next = folder.parentID
          }
          folderPathCache[id] = path
          return path
        }
        var visibleFolderIDs = matchingFolderIDs
        for folder in space.folders {
          let path = folderPathIDs(to: folder.id)
          if path.contains(where: matchingFolderIDs.contains) {
            visibleFolderIDs.formUnion(path)
          }
        }
        let matchingTabIDs = Set(
          space.tabs.filter { tab in
            let path = folderPathIDs(to: tab.folderID)
            return tabMatches(tab, needle) || path.contains(where: matchingFolderIDs.contains)
          }.map(\.id))
        for tab in space.tabs where matchingTabIDs.contains(tab.id) {
          visibleFolderIDs.formUnion(folderPathIDs(to: tab.folderID))
        }
        items = items.filter { item in
          switch item {
          case .folder(let folder, _):
            return visibleFolderIDs.contains(folder.id)
          case .tab(let tab, _):
            return matchingTabIDs.contains(tab.id)
          }
        }
      }
      if !spaceMatches && items.isEmpty { return nil }
      return LibrarySpaceCard(space: space, profile: profile, items: items)
    }
  }

  static func canEdit(spaceID: UUID, profileID: UUID, in session: BrowserSession) -> Bool {
    canSelectSpace(spaceID: spaceID, profileID: profileID, in: session)
  }

  static func canSelectSpace(spaceID: UUID, profileID: UUID, in session: BrowserSession) -> Bool {
    session.spaces.contains { $0.id == spaceID && $0.profileID == profileID }
  }

  static func canSelectTab(
    spaceID: UUID, profileID: UUID, tabID: UUID, in session: BrowserSession
  ) -> Bool {
    session.spaces.contains { space in
      space.id == spaceID && space.profileID == profileID && space.tabs.contains { $0.id == tabID }
    }
  }

  private static func tabMatches(_ tab: BrowserTab, _ query: String) -> Bool {
    contains(tab.displayName, query) || contains(tab.title, query)
      || contains(tab.url.absoluteString, query)
  }

  private static func contains(_ value: String, _ query: String) -> Bool {
    value.localizedStandardContains(query)
  }
}
