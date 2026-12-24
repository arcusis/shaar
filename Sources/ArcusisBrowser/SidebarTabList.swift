// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// The tab list of one Space.
///
/// It gets all it shows as values and never reads the session while it draws. A change in one Space
/// builds the list of that Space and leaves the lists of the other Spaces alone.
struct SidebarTabList: View, Equatable {
  let store: BrowserStore
  let space: BrowserSpace
  let isFront: Bool
  /// The page on screen, when this Space is in front.
  let selectedPageID: UUID?
  let arrival: BrowserStore.TabArrival?
  /// The folder being named in this Space.
  let draft: SidebarFolderDraft?
  let drafts: SidebarFolderDrafts
  let tracker: SidebarScrollTracker
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.browserChromeAccessibilityOverrides) private var accessibilityOverrides
  @Environment(\.sidebarWork) private var work
  @State private var targets = SidebarDropTargets()
  @State private var confirmsClearing = false
  @State private var tidyInProgress = false
  @FocusState private var focusedDraft: SidebarFolderDraft.Place?

  nonisolated static func == (old: Self, new: Self) -> Bool {
    old.store === new.store && old.space == new.space && old.isFront == new.isFront
      && old.selectedPageID == new.selectedPageID && old.arrival == new.arrival
      && old.draft == new.draft && old.drafts === new.drafts && old.tracker === new.tracker
  }

  private var sidebarReduceMotion: Bool {
    accessibilityOverrides.reduceMotionEnabled(systemSetting: reduceMotion)
  }

  private var sidebarReduceTransparency: Bool {
    reduceTransparency || accessibilityOverrides.reduceTransparency == true
  }

  var body: some View {
    let _ = work?.countList()
    let tabIndex = SidebarTabIndex(tabs: space.tabs, splits: space.splits)
    let folderRowIndex = SidebarFolderRowIndex(
      space: space,
      activeFolderID: selectedPageID.flatMap { id in space.tabs.first { $0.id == id }?.folderID })
    let itemSections = space.sidebarItemSections()
    let pinnedItems = SidebarPinnedItems { itemSections.pinned }
    let pinnedGroups = SidebarRowGroup.groups(pinnedItems.items, in: .pinned, tabIndex: tabIndex)
    let unpinnedGroups = SidebarRowGroup.groups(
      itemSections.unpinned, in: .today, tabIndex: tabIndex)
    SidebarTabScroll(
      selectedTabID: revealedTabID,
      arrival: arrival,
      groups: pinnedGroups + unpinnedGroups, reduceMotion: sidebarReduceMotion, tracker: tracker
    ) {
      VStack(alignment: .leading, spacing: 4) {
        if store.keepsPages {
          pinnedSection(pinnedGroups, tabIndex: tabIndex, folderRowIndex: folderRowIndex)
        }
        VStack(alignment: .leading, spacing: 4) {
          if !space.tabs.isEmpty || !space.folders.isEmpty {
            HStack(spacing: 8) {
              Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1)
              Button(ShellL10n.string("Tidy")) { tidyTabs() }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .disabled(tidyInProgress || !space.tabs.contains { !$0.isPinned })
                .help(ShellL10n.string("Group today's tabs by topic"))
              Button(ShellL10n.string("Clear")) {
                confirmsClearing = true
              }
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(.secondary)
              .disabled(!space.tabs.contains { !$0.isPinned })
              .help(ShellL10n.string("Close today's tabs"))
            }
            .padding(.vertical, 6)
          }
          SidebarNewTabButton(store: store, drafts: drafts)
          if store.historyPage != nil, store.session.selectedSpaceID == space.id {
            SidebarHistoryRow(store: store)
          }
          SidebarSectionDropTarget(
            store: store, pinned: false, targets: targets)
          if let draft, draft.section == .today, draft.parentID == nil,
            draft.editingFolderID == nil
          {
            folderDraftRow(depth: 0)
          }
          rowGroups(unpinnedGroups) { item in
            sidebarItemRow(
              item, tabIndex: tabIndex, folderRowIndex: folderRowIndex)
          }
          SidebarSectionDropTarget(
            store: store, pinned: false, isFooter: true, targets: targets)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(BrowserSidebar.currentTabsSectionLabel())
        .accessibilityAddTraits(BrowserSidebar.currentTabsSectionHeadingTraits)
      }
    }
    .contextMenu {
      Button(ShellL10n.string("New Folder")) {
        drafts.begin(parentID: nil, section: .today, in: store.session)
      }
    }
    .confirmationDialog(
      ShellL10n.string("Close today's tabs?"),
      isPresented: $confirmsClearing, titleVisibility: .visible
    ) {
      Button(ShellL10n.string("Close Tabs"), role: .destructive) {
        guard store.session.selectedSpaceID == space.id else { return }
        store.clearTodayTabs(in: space.id)
      }
    } message: {
      ShellL10n.text(
        store.keepsPages
          ? "Pinned tabs and favorites will be kept." : "This closes all tabs in this Space.")
    }
    .sidebarScrollFade(
      showsFade: !sidebarReduceTransparency, reduceMotion: sidebarReduceMotion
    )
    .background {
      GeometryReader { geometry in
        Color.clear.preference(
          key: SidebarOrdinaryRevealFramesPreferenceKey.self,
          value: SidebarRevealFrames(
            viewport: CGRect(origin: .zero, size: geometry.size)))
      }
    }
    .onChange(of: isFront, initial: true) { _, isFront in
      targets.cancelHover()
      if isFront { drafts.focus = $focusedDraft }
    }
    .onAppear {
      if let draft { focusedDraft = draft.place }
    }
    .onDisappear { targets.cancelHover() }
  }

  @ViewBuilder
  private func pinnedSection(
    _ groups: [SidebarRowGroup], tabIndex: SidebarTabIndex, folderRowIndex: SidebarFolderRowIndex
  ) -> some View {
    HStack {
      ShellL10n.text("Pinned").font(.system(size: 11, weight: .semibold))
        .accessibilityAddTraits(BrowserSidebar.pinnedSectionHeadingTraits)
        .foregroundStyle(.secondary)
      Spacer()
      Button {
        drafts.begin(parentID: nil, in: store.session)
      } label: {
        Image(systemName: "folder.badge.plus").frame(width: 26, height: 26)
      }
      .help(ShellL10n.string("New Folder"))
      .accessibilityLabel(ShellL10n.string("New Folder"))
      .accessibilityIdentifier("sidebar-pinned-new-folder")
    }
    SidebarSectionDropTarget(
      store: store, pinned: true,
      height: groups.isEmpty ? 8 : 12,
      hint: groups.isEmpty ? ShellL10n.string("Drop to pin in this Space") : nil,
      targets: targets)
    if let draft, draft.section == .pinned, draft.parentID == nil,
      draft.editingFolderID == nil
    {
      folderDraftRow(depth: 0)
    }
    rowGroups(groups) { item in
      sidebarItemRow(
        item, tabIndex: tabIndex, folderRowIndex: folderRowIndex)
    }
  }

  /// The tab a list shows when the selection changes. A Favorite is not in the list.
  /// Each Space answers for itself, so that the list keeps its place while another one is in front.
  private var revealedTabID: UUID? {
    space.selectedFavoriteID == nil ? space.selectedTabID : nil
  }

  private func rowGroups(
    _ groups: [SidebarRowGroup], @ViewBuilder row: @escaping (PinnedSidebarItem) -> some View
  ) -> some View {
    ForEach(groups) { group in
      Group {
        if group.isRun {
          // The gap belongs to the row: a lazy stack leaves out its own spacing when it jumps to
          // rows it has not built yet.
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(group.items) { item in
              row(item).frame(height: SidebarRowGroup.rowPitch, alignment: .top)
            }
          }
          .frame(height: group.runHeight, alignment: .top)
        } else {
          ForEach(group.items) { row($0) }
        }
      }
      .sidebarRowGroupPlace(group.id)
    }
  }

  @ViewBuilder
  private func sidebarItemRow(
    _ item: PinnedSidebarItem, tabIndex: SidebarTabIndex, folderRowIndex: SidebarFolderRowIndex
  ) -> some View {
    switch item {
    case .folder(let folder, let depth):
      VStack(alignment: .leading, spacing: folder.isPinned ? SidebarRowGroup.rowSpacing : 0) {
        if draft?.editingFolderID == folder.id {
          folderDraftRow(depth: depth)
        } else {
          SidebarFolderItem(
            store: store, folder: folder, spaceID: space.id,
            indentation: SidebarRowGroup.indentation(depth),
            isActive: folderRowIndex.isActive(folder.id),
            hasContents: folderRowIndex.hasContents(folder.id),
            path: folderRowIndex.pathLabel(to: folder.id), targets: targets,
            drafts: drafts
          )
          .equatable()
        }
        if let draft, draft.editingFolderID == nil,
          draft.parentID == folder.id
        {
          folderDraftRow(depth: depth + 1)
        }
      }
    case .tab(let tab, let depth):
      if tabIndex.isSplitRowLeader(tab.id) {
        SidebarTabItem(
          store: store,
          model: SidebarTabItem.Model(
            tab: tab, depth: store.indentsTab(tab) ? depth : 0, in: space, index: tabIndex,
            selectedPageID: selectedPageID),
          targets: targets, drafts: drafts)
      }
    }
  }

  private func commitFolderDraft() {
    guard let draft = drafts.current, draft.isValid(in: store.session),
      commitFolder(draft)
    else { return }
    drafts.end()
  }

  private func commitFolder(_ draft: SidebarFolderDraft) -> Bool {
    switch draft.route {
    case .create:
      return store.createFolder(
        name: draft.name, in: draft.spaceID, section: draft.section, parentID: draft.parentID)
        != nil
    case .edit(_, let folder):
      return store.renameFolder(folder, in: draft.spaceID, name: draft.name)
    }
  }

  private func folderDraftRow(depth: Int) -> some View {
    let cancelLabel = draft?.cancelAccessibilityLabel ?? ShellL10n.string("Cancel")
    return HStack(spacing: 8) {
      Image(systemName: "folder").font(.system(size: 12)).foregroundStyle(.secondary)
      TextField(
        ShellL10n.string("Untitled"),
        // When the field ends it writes what it can read here, so that has to be the name of now.
        text: Binding(
          get: { drafts.current?.name ?? "" },
          set: { drafts.rename($0) }
        )
      )
      .font(.system(size: 13))
      .textFieldStyle(.plain)
      .accessibilityLabel(PanelsL10n.string("Folder name"))
      .focused($focusedDraft, equals: draft?.place)
      .onSubmit(commitFolderDraft)
      .onExitCommand { drafts.end() }
      Button(role: .cancel) {
        drafts.end()
      } label: {
        Image(systemName: "xmark")
      }
      .font(.system(size: 9, weight: .medium))
      .help(cancelLabel)
      .accessibilityLabel(cancelLabel)
    }
    .padding(.vertical, 7).padding(.horizontal, 10)
    .padding(.leading, SidebarRowGroup.indentation(depth))
    .background(
      sidebarReduceTransparency
        ? AnyShapeStyle(Color(nsColor: .controlBackgroundColor)) : AnyShapeStyle(.thinMaterial),
      in: RoundedRectangle(cornerRadius: 7)
    )
  }

  private func tidyTabs() {
    let tabs = space.tabs.filter { !$0.isPinned }
    guard !tabs.isEmpty, !tidyInProgress else { return }
    tidyInProgress = true
    Task { @MainActor in
      let groups = await SidebarTopicGrouping().groups(for: tabs)
      defer { tidyInProgress = false }
      guard store.session.selectedSpaceID == space.id,
        store.session.selectedSpace.tabs.filter({ !$0.isPinned }) == tabs
      else { return }
      store.applyTidyGroups(groups, in: space.id)
    }
  }
}
