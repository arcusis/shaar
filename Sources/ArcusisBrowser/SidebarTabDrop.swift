// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// Where a drag stands over the tab list. Only the parts of a row that show it look at it.
@MainActor @Observable
final class SidebarDropTargets {
  var tab: UUID?
  var tabIntent: SidebarTabDropIntent?
  var section: String?
  var folder: UUID?
  /// The tab a dragged tab was held over for long enough to make a folder of both.
  private(set) var folderReady: UUID?
  @ObservationIgnored private let hoverDelay = SidebarFolderHoverDelay()
  @ObservationIgnored private var hoverTab: UUID?
  @ObservationIgnored private var hoverSession: DropSession.ID?
  @ObservationIgnored private var hoverDeadline: ContinuousClock.Instant?

  func hover(over tab: UUID, session: DropSession.ID) {
    guard hoverSession != session || hoverTab != tab else { return }
    cancelHover()
    hoverSession = session
    hoverTab = tab
  }

  func endHover(over tab: UUID, session: DropSession.ID) {
    if hoverSession == session, hoverTab == tab { cancelHover() }
  }

  func scheduleFolder(over tab: UUID) {
    guard !hoverDelay.isScheduled, folderReady == nil else { return }
    // Measure the hold from the native event, even if other main-actor work delays the task.
    let deadline = ContinuousClock.now + .milliseconds(650)
    hoverDeadline = deadline
    hoverDelay.schedule(until: deadline) { [weak self] in
      self?.hoverTab == tab && self?.tabIntent?.combinesTabs != false
    } activate: { [weak self] in
      self?.folderReady = tab
    }
  }

  /// The button went up. The drop itself arrives after the end of its session, so what the hold
  /// has reached by now is kept for it.
  func release(over tab: UUID, session: DropSession.ID) {
    guard hoverSession == session, hoverTab == tab else { return }
    let isReady = makesFolder(over: tab)
    cancelHover()
    if isReady { folderReady = tab }
  }

  /// A drop can reach the main actor before the hover task resumes after its deadline.
  func makesFolder(over tab: UUID) -> Bool {
    folderReady == tab
      || (hoverTab == tab && hoverDeadline.map { ContinuousClock.now >= $0 } == true)
  }

  func cancelHover() {
    hoverDelay.cancel()
    if folderReady != nil { folderReady = nil }
    hoverTab = nil
    hoverSession = nil
    hoverDeadline = nil
  }
}

/// Lets a tab row take tabs, splits, Favorites and links.
struct SidebarTabDrop: ViewModifier {
  let store: BrowserStore
  let tab: BrowserTab
  let spaceID: UUID
  let targets: SidebarDropTargets
  let drafts: SidebarNameDrafts

  func body(content: Content) -> some View {
    content
      .modifier(SidebarRowMakesRoom(tabID: tab.id, targets: targets))
      .dropDestination(for: SidebarTransfer.self) { items, point in
        accept(items, at: point)
      } isTargeted: { targeted in
        // A tab that is let go over itself stays where it is, so its row offers nothing.
        let isItself = store.tabDrag?.tabID == tab.id
        targets.tab = targets.tab.updatingTarget(tab.id, isActive: targeted && !isItself)
        if !targeted { targets.tabIntent = nil }
      }
      .onDropSessionUpdated(update)
      .overlay(alignment: .top) { SidebarTabDropOffer(tabID: tab.id, targets: targets) }
  }

  private var space: BrowserSpace? { store.session.spaces.first { $0.id == spaceID } }

  private func joinsSplit(in space: BrowserSpace?) -> Bool {
    space?.splits.contains { $0.tabIDs.contains(tab.id) } == true
  }

