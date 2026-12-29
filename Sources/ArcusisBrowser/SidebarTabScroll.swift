// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// Where the tab list stands, and when it may move on its own.
/// Nothing here is observed: scrolling must not draw the sidebar again.
@MainActor
final class SidebarScrollTracker {
  /// How long the list stays where the person scrolled it.
  static let personHold: Duration = .milliseconds(600)
  /// A new row gets its place a few turns of the run loop after the selection changed.
  private static let layoutTime: Duration = .milliseconds(20)
  /// Room kept between a revealed row and the edge of the list, as high as the fade.
  static let edgeClearance: CGFloat = SidebarScrollFade.fadeHeight

  /// The name of the place where the field for a new folder stands. It is no group of the list.
  static let newFolderPlace = "new-folder"

  private enum Target {
    case tab(UUID)
    case newFolder
  }

  private struct Reveal {
    let target: Target
    let move: @MainActor (UnitPoint) -> Void
    var isDue = false
  }

  /// Where the list stands, or where the last reveal takes it.
  private(set) var offset: CGFloat = 0
  private var isOnItsWay = false
  private(set) var viewportHeight: CGFloat = 0
  private var groups: [SidebarRowGroup] = []
  private var groupTops: [String: CGFloat] = [:]
  private var personIsScrolling = false
  private var holdEnd: ContinuousClock.Instant?
  private var reveal: Reveal?
  private var revealTimer: Task<Void, Never>?
  private(set) var shownTabID: UUID?
  private(set) var shownArrival: BrowserStore.TabArrival?

  /// The list is built again when its Space comes near. It has the place where it was left then,
  /// and shows its selected tab only when that is news, or when the list went away before it could.
  func appeared(selecting tabID: UUID?, arrival: BrowserStore.TabArrival?) -> Bool {
    personIsScrolling = false
    isOnItsWay = false
    let waited = reveal != nil
    dropReveal()
    return waited || tabID != shownTabID || (arrival != nil && arrival != shownArrival)
  }

  func noteShown(_ tabID: UUID?, arrival: BrowserStore.TabArrival?) {
    shownTabID = tabID
    if arrival != nil { shownArrival = arrival }
  }

  func scrollPhaseChanged(to phase: ScrollPhase) {
    switch phase {
    case .tracking, .interacting, .decelerating:
      if !personIsScrolling { dropReveal() }
      personIsScrolling = true
      isOnItsWay = false
      holdPosition()
    case .idle:
      if personIsScrolling { holdPosition() }
      personIsScrolling = false
      isOnItsWay = false
    case .animating:
      break
    @unknown default:
      break
    }
  }

  /// A sideways swipe over the list can keep the end of the gesture from the list, so the hold
  /// counts from the last movement and not from the end of the gesture.
  func visibleAreaChanged(to visible: CGRect) {
    if personIsScrolling, visible.minY != offset { holdPosition() }
    // The reports lag behind a reveal, and an animated one passes other places first.
    if visible.height != viewportHeight || abs(visible.minY - offset) < 1 { isOnItsWay = false }
    if !isOnItsWay { offset = visible.minY }
    viewportHeight = visible.height
    revealIfPossible()
  }

  func groupsChanged(to groups: [SidebarRowGroup]) {
    self.groups = groups
    isOnItsWay = false
  }

  /// What still waits must not run on the list that is built later: it moves the one that is gone.
  func disappeared() {
    revealTimer?.cancel()
    reveal?.isDue = false
  }

  func groupMoved(_ id: String, to top: CGFloat?) {
    groupTops[id] = top
    revealIfPossible()
  }

  private func holdPosition() {
    holdEnd = .now + Self.personHold
  }

  /// Calls `move` with the anchor that shows the tab, once its row has a place and the person has
  /// not scrolled for a moment. A newer selection, or scrolling that starts in the meantime, drops
  /// the call.
  func scheduleReveal(of tabID: UUID, move: @escaping @MainActor (UnitPoint) -> Void) {
    dropReveal()
    reveal = Reveal(target: .tab(tabID), move: move)
    revealTimer = Task { @MainActor [weak self] in
      try? await Task.sleep(for: Self.layoutTime)
      while let wait = self?.remainingHold, !Task.isCancelled {
        try? await Task.sleep(for: wait)
      }
      guard !Task.isCancelled else { return }
      self?.reveal?.isDue = true
      self?.revealIfPossible()
    }
  }

  /// The field for a new folder has the keyboard, so the list shows it as soon as it has a place.
  func revealNewFolder(move: @escaping @MainActor (UnitPoint) -> Void) {
    dropReveal()
    reveal = Reveal(target: .newFolder, move: move, isDue: true)
    revealIfPossible()
  }

  func dropReveal() {
    revealTimer?.cancel()
    reveal = nil
  }

  private var remainingHold: Duration? {
    guard let holdEnd, holdEnd > .now else { return nil }
    return holdEnd - .now
  }

  private func revealIfPossible() {
    guard let reveal, reveal.isDue else { return }
    guard let place = place(of: reveal.target) else {
      // The tab has no row, for example in a closed folder.
      self.reveal = nil
      return
    }
    guard viewportHeight > 0, let top = groupTops[place.id] else { return }
    self.reveal = nil
    let rowTop = top + place.rowOffset
    if let target = offsetRevealing(rowTop: rowTop) {
      offset = target
      isOnItsWay = true
      reveal.move(anchor(rowTop: rowTop, height: place.height, offset: target))
    }
  }

