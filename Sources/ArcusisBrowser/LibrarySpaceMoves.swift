// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

extension BrowserStore {
  /// Whether a dragged item would change anything on the card of this Space. The Space it comes
  /// from is no destination: the drop there would only push the item to the end of its section.
  func librarySpaceCard(_ spaceID: UUID, takes item: SidebarTransfer) -> Bool {
    switch item {
    case .tab(let session, let source, _), .folder(let session, let source, _):
      session != dragSessionID || source != spaceID
    case .space(_, let dragged): dragged != spaceID
    default: true
    }
  }

  /// `marked` are the tabs marked in the overview. They move together when the dragged tab is
  /// one of them. A dragged Space goes before or after this one.
  @discardableResult
  func acceptLibraryDrop(
    _ item: SidebarTransfer, into spaceID: UUID, marked: Set<UUID> = [], before: Bool = true
  ) -> Bool {
    guard librarySpaceCard(spaceID, takes: item) else { return false }
    if case .tab(let session, _, let tab) = item, session == dragSessionID, marked.contains(tab) {
      return moveTabs(marked, to: spaceID)
    }
    return acceptSidebarDrop(
      item, into: spaceID, beforeSpace: before ? spaceID : space(after: spaceID))
  }

  func beginSpaceDrag(_ id: UUID) -> SidebarTransfer {
    beginSidebarDrag(.space(sessionID: dragSessionID, spaceID: id))
  }

  private func space(after id: UUID) -> UUID? {
    session.spaces.drop { $0.id != id }.dropFirst().first?.id
  }

  func canShiftSpace(_ id: UUID, by offset: Int) -> Bool {
    guard let index = session.spaces.firstIndex(where: { $0.id == id }) else { return false }
    return session.spaces.indices.contains(index + offset)
  }

  func shiftSpace(_ id: UUID, by offset: Int) {
    guard canShiftSpace(id, by: offset),
      let index = session.spaces.firstIndex(where: { $0.id == id })
    else { return }
    moveSpace(id, before: session.spaces.insertionAnchor(movingIndex: index, by: offset))
  }

  /// Moves tabs of one or more Spaces to another Space in the order they stand in, all or none.
  /// A split whose tabs all move stays a split.
  @discardableResult
  func moveTabs(_ ids: Set<UUID>, to destinationID: UUID) -> Bool {
    guard sheet == nil, !commandIsOpen,
      let destination = session.spaces.first(where: { $0.id == destinationID })
    else { return false }
    let origins = session.spaces.filter { space in
      space.id != destinationID && space.tabs.contains { ids.contains($0.id) }
    }
    guard !origins.isEmpty else { return false }
    guard origins.allSatisfy({ $0.profileID == destination.profileID }) else {
      setSidebarNotice(ShellL10n.string("Tabs can move only between spaces sharing a profile."))
      return false
    }
    var draft = session
    for origin in origins {
      guard draft.moveTabs(ids, from: origin, to: destinationID) else { return false }
    }
    let icons = ids.map { ($0, favicon(forPage: $0)) }
    session = draft
    setSidebarNotice(nil)
    save()
    for (id, icon) in icons { carryFavicon(icon, toTab: id) }
    return true
  }
}

extension BrowserSession {
  fileprivate mutating func moveTabs(
    _ ids: Set<UUID>, from origin: BrowserSpace, to destination: UUID
  ) -> Bool {
    let splits = origin.splits.filter { ids.isSuperset(of: $0.tabIDs) }
    let splitTabs = Set(splits.flatMap(\.tabIDs))
    for tab in origin.tabs where ids.contains(tab.id) {
      if let split = splits.first(where: { $0.tabIDs.first == tab.id }) {
        guard moveSplit(split.id, from: origin.id, to: destination) else { return false }
      } else if !splitTabs.contains(tab.id) {
        guard moveTab(tab.id, from: origin.id, to: destination) else { return false }
      }
    }
    return true
  }
}

/// The tabs marked in the overview with Command-click or Shift-click, to move them together.
@MainActor @Observable
final class LibraryTabSelection {
  private(set) var tabIDs: Set<UUID> = []
  @ObservationIgnored private var anchor: UUID?

  func toggle(_ id: UUID) {
    if tabIDs.remove(id) == nil { tabIDs.insert(id) }
    anchor = id
  }