  private func accept(_ items: [SidebarTransfer], at point: CGPoint) -> Bool {
    guard items.count == 1, let item = items.first, let space else { return false }
    let sourceID: UUID
    switch item {
    case .tab(_, _, let id): sourceID = id
    case .split(_, let source, let id):
      guard
        let leader = store.session.spaces.first(where: { $0.id == source })?
          .splits.first(where: { $0.id == id })?.tabIDs.first
      else {
        return false
      }
      sourceID = leader
    case .favorite, .url:
      return store.acceptSidebarDrop(
        item, into: space.id, before: tab.id, pinned: tab.isPinned, folderID: tab.folderID)
    default: return false
    }
    if targets.makesFolder(over: tab.id) {
      defer { targets.cancelHover() }
      guard
        let folder = store.createFolderFromDrop(
          item, onto: tab.id, name: ShellL10n.string("Untitled"))
      else { return false }
      drafts.begin(
        SidebarNameDraft(
          folder: .edit(spaceID: space.id, folderID: folder), section: store.newFolderSection))
      return true
    }
    if let split = space.splits.first(where: { $0.tabIDs.contains(tab.id) }),
      split.tabIDs.contains(sourceID), sourceID != tab.id
    {
      return false
    }
    let intent = SidebarTabDropIntent.at(point.y, joinsSplit: joinsSplit(in: space))
    if case .tab = item, sourceID != tab.id, intent.combinesTabs,
      space.tabs.contains(where: { $0.id == sourceID })
    {
      return store.dropTabIntoSidebarSplit(item, target: tab.id)
    }
    let index = SidebarTabIndex(tabs: space.tabs, splits: space.splits)
    guard let slot = index.dropSlot(targetID: tab.id, sourceID: sourceID, after: point.y >= 17)
    else { return false }
    let before: UUID?
    switch slot {
    case .before(let id): before = id
    case .end: before = nil
    }
    return store.acceptSidebarDrop(
      item, into: space.id, before: before, pinned: tab.isPinned, folderID: tab.folderID)
  }

  private func update(_ drop: DropSession) {
    switch drop.phase {
    case .entering, .active:
      targets.hover(over: tab.id, session: drop.id)
      let joinsSplit = joinsSplit(in: space)
      let intent = SidebarTabDropIntent.at(drop.location.y, joinsSplit: joinsSplit)
      if targets.tabIntent != intent { targets.tabIntent = intent }
      if !intent.combinesTabs {
        targets.cancelHover()
      } else if store.makesFolder(from: tab), !joinsSplit, let drag = store.tabDrag,
        drag.tabID != tab.id
      {
        targets.scheduleFolder(over: tab.id)
      }
    case .exiting, .ended(.cancel), .ended(.forbidden):
      targets.endHover(over: tab.id, session: drop.id)
    case .dataTransferCompleted, .ended:
      targets.release(over: tab.id, session: drop.id)
    @unknown default:
      targets.cancelHover()
    }
  }
}

/// Makes room for the offer of a drop: the row moves aside for a line, and fades behind words.
/// Only its picture moves. The place that takes the drop stays, or a pointer at its edge would go in
/// and out.
struct SidebarRowMakesRoom: ViewModifier {
  /// So little that the upper edge of a row which has moved still lies in the place that puts a tab
  /// above it. A program that follows the row on the screen relies on that.
  private static let room: CGFloat = 3

  let tabID: UUID
  let targets: SidebarDropTargets
  @Environment(\.sidebarReduceMotion) private var reduceMotion

  func body(content: Content) -> some View {
    let intent = targets.tab == tabID ? targets.tabIntent : nil
    let shift = reduceMotion ? 0 : Self.shift(for: intent)
    content
      .offset(y: shift)
      .opacity(intent?.combinesTabs == true ? 0.3 : 1)
      .animation(SidebarMotion.rows(reduceMotion: reduceMotion), value: intent)
  }

  static func shift(for intent: SidebarTabDropIntent?) -> CGFloat {
    switch intent {
    case .reorderBefore: room
    case .reorderAfter: -room
    case .split, .addToSplit, nil: 0
    }
  }
}

/// What a drop on the row would do. A view of its own, so that a drag over the list draws the
/// offers and not the rows.
private struct SidebarTabDropOffer: View {
  let tabID: UUID
  let targets: SidebarDropTargets
  @Environment(\.sidebarReduceMotion) private var reduceMotion

  private var motion: Animation? {
    SidebarMotion.rows(reduceMotion: reduceMotion)
  }

  var body: some View {
    ZStack(alignment: .top) {
      if targets.folderReady == tabID, targets.tab == tabID {
        SidebarDropHint(
          title: ShellL10n.string("Create folder"), symbol: "folder.badge.plus", isTargeted: true)
      } else if targets.tab == tabID {
        indicator(targets.tabIntent ?? .reorderBefore)
      }
    }
    .animation(motion, value: targets.tab == tabID)
    .animation(motion, value: targets.folderReady == tabID)
  }

  @ViewBuilder
  private func indicator(_ intent: SidebarTabDropIntent) -> some View {
    switch intent {
    case .reorderBefore:
      SidebarInsertionLine().offset(y: -2)
    case .reorderAfter:
      SidebarInsertionLine().offset(y: 2).frame(maxHeight: .infinity, alignment: .bottom)
    case .split, .addToSplit:
      Text(ShellL10n.string(intent == .addToSplit ? "Add to Split" : "Split with"))
        .font(.system(size: 10, weight: .medium))
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Color.accentColor.opacity(0.18), in: Capsule())
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}
