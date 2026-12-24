// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

/// One row of the tab list: a tab, or the split that the tab leads.
///
/// It only looks up what the store keeps beside the session. The row itself is built again when
/// something in it changed, not when another tab did.
struct SidebarTabItem: View {
  struct Model: Equatable {
    struct Split: Equatable {
      let id: UUID
      let tabs: [BrowserTab]
      /// The selected tab of the Space, when it is one of these.
      let focusedID: UUID?
    }

    let tab: BrowserTab
    let split: Split?
    /// The page on screen, when it stands in this row.
    let selectedID: UUID?
    let indentation: CGFloat
    let spaceID: UUID
    let profileID: UUID

    init(
      tab: BrowserTab, depth: Int, in space: BrowserSpace, index: SidebarTabIndex,
      selectedPageID: UUID?
    ) {
      self.tab = tab
      indentation = tab.isPinned ? SidebarRowGroup.indentation(depth) : 0
      spaceID = space.id
      profileID = space.profileID
      let members = index.split(ledBy: tab.id).map { ($0.id, $0.tabIDs.compactMap(index.tab)) }
      // Only what stands in this row: another selection must not build it again.
      func inRow(_ id: UUID?) -> UUID? {
        (members?.1 ?? [tab]).contains { $0.id == id } ? id : nil
      }
      split = members.map {
        Split(id: $0.0, tabs: $0.1, focusedID: inRow(space.selectedTabID))
      }
      selectedID = inRow(selectedPageID)
    }

    var tabs: [BrowserTab] { split?.tabs ?? [tab] }
  }

  let store: BrowserStore
  let model: Model
  let targets: SidebarDropTargets
  let drafts: SidebarNameDrafts

  var body: some View {
    SidebarTabItemContent(
      store: store, model: model,
      favicons: model.tabs.map { store.favicon(for: $0, profileID: model.profileID) },
      isSleeping: store.sleepingTabIDs.contains(model.tab.id),
      usesWebKit: store.engine?.webKitTabs.page(model.tab.id) != nil, targets: targets,
      drafts: drafts
    )
    .equatable()
  }
}

private struct SidebarTabItemContent: View, Equatable {
  let store: BrowserStore
  let model: SidebarTabItem.Model
  let favicons: [NSImage?]
  let isSleeping: Bool
  let usesWebKit: Bool
  let targets: SidebarDropTargets
  let drafts: SidebarNameDrafts
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.browserChromeAccessibilityOverrides) private var accessibilityOverrides
  @Environment(\.sidebarWork) private var work
  @Environment(\.sidebarPointer) private var pointer
  @State private var isHovered = false

  nonisolated static func == (old: Self, new: Self) -> Bool {
    old.store === new.store && old.model == new.model && old.favicons == new.favicons
      && old.isSleeping == new.isSleeping && old.usesWebKit == new.usesWebKit
      && old.targets === new.targets && old.drafts === new.drafts
  }

  private var sidebarReduceMotion: Bool {
    accessibilityOverrides.reduceMotionEnabled(systemSetting: reduceMotion)
  }

  var body: some View {
    let _ = work?.countRow()
    row
      .modifier(
        SidebarTabDrop(
          store: store, tab: model.tab, spaceID: model.spaceID, targets: targets, drafts: drafts)
      )
      .contextMenu {
        SidebarTabMenu(
          store: store, tabID: model.tab.id, spaceID: model.spaceID, drafts: drafts)
      }
      .padding(.leading, model.indentation)
      .background {
        if model.selectedID == model.tab.id {
          GeometryReader { geometry in
            Color.clear.preference(
              key: SidebarOrdinaryRevealFramesPreferenceKey.self,
              value: SidebarRevealFrames(
                selected: geometry.frame(in: .named(SidebarRowGroupPlace.contentSpace)),
                selectedID: model.tab.id))
          }
        }
      }
  }

  @ViewBuilder private var row: some View {
    if let split = model.split {
      splitRow(split)
    } else {
      tabRow(model.tab)
    }
  }

  private func splitRow(_ split: SidebarTabItem.Model.Split) -> some View {
    SidebarSplitRow(
      segments: zip(split.tabs, favicons).map {
        SidebarSplitRow.Segment(
          id: $0.id, title: $0.displayName, pageTitle: $0.titleBehindName, favicon: $1)
      },
      focusedID: split.focusedID,
      isSelected: model.selectedID != nil,
      onSelect: { store.perform(.tab(space: model.spaceID, tab: $0)) },
      onClose: { store.closeTab($0) },
      onDrag: { store.beginTabDrag($0, spaceID: model.spaceID, fromSplitPane: true) },
      memberMenu: {
        AnyView(
          SidebarSplitMemberMenu(
            store: store, tabID: $0, spaceID: model.spaceID, drafts: drafts))
      },
      onStackDrag: {
        store.beginSidebarDrag(
          .split(
            sessionID: store.dragSessionID, sourceSpaceID: model.spaceID, splitID: split.id))
      }
    )
  }

  private func pointerMoved(inside: Bool) {
    isHovered = inside
    if inside {
      pointer?.enter(model.tab.id) { [isHovered = $isHovered] in isHovered.wrappedValue = false }
    } else {
      pointer?.leave(model.tab.id)
    }
  }

  private func tabRow(_ tab: BrowserTab) -> some View {
    SidebarTabRow(
      tabID: tab.id,
      title: tab.displayName,
      pageTitle: tab.titleBehindName,
      address: tab.url.absoluteString,
      favicon: favicons.first ?? nil,
      isPinned: tab.isPinned,
      isSelected: model.selectedID == tab.id,
      closeIsVisible: isHovered,
      isSleeping: isSleeping,
      usesWebKit: usesWebKit,
      onSelect: { store.perform(.tab(space: model.spaceID, tab: tab.id)) },
      onClose: { store.closeTab(tab.id) },
      onHoverChanged: pointerMoved
    )
    .sidebarPageMotion(id: tab.id, reduceMotion: sidebarReduceMotion)
    .draggable(store.beginTabDrag(tab.id, spaceID: model.spaceID, fromSplitPane: false))
  }
}