  /// Marks everything from the tab marked last to this one, within the tabs of one card.
  func extend(to id: UUID, in cardTabs: [UUID]) {
    guard let end = cardTabs.firstIndex(of: id) else { return }
    let start = anchor.flatMap { cardTabs.firstIndex(of: $0) } ?? end
    tabIDs.formUnion(cardTabs[min(start, end)...max(start, end)])
    anchor = id
  }

  /// What a move that starts at this tab takes along.
  func moving(_ id: UUID) -> Set<UUID> {
    tabIDs.contains(id) ? tabIDs : [id]
  }

  func clear() {
    tabIDs = []
    anchor = nil
  }
}

/// Makes the card of a Space a destination. The state of the pointer stays in here, so a drag
/// over many cards never builds the cards again.
struct LibrarySpaceDropTarget: ViewModifier {
  let store: BrowserStore
  let spaceID: UUID
  let selection: LibraryTabSelection
  let edgeScroll: LibraryEdgeScroll
  let reduceMotion: Bool
  @Environment(\.layoutDirection) private var layoutDirection
  @State private var isTargeted = false
  @State private var insertsBefore = true

  private var showsTarget: Bool {
    isTargeted && store.sidebarDrag.map { store.librarySpaceCard(spaceID, takes: $0) } != false
  }

  private var movesSpace: Bool {
    if case .space? = store.sidebarDrag { return true }
    return false
  }

  private func isBefore(_ point: CGPoint) -> Bool {
    SpaceIndicatorLayout.insertsBeforeTarget(
      at: point.x, width: LibrarySpacesOverview.cardWidth,
      isRightToLeft: layoutDirection == .rightToLeft)
  }

  func body(content: Content) -> some View {
    content
      .dropDestination(for: SidebarTransfer.self) { items, point in
        guard items.count == 1, let item = items.first else { return false }
        let moved = withAnimation(SidebarDropHint.targetAnimation(reduceMotion: reduceMotion)) {
          store.acceptLibraryDrop(
            item, into: spaceID, marked: selection.tabIDs, before: isBefore(point))
        }
        if moved { selection.clear() }
        return moved
      } isTargeted: {
        isTargeted = $0
      }
      .onDropSessionUpdated { drop in
        edgeScroll.follow(drop.phase, over: spaceID)
        let before = isBefore(drop.location)
        if insertsBefore != before { insertsBefore = before }
      }
      .overlay {
        RoundedRectangle(cornerRadius: 14)
          .strokeBorder(showsTarget && !movesSpace ? Color.accentColor : .clear, lineWidth: 2)
          .allowsHitTesting(false)
      }
      .overlay(alignment: insertsBefore ? .leading : .trailing) {
        if showsTarget && movesSpace {
          Capsule().fill(Color.accentColor).frame(width: 3).padding(.vertical, 14)
            .allowsHitTesting(false)
        }
      }
  }
}

/// The way to another Space without dragging, for the keyboard and VoiceOver.
struct LibraryMoveToSpaceMenu: View {
  let store: BrowserStore
  let space: BrowserSpace
  let onMove: (UUID) -> Void

  private var destinations: [BrowserSpace] {
    store.session.spaces.filter { $0.id != space.id && $0.profileID == space.profileID }
  }

  var body: some View {
    Menu(ShellL10n.string("Move to Space"), icon: .moveToSpace) {
      if destinations.isEmpty { ShellL10n.text("No other spaces share this profile") }
      ForEach(destinations) { target in
        Button {
          onMove(target.id)
        } label: {
          Label {
            Text(target.name)
          } icon: {
            SymbolImage.forMenu(target.symbol)
          }
        }
      }
    }
  }
}

struct LibraryTabMenu: View {
  let store: BrowserStore
  let space: BrowserSpace
  let tabID: UUID
  let selection: LibraryTabSelection

  var body: some View {
    let moving = selection.moving(tabID)
    let isSelected = selection.tabIDs.contains(tabID)
    Button(
      ShellL10n.string(isSelected ? "Deselect Tab" : "Select Tab"),
      icon: isSelected ? .deselect : .select
    ) { selection.toggle(tabID) }
    if moving.count > 1 { Text(ShellL10n.plural("%d tabs", count: moving.count)) }
    LibraryMoveToSpaceMenu(store: store, space: space) { target in
      if store.moveTabs(moving, to: target) { selection.clear() }
    }
  }
}
