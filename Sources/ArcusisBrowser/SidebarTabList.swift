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
  /// The folder or tab being named in this Space.
  let draft: SidebarNameDraft?
  let drafts: SidebarNameDrafts
  let tracker: SidebarScrollTracker
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.browserChromeAccessibilityOverrides) private var accessibilityOverrides
  @Environment(\.sidebarWork) private var work
  @State private var targets = SidebarDropTargets()
  @State private var changes = SidebarRowChanges()
  @State private var confirmsClearing = false
  @State private var tidyInProgress = false
  @FocusState private var focusedDraft: SidebarNameDraft.Route?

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
    let pinnedGroups = SidebarRowGroup.groups(
      pinnedItems.items, in: .pinned, tabIndex: tabIndex, folderRowIndex: folderRowIndex)
    let unpinnedGroups = SidebarRowGroup.groups(
      itemSections.unpinned, in: .today, tabIndex: tabIndex, folderRowIndex: folderRowIndex)
    let groups = pinnedGroups + unpinnedGroups
    let _ = changes.update(to: groups)
    SidebarTabScroll(
      selectedTabID: revealedTabID, arrival: arrival, newFolder: draft?.newFolder,
      groups: groups, reduceMotion: sidebarReduceMotion, tracker: tracker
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
          if store.historyPage != nil, isFront {
            SidebarHistoryRow(store: store)
          }
          SidebarSectionDropTarget(
            store: store, pinned: false, targets: targets)
          if let draft, draft.createsFolder(in: .today, parentID: nil) {
            folderDraftRow(draft, depth: 0)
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
    .animation(SidebarMotion.rows(reduceMotion: sidebarReduceMotion), value: draft?.newFolder)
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
      if let draft { focusedDraft = draft.route }
    }
    .onDisappear { targets.cancelHover() }
  }

  @ViewBuilder
  private func pinnedSection(
    _ groups: [SidebarRowGroup], tabIndex: SidebarTabIndex, folderRowIndex: SidebarFolderRowIndex
  ) -> some View {
    SidebarPinnedHeader(
      store: store, drafts: drafts, targets: targets, hasItems: !groups.isEmpty)
    if let draft, draft.createsFolder(in: .pinned, parentID: nil) {
      folderDraftRow(draft, depth: 0)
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
                .transition(SidebarRowTransition(rowID: item.rowID, changes: changes))
            }
          }
          .frame(height: group.runHeight, alignment: .top)
        } else {
          ForEach(group.items) { row($0) }
        }
      }
      // Rows that are built while the group is on its way move along with it.
      .geometryGroup()
      .sidebarRowGroupPlace(group.id)
      .transition(SidebarGroupTransition(id: group.id, changes: changes))
    }
  }

  @ViewBuilder
  private func sidebarItemRow(
    _ item: PinnedSidebarItem, tabIndex: SidebarTabIndex, folderRowIndex: SidebarFolderRowIndex
  ) -> some View {
    switch item {
    case .folder(let folder, let depth):
      VStack(alignment: .leading, spacing: folder.isPinned ? SidebarRowGroup.rowSpacing : 0) {
        if let draft, draft.editingFolderID == folder.id {
          folderDraftRow(draft, depth: depth)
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
        if let draft,
          draft.createsFolder(in: folder.isPinned ? .pinned : .today, parentID: folder.id)
        {
          folderDraftRow(draft, depth: depth + 1)
        }
      }
    case .tab(let tab, let depth):
      if !tabIndex.isSplitRowLeader(tab.id) {
        EmptyView()
      } else if let draft, let renamed = renamedTab(draft, inRowOf: tab, tabIndex: tabIndex) {
        nameField(
          draft, prompt: renamed.title,
          indentation: tab.isPinned ? SidebarRowGroup.indentation(depth) : 0
        ) {
          SidebarTabIcon(
            favicon: store.favicon(for: renamed, profileID: space.profileID),
            isPinned: renamed.isPinned
          )
          .frame(height: 20)  // Makes the field as high as the row it stands in for.
        }
      } else {
        SidebarTabItem(
          store: store,
          model: SidebarTabItem.Model(
            tab: tab, depth: depth, in: space, index: tabIndex, selectedPageID: selectedPageID),
          targets: targets, drafts: drafts)
      }
    }
  }

  /// The tab being renamed, when it stands in this row. In a Split View it can be any of its tabs,
  /// and the field takes the whole row.
  private func renamedTab(
    _ draft: SidebarNameDraft, inRowOf leader: BrowserTab, tabIndex: SidebarTabIndex
  ) -> BrowserTab? {
    guard let id = draft.editingTabID else { return nil }
    let members = tabIndex.split(ledBy: leader.id)?.tabIDs ?? [leader.id]
    return members.contains(id) ? tabIndex.tab(for: id) : nil
  }

  private func commitDraft() {
    guard let draft = drafts.current, draft.isValid(in: store.session), commit(draft) else {
      return
    }
    drafts.end()
  }

  private func commit(_ draft: SidebarNameDraft) -> Bool {
    switch draft.route {
    case .folder(.create(let space, let parent), let section):
      return store.createFolder(name: draft.name, in: space, section: section, parentID: parent)
        != nil
    case .folder(.edit(let space, let folder), _):
      return store.renameFolder(folder, in: space, name: draft.name)
    case .tab(_, let tab):
      store.renameTab(tab, to: draft.name)
      return true
    }
  }

  private func folderDraftRow(_ draft: SidebarNameDraft, depth: Int) -> some View {
    nameField(
      draft, prompt: ShellL10n.string("Untitled"), indentation: SidebarRowGroup.indentation(depth)
    ) {
      SidebarDisclosureChevron(isOpen: true).foregroundStyle(.tertiary)
      Image(systemName: "folder").font(.system(size: 12)).foregroundStyle(.secondary)
        .frame(height: 18)  // Makes the field as high as the row of a folder.
    }
    .id(draft.route)
    .sidebarRowGroupPlace(SidebarScrollTracker.newFolderPlace)
    .transition(SidebarRowTransition(changes: changes))
  }

  private func nameField(
    _ draft: SidebarNameDraft, prompt: String, indentation: CGFloat,
    @ViewBuilder icon: () -> some View
  ) -> some View {
    HStack(spacing: 8) {
      icon()
      TextField(
        prompt,
        // When the field ends it writes what it can read here, so that has to be the name of now.
        text: Binding(
          get: { drafts.name(of: draft) },
          set: { drafts.rename(draft, to: $0) }
        )
      )
      .font(.system(size: 13))
      .textFieldStyle(.plain)
      .accessibilityLabel(draft.fieldAccessibilityLabel)
      .accessibilityIdentifier("sidebar-name-field")
      .focused($focusedDraft, equals: draft.route)
      .onSubmit(commitDraft)
      .onExitCommand { drafts.end() }
      Button(role: .cancel) {
        drafts.end()
      } label: {
        Image(systemName: "xmark")
      }
      .font(.system(size: 9, weight: .medium))
      .help(draft.cancelAccessibilityLabel)
      .accessibilityLabel(draft.cancelAccessibilityLabel)
    }
    .padding(.vertical, 7).padding(.horizontal, 10)
    .padding(.leading, indentation)
    .background(
      sidebarReduceTransparency
        ? AnyShapeStyle(Color(nsColor: .controlBackgroundColor)) : AnyShapeStyle(.thinMaterial),
      in: SidebarRowHighlight.shape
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
