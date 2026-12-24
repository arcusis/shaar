// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Foundation
import SwiftUI

extension BrowserStore {
  var selectedSplit: BrowserSplit? {
    guard session.selectedSpace.selectedFavoriteID == nil,
      let id = session.selectedSpace.selectedTabID
    else { return nil }
    return session.selectedSpace.splits.first { $0.tabIDs.contains(id) }
  }

  func splitTabs(_ first: UUID, _ second: UUID) {
    guard session.splitTabs(first, second, in: session.selectedSpaceID) else { return }
    save()
  }

  func recordSplitTabSelection() {
    guard session.selectedSpace.selectedFavoriteID == nil,
      let id = session.selectedSpace.selectedTabID
    else { return }
    splitTabRecency.removeAll { $0 == id }
    splitTabRecency.append(id)
    let existing = Set(session.spaces.flatMap { $0.tabs.map(\.id) })
    splitTabRecency.removeAll { !existing.contains($0) }
  }

  var canSplitSelectedTab: Bool {
    guard session.selectedSpace.selectedFavoriteID == nil,
      let selected = session.selectedSpace.selectedTabID, !selectedSplitIsFull
    else { return false }
    let inSplit = Set(selectedSplit?.tabIDs ?? [selected])
    return session.selectedSpace.tabs.contains { !inSplit.contains($0.id) }
  }

  /// Adds the most recently used other tab beside the selected one.
  func splitSelectedTab() {
    guard canSplitSelectedTab, let selected = session.selectedSpace.selectedTabID
    else { return }
    let inSplit = Set(selectedSplit?.tabIDs ?? [selected])
    let ids = Set(session.selectedSpace.tabs.map(\.id)).subtracting(inSplit)
    let recent = splitTabRecency.reversed().first { ids.contains($0) }
    guard let other = recent ?? session.selectedSpace.tabs.last(where: { ids.contains($0.id) })?.id
    else { return }
    if inSplit.count > 1 {
      addToSplit(other, beside: selected, edge: .right)
    } else {
      splitTabs(selected, other)
    }
  }

  var selectedSplitIsFull: Bool {
    (selectedSplit?.tabIDs.count ?? 1) >= BrowserSplit.maxPanes
  }

  func addToSplit(_ tabID: UUID, beside target: UUID, edge: SplitEdge) {
    guard session.addToSplit(tabID, beside: target, edge: edge, in: session.selectedSpaceID)
    else { return }
    save()
  }

  /// Opens the command bar; the page it opens joins the split beside `target`.
  func openSplitPane(beside target: UUID, edge: SplitEdge) {
    guard !selectedSplitIsFull else { return }
    showCommand()
    pendingSplitPlacement = SplitPlacement(target: target, edge: edge)
  }

  func placePendingSplitPane(_ id: UUID) {
    guard let placement = pendingSplitPlacement else { return }
    pendingSplitPlacement = nil
    session.addToSplit(
      id, beside: placement.target, edge: placement.edge, in: session.selectedSpaceID)
  }

  func applySplitLayout(_ preset: SplitLayoutPreset) {
    guard let split = selectedSplit,
      session.applySplitLayout(preset, splitID: split.id, in: session.selectedSpaceID)
    else { return }
    save()
  }

  func setSplitWeights(_ weights: [Double], at path: [Int], splitID: UUID) {
    session.setSplitWeights(weights, at: path, splitID: splitID, in: session.selectedSpaceID)
    save(deferred: true)
  }

  func focusSplitTab(_ id: UUID) {
    session.selectTab(id, in: session.selectedSpaceID)
    save(deferred: true)
  }

  func unsplitTab(_ id: UUID) {
    session.unsplitTab(id, in: session.selectedSpaceID)
    save()
  }

  @discardableResult
  func dropTabIntoSidebarSplit(_ item: SidebarTransfer, target: UUID) -> Bool {
    guard sheet == nil, !commandIsOpen,
      case .tab(let sessionID, let source, let tabID) = item,
      sessionID == dragSessionID, source == session.selectedSpaceID,
      session.selectedSpace.tabs.contains(where: { $0.id == target }),
      session.addToSplit(tabID, beside: target, edge: .right, in: session.selectedSpaceID)
    else { return false }
    tabDrag = nil
    save()
    return true
  }