  private func place(of target: Target) -> (id: String, rowOffset: CGFloat, height: CGFloat)? {
    switch target {
    case .newFolder:
      return (Self.newFolderPlace, 0, SidebarRowGroup.folderHeight)
    case .tab(let id):
      return groups.lazy.compactMap { group in
        group.rowOffset(of: id).map { (group.id, $0, group.itemHeight) }
      }.first
    }
  }

  /// The anchor that `ScrollViewProxy.scrollTo` needs to bring the list to the offset.
  private func anchor(rowTop: CGFloat, height: CGFloat, offset: CGFloat) -> UnitPoint {
    let room = max(1, viewportHeight - height)
    return UnitPoint(x: 0, y: (rowTop - offset) / room)
  }

  /// The offset that shows the row in full, clear of the fades, with the smallest movement.
  /// Nil when the row already is.
  func offsetRevealing(rowTop: CGFloat) -> CGFloat? {
    let highest = rowTop - Self.edgeClearance
    let lowest = rowTop + SidebarRowGroup.rowHeight + Self.edgeClearance - viewportHeight
    if offset > highest { return offset > 0 ? max(0, highest) : nil }
    return offset < lowest ? min(lowest, highest) : nil
  }
}

/// Where the list of each Space stands, also while that list is not built.
@MainActor
final class SidebarScrollPlaces {
  private var trackers: [UUID: SidebarScrollTracker] = [:]

  func keepSpaces(_ ids: Set<UUID>) {
    trackers = trackers.filter { ids.contains($0.key) }
  }

  func tracker(for spaceID: UUID) -> SidebarScrollTracker {
    if let tracker = trackers[spaceID] { return tracker }
    let tracker = SidebarScrollTracker()
    trackers[spaceID] = tracker
    return tracker
  }
}

/// The scrolling part of the tab list. It shows the selected tab when the selection changes, and when
/// the person comes from another Space for a tab. A change of the Space alone leaves the list alone.
struct SidebarTabScroll<Content: View>: View {
  let selectedTabID: UUID?
  let arrival: BrowserStore.TabArrival?
  /// A new folder that gets its name now.
  let newFolder: SidebarNameDraft.Route?
  let groups: [SidebarRowGroup]
  let reduceMotion: Bool
  let tracker: SidebarScrollTracker
  let content: Content
  @State private var position: ScrollPosition

  init(
    selectedTabID: UUID?, arrival: BrowserStore.TabArrival?, newFolder: SidebarNameDraft.Route?,
    groups: [SidebarRowGroup], reduceMotion: Bool, tracker: SidebarScrollTracker,
    @ViewBuilder content: () -> Content
  ) {
    self.selectedTabID = selectedTabID
    self.arrival = arrival
    self.newFolder = newFolder
    self.groups = groups
    self.reduceMotion = reduceMotion
    self.tracker = tracker
    self.content = content()
    _position = State(initialValue: ScrollPosition(y: tracker.offset))
  }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        content
          .coordinateSpace(name: SidebarRowGroupPlace.contentSpace)
          .environment(\.sidebarScrollTracker, tracker)
      }
      .onScrollPhaseChange { _, phase in tracker.scrollPhaseChanged(to: phase) }
      .onScrollGeometryChange(for: CGRect.self) {
        CGRect(origin: $0.contentOffset, size: $0.containerSize)
      } action: { _, visible in
        tracker.visibleAreaChanged(to: visible)
      }
      .onChange(of: groups, initial: true) { _, groups in tracker.groupsChanged(to: groups) }
      .scrollPosition($position)
      .onAppear {
        if tracker.appeared(selecting: selectedTabID, arrival: arrival) { scheduleReveal(proxy) }
      }
      .onDisappear { tracker.disappeared() }
      .onChange(of: selectedTabID) { _, _ in scheduleReveal(proxy) }
      .onChange(of: arrival) { _, arrival in
        if arrival != nil { scheduleReveal(proxy) }
      }
      .onChange(of: newFolder) { _, newFolder in
        guard let newFolder else { return }
        tracker.revealNewFolder { [reduceMotion] anchor in
          withAnimation(SidebarMotion.rows(reduceMotion: reduceMotion)) {
            proxy.scrollTo(newFolder, anchor: anchor)
          }
        }
      }
    }
  }

  private func scheduleReveal(_ proxy: ScrollViewProxy) {
    tracker.noteShown(selectedTabID, arrival: arrival)
    guard let selectedTabID else { return tracker.dropReveal() }
    // Without self: the tracker keeps this until the row has a place, and self keeps the tracker.
    // Scroll without animation so LazyVStack rows on macOS 27 materialize with synced hit-testing.
    tracker.scheduleReveal(of: selectedTabID) { anchor in
      proxy.scrollTo(PinnedSidebarItem.id(ofTab: selectedTabID), anchor: anchor)
    }
  }
}

extension EnvironmentValues {
  @Entry var sidebarScrollTracker: SidebarScrollTracker?
}

/// Tells the tracker where a group starts in the list.
struct SidebarRowGroupPlace: ViewModifier {
  nonisolated static let contentSpace = "sidebarTabListContent"

  let id: String
  @Environment(\.sidebarScrollTracker) private var tracker

  func body(content: Content) -> some View {
    content
      .onGeometryChange(for: CGFloat.self) {
        $0.frame(in: .named(Self.contentSpace)).minY
      } action: { top in
        tracker?.groupMoved(id, to: top)
      }
      .onDisappear { tracker?.groupMoved(id, to: nil) }
  }
}

extension View {
  func sidebarRowGroupPlace(_ id: String) -> some View {
    modifier(SidebarRowGroupPlace(id: id))
  }
}
