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
  @Namespace private var sidebarMotionNamespace
  @State private var pagerState: SpacePagerState
  @State private var targetedSpace: UUID?
  @State private var recentDownloads: RecentDownloadsPresentation
  @State private var folderDraft: SidebarFolderDraft?
  @State private var folderDrafts: SidebarFolderDrafts
  @State private var scrollPlaces = SidebarScrollPlaces()
  @State private var pointer = SidebarPointer()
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

  init(
    store: BrowserStore, previewRecentDownloads: [BrowserDownload]? = nil,
    previewFolderDraft: SidebarFolderDraft? = nil, pagerState: SpacePagerState? = nil
  ) {
    self.store = store
    self.previewRecentDownloads = previewRecentDownloads
    _pagerState = State(initialValue: pagerState ?? SpacePagerState())
    _recentDownloads = State(
      initialValue: RecentDownloadsPresentation(profileID: store.session.selectedSpace.profileID))
    _folderDraft = State(initialValue: previewFolderDraft)
    _folderDrafts = State(initialValue: SidebarFolderDrafts(previewFolderDraft))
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
        SidebarTabList(
          store: store, space: space, isFront: space.id == store.session.selectedSpaceID,
          selectedPageID: space.id == store.session.selectedSpaceID && !store.showsHistoryPage
            ? store.session.selectedPage?.tab.id : nil,
          arrival: store.tabArrival?.spaceID == space.id ? store.tabArrival : nil,
          draft: folderDraft?.spaceID == space.id ? folderDraft : nil,
          drafts: folderDrafts,
          tracker: scrollPlaces.tracker(for: space.id)
        )
        .equatable()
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
          Button(ShellL10n.string("New Folder")) {
            folderDrafts.begin(parentID: nil, in: store.session)
          }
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
    // Without a shape of its own it would reach over the hidden lists beside the one in front.
    .contentShape(.accessibility, Rectangle())
    .environment(\.sidebarMotionNamespace, sidebarMotionNamespace)
    .environment(\.sidebarPointer, pointer)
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
    .onAppear {
      folderDrafts.shown = $folderDraft
    }
    .onChange(of: store.session.selectedSpaceID) { _, _ in
      folderDrafts.end()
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
      selectedID: store.showsHistoryPage
        ? nil : store.session.selectedSpace.selectedFavoriteID,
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
        Button(ShellL10n.string("History…")) { store.showHistory() }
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
