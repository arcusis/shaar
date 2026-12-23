// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

struct FavoritePageIndex {
  private let pagesByFavoriteID: [UUID: BrowserFavoritePage]

  init(_ pages: [BrowserFavoritePage]) {
    pagesByFavoriteID = Dictionary(
      pages.lazy.map { ($0.favoriteID, $0) }, uniquingKeysWith: { first, _ in first })
  }

  func page(for favoriteID: UUID) -> BrowserFavoritePage? {
    pagesByFavoriteID[favoriteID]
  }
}

struct BrowserSidebar: View {
  static let pinnedSectionHeadingTraits: AccessibilityTraits = .isHeader
  static let currentTabsSectionHeadingTraits: AccessibilityTraits = .isHeader

  static func currentTabsSectionLabel(
    language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    BrowserLocalization.string("Today's tabs", table: "Shell", language: language)
  }

  static func showsSpaceHeaderMenu(for store: BrowserStore) -> Bool {
    !store.isPrivate
  }

  static func accessibilityGroupLabel(
    language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    BrowserLocalization.string("Browser sidebar", table: "Shell", language: language)
  }

  @Bindable var store: BrowserStore
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.layoutDirection) private var layoutDirection
  @Environment(\.browserWindowIsFullScreen) private var isFullScreen
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.browserChromeAccessibilityOverrides) private var accessibilityOverrides
  @Environment(\.sidebarWork) private var work
  @Namespace private var sidebarMotionNamespace
  @State private var pagerState: SpacePagerState
  @State private var targetedSpace: UUID?
  @State private var dropTargets = SidebarDropTargets()
  @State private var newTabIsHovered = false
  @State private var recentDownloads: RecentDownloadsPresentation
  @State private var folderDrafts: SidebarFolderDrafts
  @State private var clearSpaceID: UUID?
  @State private var tidyInProgress = false
  @FocusState private var folderNameIsFocused: Bool
  let previewRecentDownloads: [BrowserDownload]?

  private var sidebarReduceMotion: Bool {
    reduceMotion || accessibilityOverrides.reduceMotion == true
  }

  private var sidebarReduceTransparency: Bool {
    reduceTransparency || accessibilityOverrides.reduceTransparency == true
  }

  private var sidebarMotion: Animation? {
    sidebarReduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.82)
  }

  private var sidebarLayoutKey: SidebarLayoutKey {
    SidebarLayoutKey(
      favorites: store.profileFavorites,
      folders: store.session.selectedSpace.folders,
      tabs: store.session.selectedSpace.tabs)
  }

  private var folderDraft: SidebarFolderDraft? { folderDrafts.current }

  init(
    store: BrowserStore, previewRecentDownloads: [BrowserDownload]? = nil,
    previewFolderDraft: SidebarFolderDraft? = nil, pagerState: SpacePagerState? = nil
  ) {
    self.store = store
    self.previewRecentDownloads = previewRecentDownloads
    _pagerState = State(initialValue: pagerState ?? SpacePagerState())
    _recentDownloads = State(
      initialValue: RecentDownloadsPresentation(profileID: store.session.selectedSpace.profileID))
    _folderDrafts = State(initialValue: SidebarFolderDrafts(current: previewFolderDraft))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      profileFavorites
        .id(
          sidebarReduceMotion
            ? SidebarLayoutIdentity.layout(sidebarLayoutKey) : .constant("favorites")
        )
        .transition(.opacity)
      VStack(alignment: .leading, spacing: 4) {
        if !Self.showsSpaceHeaderMenu(for: store) {
          HStack(spacing: 7) {
            Label {
              Text(store.session.selectedSpace.name)
            } icon: {
              SymbolImage(symbol: store.session.selectedSpace.symbol)
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color.primary.opacity(0.55))
            .lineLimit(1)
            .truncationMode(.tail)
            Spacer(minLength: 0)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .frame(height: 34)
          .accessibilityIdentifier("sidebar-space-header-private")
          .accessibilityLabel(
            ShellL10n.format(
              "%@, Profile: %@",
              arguments: [.string(store.session.selectedSpace.name), .string(store.profileName)])
          )
          .help(
            ShellL10n.format(
              "Space: %@ · Profile: %@",
              arguments: [.string(store.session.selectedSpace.name), .string(store.profileName)]))
        } else {
          Menu {
            SpaceMenuContent(store: store, space: store.session.selectedSpace)
          } label: {
            HStack(spacing: 7) {
              Label {
                Text(store.session.selectedSpace.name)
              } icon: {
                SymbolImage(symbol: store.session.selectedSpace.symbol)
              }
              .font(.system(size: 13, weight: .semibold))
              .foregroundStyle(Color.primary.opacity(0.55))
              .lineLimit(1)
              .truncationMode(.tail)
              Spacer(minLength: 0)
              Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.35))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 34)
            .contentShape(Rectangle())
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .menuStyle(.borderlessButton)
          .menuIndicator(.hidden)
          .accessibilityIdentifier("sidebar-space-header-menu")
          .contextMenu {
            SpaceMenuContent(store: store, space: store.session.selectedSpace)
          }
          .accessibilityLabel(
            ShellL10n.format(
              "%@, Profile: %@",
              arguments: [.string(store.session.selectedSpace.name), .string(store.profileName)])
          )
          .help(
            ShellL10n.format(
              "Space: %@ · Profile: %@",
              arguments: [.string(store.session.selectedSpace.name), .string(store.profileName)]))
        }
        if let notice = store.sidebarNotice {
          Text(notice).font(.caption).fixedSize(horizontal: false, vertical: true)
        }
      }
      SpacePager(store: store, state: pagerState, reduceMotion: sidebarReduceMotion) { space in
        tabList(space)
      }
      Spacer(minLength: 0)
      if let item = store.miniPlayerItem {
        SidebarMediaPlayer(
          item: item, onSelect: { store.selectPage(item.tabID) },
          onCommand: { store.performMedia($0, tabID: item.tabID) }
        )
        .transition(.opacity)
      }
      Divider()
      HStack(spacing: 8) {
        recentDownloadsControls
          .frame(height: 30)
        spaceSelectors
        Menu {
          Button(ShellL10n.string("New Folder")) { beginFolderDraft(parentID: nil) }
          Button(ShellL10n.string("New Space")) { store.spaceEditor = .create }
        } label: {
          Image(systemName: "plus")
            .font(.system(size: 16))
            .foregroundStyle(Color.primary.opacity(0.55))
            .frame(width: 30, height: 30)
        }
        .help(ShellL10n.string("Create a folder or space"))
        .accessibilityLabel(ShellL10n.string("Add Folder or Space"))
      }
      .frame(height: 32)
      .background {
        GeometryReader { geometry in
          Color.clear.preference(
            key: SidebarFooterBoundsPreferenceKey.self,
            value: geometry.frame(in: .named("sidebarBounds")))
        }
      }
      .accessibilityIdentifier("sidebar-space-footer")
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Self.accessibilityGroupLabel())
    .environment(\.sidebarMotionNamespace, sidebarMotionNamespace)
    .animation(sidebarMotion, value: sidebarLayoutKey)
    .buttonStyle(.plain)
    .padding(.horizontal, 10)
    .padding(.top, isFullScreen ? BrowserChromeLayout.fullScreenToggleRowHeight : 4)
    .padding(.bottom, 10)
    .background { SpaceSwipeNavigation(store: store, pager: pagerState) }
    .coordinateSpace(name: "sidebarBounds")
    .background {
      SpaceChromeTint(space: store.session.selectedSpace).color(for: colorScheme)
        .animation(
          sidebarReduceMotion ? nil : .easeOut(duration: 0.18),
          value: SpaceChromeTint(space: store.session.selectedSpace))
    }
    .animation(
      sidebarReduceMotion ? nil : .easeInOut(duration: 0.22),
      value: store.session.selectedSpaceID
    )
    .zIndex(1)
    .onChange(of: store.session.selectedSpaceID) { _, _ in
      folderDrafts.current = nil
      dropTargets.cancelHover()
    }
    .onChange(of: folderDrafts.focusRequests) { _, _ in folderNameIsFocused = true }
    .onDisappear { dropTargets.cancelHover() }
    .onAppear {
      if folderDraft != nil { folderNameIsFocused = true }
    }
  }

  private func tabList(_ space: BrowserSpace) -> some View {
    work?.lists += 1
    let tabIndex = SidebarTabIndex(tabs: space.tabs, splits: space.splits)
    let folderRowIndex = SidebarFolderRowIndex(
      space: space, activeFolderID: store.session.selectedPage?.tab.folderID)
    let itemSections = space.sidebarItemSections()
    let pinnedItems = SidebarPinnedItems { itemSections.pinned }
    let pinnedGroups = SidebarRowGroup.groups(pinnedItems.items, in: .pinned, tabIndex: tabIndex)
    let unpinnedGroups = SidebarRowGroup.groups(
      itemSections.unpinned, in: .today, tabIndex: tabIndex)
    return SidebarTabScroll(
      selectedTabID: revealedTabID(in: space),
      arrival: store.tabArrival?.spaceID == space.id ? store.tabArrival : nil,
      groups: pinnedGroups + unpinnedGroups, reduceMotion: sidebarReduceMotion
    ) {
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          ShellL10n.text("Pinned").font(.system(size: 11, weight: .semibold))
            .accessibilityAddTraits(Self.pinnedSectionHeadingTraits)
            .foregroundStyle(.secondary)
          Spacer()
          Button {
            beginFolderDraft(parentID: nil)
          } label: {
            Image(systemName: "folder.badge.plus").frame(width: 26, height: 26)
          }
          .help(ShellL10n.string("New Folder"))
          .accessibilityLabel(ShellL10n.string("New Folder"))
          .accessibilityIdentifier("sidebar-pinned-new-folder")
        }
        sectionDropTarget(
          pinned: true,
          height: pinnedItems.isEmpty ? 8 : 12,
          hint: pinnedItems.isEmpty
            ? ShellL10n.string("Drop to pin in this Space") : nil)
        if let folderDraft, folderDraft.section == .pinned, folderDraft.parentID == nil,
          folderDraft.editingFolderID == nil
        {
          folderDraftRow(depth: 0)
        }
        rowGroups(pinnedGroups) { item in
          sidebarItemRow(
            item, in: space, tabIndex: tabIndex, folderRowIndex: folderRowIndex)
        }
        VStack(alignment: .leading, spacing: 4) {
          if !space.tabs.isEmpty || !space.folders.isEmpty {
            HStack(spacing: 8) {
              Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1)
              Button(ShellL10n.string("Tidy")) { tidyTabs(in: space) }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .disabled(tidyInProgress || !space.tabs.contains { !$0.isPinned })
                .help(ShellL10n.string("Group today's tabs by topic"))
              Button(ShellL10n.string("Clear")) {
                clearSpaceID = space.id
              }
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(.secondary)
              .disabled(!space.tabs.contains { !$0.isPinned })
              .help(ShellL10n.string("Close today's tabs"))
            }
            .padding(.vertical, 6)
          }
          Button {
            store.showCommand()
          } label: {
            HStack(spacing: 9) {
              Image(systemName: "plus")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
              ShellL10n.text("New tab")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
              Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minHeight: 32)
            .contentShape(Rectangle())
            .background(
              newTabIsHovered ? Color.primary.opacity(0.07) : .clear,
              in: RoundedRectangle(cornerRadius: 8)
            )
          }
          .accessibilityLabel(ShellL10n.string("New tab"))
          .onHover { newTabIsHovered = $0 }
          .animation(sidebarReduceMotion ? nil : .easeOut(duration: 0.12), value: newTabIsHovered)
          .contextMenu {
            Button(ShellL10n.string("New Folder")) {
              beginFolderDraft(parentID: nil, section: .today)
            }
            Button(ShellL10n.string("Reopen last closed tab")) { store.reopenLastClosedTab() }
              .disabled(!store.canReopenClosedTab)
            Button(ShellL10n.string("Recently closed…")) { store.showRecentlyClosed() }
          }
          sectionDropTarget(pinned: false)
          if let folderDraft, folderDraft.section == .today, folderDraft.parentID == nil,
            folderDraft.editingFolderID == nil
          {
            folderDraftRow(depth: 0)
          }
          rowGroups(unpinnedGroups) { item in
            sidebarItemRow(
              item, in: space, tabIndex: tabIndex, folderRowIndex: folderRowIndex)
          }
          sectionDropTarget(pinned: false, isFooter: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Self.currentTabsSectionLabel())
        .accessibilityAddTraits(Self.currentTabsSectionHeadingTraits)
      }
    }
    .contextMenu {
      Button(ShellL10n.string("New Folder")) { beginFolderDraft(parentID: nil, section: .today) }
    }
    .confirmationDialog(
      ShellL10n.string("Close today's tabs?"),
      isPresented: Binding(
        get: { clearSpaceID == space.id },
        set: { if !$0 { clearSpaceID = nil } }
      ), titleVisibility: .visible
    ) {
      Button(ShellL10n.string("Close Tabs"), role: .destructive) {
        guard store.session.selectedSpaceID == space.id else { return }
        store.clearTodayTabs(in: space.id)
        clearSpaceID = nil
      }
    } message: {
      ShellL10n.text("Pinned tabs and favorites will be kept.")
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
  }

  /// The tab a list shows when the selection changes. A Favorite is not in the list.
  /// Each Space answers for itself, so that the list keeps its place while another one is in front.
  private func revealedTabID(in space: BrowserSpace) -> UUID? {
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
    _ item: PinnedSidebarItem, in space: BrowserSpace, tabIndex: SidebarTabIndex,
    folderRowIndex: SidebarFolderRowIndex
  ) -> some View {
    switch item {
    case .folder(let folder, let depth):
      VStack(alignment: .leading, spacing: folder.isPinned ? SidebarRowGroup.rowSpacing : 0) {
        if folderDraft?.editingFolderID == folder.id {
          folderDraftRow(depth: depth)
        } else {
          SidebarFolderItem(
            store: store, folder: folder, spaceID: space.id,
            indentation: SidebarRowGroup.indentation(depth),
            isActive: folderRowIndex.isActive(folder.id),
            hasContents: folderRowIndex.hasContents(folder.id),
            path: folderRowIndex.pathLabel(to: folder.id), targets: dropTargets,
            drafts: folderDrafts
          )
          .equatable()
        }
        if let folderDraft, folderDraft.editingFolderID == nil,
          folderDraft.parentID == folder.id
        {
          folderDraftRow(depth: depth + 1)
        }
      }
    case .tab(let tab, let depth):
      if tabIndex.isSplitRowLeader(tab.id) {
        SidebarTabItem(
          store: store,
          model: SidebarTabItem.Model(
            tab: tab, depth: depth, in: space, index: tabIndex,
            selectedPageID: store.session.selectedPage?.tab.id),
          targets: dropTargets, drafts: folderDrafts)
      }
    }
  }

  private var spaceSelectors: some View {
    GeometryReader { geometry in
      let spaces = store.session.spaces
      let selected = spaces.firstIndex { $0.id == store.session.selectedSpaceID } ?? 0
      let layout = SpaceIndicatorLayout(
        count: spaces.count, selectedIndex: selected, width: geometry.size.width)
      HStack(spacing: 0) {
        ForEach(Array(spaces[layout.visible])) { space in
          spaceSelector(
            space,
            width: space.id == store.session.selectedSpaceID
              ? layout.selectedWidth : layout.dotWidth)
        }
        if layout.overflowWidth > 0 {
          Menu {
            ForEach(spaces) { space in
              Button {
                store.perform(.space(space.id))
              } label: {
                if let custom = CustomSymbolIcon(rawValue: space.symbol) {
                  Label {
                    Text(space.name)
                  } icon: {
                    Image(nsImage: custom.templateNSImage(pointSize: 14))
                  }
                } else {
                  Label(space.name, systemImage: space.symbol)
                }
              }
            }
          } label: {
            Image(systemName: "ellipsis")
              .font(.system(size: 12))
              .frame(width: layout.overflowWidth, height: 30)
          }
          .menuStyle(.borderlessButton)
          .menuIndicator(.hidden)
          .fixedSize()
          .help(ShellL10n.string("More Spaces"))
          .accessibilityLabel(ShellL10n.string("More Spaces"))
        }
      }
      .frame(width: geometry.size.width, height: geometry.size.height)
    }
    .frame(maxWidth: .infinity)
    .coordinateSpace(name: "sidebarSpaceViewport")
    .background {
      GeometryReader { geometry in
        Color.clear.preference(
          key: SidebarSpaceRevealFramesPreferenceKey.self,
          value: SidebarRevealFrames(
            viewport: CGRect(origin: .zero, size: geometry.size)))
      }
    }
  }

  private func spaceSelector(_ space: BrowserSpace, width: CGFloat) -> some View {
    Button {
      store.perform(.space(space.id))
    } label: {
      Group {
        if space.id == store.session.selectedSpaceID {
          SymbolImage(symbol: space.symbol)
            .font(.system(size: 14))
            .foregroundStyle(Color.primary)
        } else {
          Circle()
            .fill(Color.primary.opacity(0.35))
            .frame(width: 6, height: 6)
        }
      }
      .frame(width: width, height: 30)
      .contentShape(Rectangle())
    }
    .help(space.name)
    .accessibilityLabel(ShellL10n.format("Switch to %@", arguments: [.string(space.name)]))
    .accessibilityAddTraits(
      space.id == store.session.selectedSpaceID ? .isSelected : []
    )
    .id(space.id)
    .background {
      if space.id == store.session.selectedSpaceID {
        GeometryReader { geometry in
          Color.clear.preference(
            key: SidebarSpaceRevealFramesPreferenceKey.self,
            value: SidebarRevealFrames(
              selected: geometry.frame(in: .named("sidebarSpaceViewport")),
              selectedID: space.id))
        }
      }
    }
    .draggable(SidebarTransfer.space(sessionID: store.dragSessionID, spaceID: space.id))
    .dropDestination(for: SidebarTransfer.self) { items, point in
      guard items.count == 1, let item = items.first else { return false }
      let spaces = store.session.spaces
      let index = spaces.firstIndex { $0.id == space.id }
      let next = index.flatMap {
        spaces.indices.contains($0 + 1) ? spaces[$0 + 1].id : nil
      }
      let beforeTarget = SpaceIndicatorLayout.insertsBeforeTarget(
        at: point.x, width: width, isRightToLeft: layoutDirection == .rightToLeft)
      return store.acceptSidebarDrop(
        item, into: space.id,
        beforeSpace: beforeTarget ? space.id : next)
    } isTargeted: { targeted in
      targetedSpace = targetedSpace.updatingTarget(space.id, isActive: targeted)
    }
    .overlay(
      RoundedRectangle(cornerRadius: 8).strokeBorder(
        targetedSpace == space.id ? Color.accentColor : .clear, lineWidth: 2)
    )
    .contextMenu {
      SpaceMenuContent(store: store, space: space)
    }
  }

  private var profileFavorites: some View {
    let pages = FavoritePageIndex(store.session.favoritePages)
    let favorites = store.profileFavorites.map { favorite in
      let page = pages.page(for: favorite.id)
      return FavoriteTile(
        id: favorite.id, title: favorite.title, url: page?.tab.url ?? favorite.originalURL,
        image: store.favicon(for: favorite), pageID: page?.tab.id)
    }
    return ProfileFavoritesGrid(
      favorites: favorites,
      selectedID: store.session.selectedSpace.selectedFavoriteID,
      profileID: store.session.selectedSpace.profileID,
      dragSessionID: store.dragSessionID,
      onSelect: { _ = store.selectFavorite($0) },
      onReset: { _ = store.resetFavorite($0) },
      onRemove: { _ = store.removeFavorite($0) },
      onMoveBefore: { _ = store.moveFavorite($0, before: $1) },
      onTabDrop: { store.acceptFavoritesDrop($0, before: $1) },
      accessibilityOverrides: ProfileFavoritesAccessibilityOverrides(
        reduceMotion: sidebarReduceMotion,
        reduceTransparency: sidebarReduceTransparency),
      activeDrag: store.sidebarDrag,
      dropRefusal: store.favoritesDropRefusal(for: store.sidebarDrag),
      onBeginDrag: { store.beginSidebarDrag($0) })
  }

  private var recentDownloadsControls: some View {
    let profileID = store.session.selectedSpace.profileID
    let downloads = store.engine?.downloads
    let epoch = recentDownloads.epoch
    let isActive = store.libraryDrawerSection != nil || recentDownloads.isOpen
    let controlLabel = store.isPrivate ? ShellL10n.string("Spaces") : ShellL10n.string("Downloads")
    return Button(action: openLibraryDrawerFromButton) {
      Image(systemName: store.isPrivate ? "square.grid.2x2" : "archivebox")
        .font(.system(size: 16))
        .foregroundStyle(Color.primary.opacity(isActive ? 0.9 : 0.55))
        .frame(width: 30, height: 30)
        .background(
          Color.primary.opacity(isActive ? 0.1 : 0),
          in: RoundedRectangle(cornerRadius: 8))
    }
    .contextMenu {
      if store.isPrivate {
        Button(ShellL10n.string("Spaces")) { _ = store.toggleLibraryDrawer() }
      } else {
        Button(ShellL10n.string("Show recent downloads")) {
          toggleRecentDownloadsFromMenu()
        }
        Button(ShellL10n.string("Bookmarks…")) { store.showLibrary(.bookmarks) }
        Button(ShellL10n.string("History…")) { store.showLibrary(.history) }
      }
    }
    .accessibilityLabel(controlLabel)
    .help(controlLabel)
    .buttonStyle(.plain)
    .overlay(alignment: .bottomLeading) {
      Group {
        if recentDownloads.isOpen || previewRecentDownloads != nil,
          downloadsProfileIsCurrent(profileID),
          let items = previewRecentDownloads ?? downloads?.libraryItems(in: profileID)
        {
          RecentDownloadsPopover(
            items: items, profileID: profileID,
            selectedProfileID: { store.session.selectedSpace.profileID },
            dragURL: { item in
              guard previewRecentDownloads == nil, downloadsProfileIsCurrent(profileID),
                recentDownloads.epoch == epoch,
                let downloads
              else { return nil }
              return downloads.fileForDrag(
                id: item.id, profileID: profileID,
                selectedProfileID: store.session.selectedSpace.profileID)
            },
            dismiss: {
              guard downloadsProfileIsCurrent(profileID), recentDownloads.epoch == epoch
              else { return }
              recentDownloads.dismiss(profileID: profileID, epoch: epoch)
            },
            backdrop: SpaceChromeTint(space: store.session.selectedSpace).color(for: colorScheme)
          )
          .offset(y: -40)
          .transition(.opacity)
        }
      }
      .animation(
        reduceMotion ? nil : .easeOut(duration: 0.14),
        value: recentDownloads.isOpen
      )
      .transaction { transaction in
        if reduceMotion {
          transaction.animation = nil
          transaction.disablesAnimations = true
        }
      }
    }
    .onExitCommand {
      guard downloadsProfileIsCurrent(profileID), recentDownloads.epoch == epoch else { return }
      recentDownloads.dismiss(profileID: profileID, epoch: epoch)
    }
    .onChange(of: profileID) { _, newProfileID in
      var transaction = Transaction(animation: nil)
      transaction.disablesAnimations = true
      withTransaction(transaction) {
        recentDownloads.selectProfile(newProfileID)
      }
    }
    .onChange(of: store.libraryDrawerSection) { _, section in
      if section != nil { closeRecentDownloadsPreview() }
    }
    .onChange(of: store.commandIsOpen) { _, isOpen in
      if isOpen { closeRecentDownloadsPreview() }
    }
    .onChange(of: store.sheet?.id) { _, sheetID in
      if sheetID != nil { closeRecentDownloadsPreview() }
    }
  }

  private func beginFolderDraft(parentID: UUID?, section: SidebarSection = .pinned) {
    folderDrafts.begin(parentID: parentID, section: section, in: store.session)
  }

  private func commitFolderDraft() {
    guard let draft = folderDraft, draft.isValid(in: store.session),
      commitFolder(draft)
    else { return }
    folderDrafts.current = nil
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
    let cancelLabel = folderDraft?.cancelAccessibilityLabel ?? ShellL10n.string("Cancel")
    return HStack(spacing: 8) {
      Image(systemName: "folder").font(.system(size: 12)).foregroundStyle(.secondary)
      TextField(
        ShellL10n.string("Untitled"),
        text: Binding(
          get: { folderDraft?.name ?? "" },
          set: { folderDrafts.current?.name = $0 }
        )
      )
      .font(.system(size: 13))
      .textFieldStyle(.plain)
      .accessibilityLabel(PanelsL10n.string("Folder name"))
      .focused($folderNameIsFocused)
      .onSubmit(commitFolderDraft)
      .onExitCommand { folderDrafts.current = nil }
      Button(role: .cancel) {
        folderDrafts.current = nil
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
      reduceTransparency
        ? AnyShapeStyle(Color(nsColor: .controlBackgroundColor)) : AnyShapeStyle(.thinMaterial),
      in: RoundedRectangle(cornerRadius: 7)
    )
  }

  private func downloadsProfileIsCurrent(_ profileID: UUID) -> Bool {
    store.session.selectedSpace.profileID == profileID
  }

  private func toggleRecentDownloadsFromMenu() {
    guard !store.isPrivate, store.libraryDrawerSection == nil,
      !store.commandIsOpen, store.sheet == nil
    else { return }
    recentDownloads.toggle(
      profileID: store.session.selectedSpace.profileID, epoch: recentDownloads.epoch)
  }

  func openLibraryDrawerFromButton() {
    closeRecentDownloadsPreview()
    _ = store.toggleLibraryDrawer()
  }

  private func closeRecentDownloadsPreview() {
    recentDownloads.dismiss(
      profileID: store.session.selectedSpace.profileID, epoch: recentDownloads.epoch)
  }

  private func tidyTabs(in space: BrowserSpace) {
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

  private func sectionDropTarget(
    pinned: Bool, isFooter: Bool = false, height: CGFloat = 12, hint: String? = nil
  ) -> some View {
    let space = store.session.selectedSpace.id
    let zone = sectionZone(pinned: pinned, isFooter: isFooter)
    let showsHint = hint != nil && store.tabDrag != nil
    return Color.clear
      .frame(maxWidth: .infinity)
      .frame(height: sectionDropHeight(showsHint: showsHint, isFooter: isFooter, height: height))
      .overlay {
        if showsHint, let hint {
          SidebarDropHint(title: hint, symbol: "pin", isTargeted: dropTargets.section == zone)
        }
      }
      .contentShape(Rectangle())
      .overlay(alignment: .center) {
        if dropTargets.section == zone {
          Capsule().fill(Color.accentColor).frame(height: 2)
        }
      }
      .dropDestination(for: SidebarTransfer.self) { items, _ in
        guard items.count == 1, let item = items.first else { return false }
        return store.acceptSidebarDrop(item, into: space, pinned: pinned)
      } isTargeted: { targeted in
        dropTargets.section = dropTargets.section.updatingTarget(zone, isActive: targeted)
      }
      .animation(sidebarReduceMotion ? nil : .easeOut(duration: 0.12), value: dropTargets.section)
      .animation(sidebarMotion, value: showsHint)
      .accessibilityHidden(true)
  }

  private func sectionZone(pinned: Bool, isFooter: Bool) -> String {
    if isFooter { return "end" }
    return pinned ? "pinned" : "tabs"
  }

  private func sectionDropHeight(showsHint: Bool, isFooter: Bool, height: CGFloat) -> CGFloat {
    if showsHint { return 40 }
    return isFooter ? 32 : height
  }

}

@MainActor
final class SidebarFolderHoverDelay {
  private var task: Task<Void, Never>?
  private var activeID: UUID?

  var isScheduled: Bool { activeID != nil }

  func schedule(
    until deadline: ContinuousClock.Instant,
    isCurrent: @escaping @MainActor () -> Bool,
    activate: @escaping @MainActor () -> Void
  ) {
    guard activeID == nil else { return }
    let id = UUID()
    activeID = id
    task = Task { @MainActor [weak self] in
      do { try await Task.sleep(until: deadline, clock: .continuous) } catch {}
      guard let self, self.activeID == id else { return }
      self.activeID = nil
      self.task = nil
      guard !Task.isCancelled, isCurrent() else { return }
      activate()
    }
  }

  func cancel() {
    activeID = nil
    task?.cancel()
    task = nil
  }

  func waitForCurrentTask() async {
    await task?.value
  }
}

enum SidebarFolderReorder {
  static func siblings(of folder: BrowserFolder, in space: BrowserSpace) -> [BrowserFolder] {
    space.folders.filter {
      $0.parentID == folder.parentID && $0.isPinned == folder.isPinned
    }
  }
}

/// What dropping a dragged tab onto a sidebar tab row does.
enum SidebarTabDropIntent: Equatable {
  case reorderBefore, reorderAfter, split, addToSplit

  /// The middle band of a row combines tabs; its top and bottom edges reorder.
  static func at(_ y: CGFloat, joinsSplit: Bool) -> Self {
    if y < 8 { return .reorderBefore }
    if y > 28 { return .reorderAfter }
    return joinsSplit ? .addToSplit : .split
  }

  var combinesTabs: Bool { self == .split || self == .addToSplit }
}