  var favoritesDropIsRefused: Bool {
    favoritesDropRefusal(for: sidebarDrag) != nil
  }

  func favoritesDropRefusal(for item: SidebarTransfer?) -> String? {
    switch item {
    case .folder?, .split?, .space?:
      return ShellL10n.string("Single tabs only")
    case .favorite(let payload)?:
      return acceptsFavoriteDrag(payload, in: session.selectedSpaceID)
        ? nil : ShellL10n.string("Single tabs only")
    default:
      return profileFavorites.count >= BrowserSession.maximumFavoritesPerProfile
        ? ShellL10n.string("Favorites are full (12). Remove one to add another.") : nil
    }
  }

  func beginSidebarDrag(_ item: SidebarTransfer) -> SidebarTransfer {
    sidebarDrag = item
    sidebarDragCleanupTask?.cancel()
    let cleanupDelay = dragCleanupDelay
    sidebarDragCleanupTask = Task { @MainActor [weak self] in
      while NSEvent.pressedMouseButtons & 1 != 0 {
        do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
      }
      do { try await Task.sleep(for: cleanupDelay) } catch { return }
      guard !Task.isCancelled, let self, self.sidebarDrag == item else { return }
      self.sidebarDragCleanupTask = nil
      self.sidebarDrag = nil
    }
    return item
  }

  /// Records the drag so page drop zones can appear; cleared once the mouse button is up.
  func beginTabDrag(_ tabID: UUID, spaceID: UUID, fromSplitPane: Bool) -> SidebarTransfer {
    let drag = TabDrag(tabID: tabID, fromSplitPane: fromSplitPane)
    tabDrag = drag
    tabDragCleanupTask?.cancel()
    let cleanupDelay = dragCleanupDelay
    tabDragCleanupTask = Task { @MainActor [weak self] in
      while NSEvent.pressedMouseButtons & 1 != 0 {
        do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
      }
      // AppKit delivers the drop just after the button comes up; let it land first.
      do { try await Task.sleep(for: cleanupDelay) } catch { return }
      guard !Task.isCancelled, let self, self.tabDrag == drag else { return }
      self.tabDragCleanupTask = nil
      self.tabDrag = nil
    }
    return beginSidebarDrag(.tab(sessionID: dragSessionID, sourceSpaceID: spaceID, tabID: tabID))
  }

  /// Escape can end a drag while the mouse button is still down, and no drop follows a drag that ends
  /// this way. After any other end a drop can still arrive, and the tasks above wait for it.
  func followDrag(_ phase: DragSession.Phase) {
    guard phase == .ended(.cancel) || phase == .ended(.forbidden) else { return }
    sidebarDragCleanupTask?.cancel()
    tabDragCleanupTask?.cancel()
    (sidebarDragCleanupTask, tabDragCleanupTask) = (nil, nil)
    (sidebarDrag, tabDrag) = (nil, nil)
  }

  /// Whether dropping the dragged tab beside `target` would change anything.
  func canDropTab(beside target: UUID) -> Bool {
    guard let drag = tabDrag, drag.tabID != target,
      session.selectedSpace.tabs.contains(where: { $0.id == drag.tabID }),
      session.selectedSpace.tabs.contains(where: { $0.id == target })
    else { return false }
    let split = session.selectedSpace.splits.first { $0.tabIDs.contains(target) }
    let joining = split?.tabIDs.contains(drag.tabID) != true
    return !joining || (split?.tabIDs.count ?? 1) < BrowserSplit.maxPanes
  }

  @discardableResult
  func dropTab(beside target: UUID, edge: SplitEdge) -> Bool {
    guard canDropTab(beside: target), let drag = tabDrag else { return false }
    tabDrag = nil
    guard session.addToSplit(drag.tabID, beside: target, edge: edge, in: session.selectedSpaceID)
    else { return false }
    save()
    return true
  }

}

/// A tab being dragged from the sidebar or from a split pane's toolbar.
struct TabDrag: Equatable {
  let tabID: UUID
  let fromSplitPane: Bool
}

struct SplitPlacement: Equatable {
  let target: UUID
  let edge: SplitEdge
}
