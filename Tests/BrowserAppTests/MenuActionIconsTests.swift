// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite @MainActor struct MenuActionIconsTests {
  @Test func allMenuActionIconsResolveToValidSystemSymbols() {
    #expect(!MenuActionIcon.allCases.isEmpty)
    for icon in MenuActionIcon.allCases {
      #expect(!icon.symbol.isEmpty, "Empty symbol for \(icon.rawValue)")
      #expect(
        NSImage(systemSymbolName: icon.symbol, accessibilityDescription: nil) != nil,
        "Unresolved SF Symbol '\(icon.symbol)' for MenuActionIcon.\(icon.rawValue)")
    }
  }

  @Test func sharedActionsStayConsistentAcrossMenusAndSiteControls() {
    #expect(MenuActionIcon.reload.symbol == SiteAction.reload.symbol)
    #expect(MenuActionIcon.delete.symbol == SiteAction.clearSiteData.symbol)
    #expect(MenuActionIcon.rename.symbol == MenuActionIcon.edit.symbol)
    #expect(MenuActionIcon.agentAllow.symbol == AgentTabSign.symbol)
    #expect(MenuActionIcon.folder.symbol == MenuActionIcon.moveToFolder.symbol)
    #expect(MenuActionIcon.showInFinder.symbol == MenuActionIcon.folder.symbol)
    #expect(MenuActionIcon.spaces.symbol == MenuActionIcon.moveToSpace.symbol)
    #expect(MenuActionIcon.bookmarks.symbol == MenuActionIcon.addBookmark.symbol)
  }

  @Test func downloadActionMappingCoversAllDownloadActions() {
    #expect(MenuActionIcon.downloadAction(.pause) == .pause)
    #expect(MenuActionIcon.downloadAction(.resume) == .resume)
    #expect(MenuActionIcon.downloadAction(.cancel) == .cancel)
    #expect(MenuActionIcon.downloadAction(.remove) == .removeFromList)
  }

  @Test func menuActionButtonAndSubmenuRenderCleanlyInLTRAndRTL() {
    for direction in [LayoutDirection.leftToRight, .rightToLeft] {
      let host = NSHostingView(
        rootView: Menu("Actions", icon: .spaces) {
          Button("Rename", icon: .rename) {}
          Menu("Move to Space", icon: .moveToSpace) {
            Button("Work", icon: .spaces) {}
          }
          Button("Delete", icon: .delete, role: .destructive) {}
        }
        .environment(\.layoutDirection, direction)
      )
      host.layoutSubtreeIfNeeded()
      #expect(host.fittingSize.width > 0)
      #expect(host.fittingSize.height > 0)
    }
  }

  @Test func spaceAndLibraryMenusRenderWithConsistentIcons() {
    let store = BrowserStore(sessionFile: nil)
    let space = store.session.selectedSpace
    let selection = LibraryTabSelection()
    let tabID = store.session.open(URL(string: "https://example.com")!)!

    let spaceHost = NSHostingView(
      rootView: Menu("Space") {
        SpaceMenuContent(store: store, space: space)
      })
    spaceHost.layoutSubtreeIfNeeded()
    #expect(spaceHost.fittingSize.width > 0)

    let tabHost = NSHostingView(
      rootView: Menu("Tab") {
        SidebarTabMenu(
          store: store, tabID: tabID, spaceID: space.id, drafts: SidebarNameDrafts())
      })
    tabHost.layoutSubtreeIfNeeded()
    #expect(tabHost.fittingSize.width > 0)

    let libraryHost = NSHostingView(
      rootView: Menu("Library Tab") {
        LibraryTabMenu(store: store, space: space, tabID: tabID, selection: selection)
      })
    libraryHost.layoutSubtreeIfNeeded()
    #expect(libraryHost.fittingSize.width > 0)
  }

  @Test func menuActionItemsAndSpaceSymbolsExposeNonNilMenuImages() throws {
    _ = NSApplication.shared
    let menu = NSHostingMenu(
      rootView: Group {
        Button("Rename", icon: .rename) {}
        Menu("Move to Space", icon: .moveToSpace) {
          Button(action: {}) {
            SpaceMenuLabel(name: "Work", symbol: "briefcase")
          }
          Button(action: {}) {
            SpaceMenuLabel(name: "Heritage", symbol: CustomSymbolIcon.starOfDavid.rawValue)
          }
          Button(action: {}) {
            SpaceMenuLabel(name: "Launch", symbol: "🚀")
          }
        }
        Button("Delete", icon: .delete, role: .destructive) {}
      })
    menu.delegate?.menuNeedsUpdate?(menu)
    menu.update()

    let renameItem = try #require(menu.items.first { $0.title == "Rename" })
    let moveItem = try #require(menu.items.first { $0.title == "Move to Space" })
    let deleteItem = try #require(menu.items.first { $0.title == "Delete" })
    #expect(renameItem.image != nil)
    #expect(moveItem.image != nil)
    #expect(deleteItem.image != nil)

    let submenu = try #require(moveItem.submenu)
    submenu.delegate?.menuNeedsUpdate?(submenu)
    submenu.update()
    for title in ["Work", "Heritage", "Launch"] {
      let item = try #require(submenu.items.first { $0.title == title })
      #expect(item.image != nil, "Missing menu image for Space item '\(title)'")
    }
  }

  @Test func spaceMenuSymbolsMatchMenuIconPointSize() {
    let emoji = SymbolImage.drawnMenuImage("🚀")
    let custom = CustomSymbolIcon.starOfDavid.templateNSImage(
      pointSize: SymbolImage.menuIconPointSize)
    #expect(emoji.size.height == SymbolImage.menuIconPointSize)
    #expect(custom.size.height == SymbolImage.menuIconPointSize)
  }
}

extension MenuActionIconsTests {
  private func menuItems(of content: some View) -> [NSMenuItem] {
    _ = NSApplication.shared
    let menu = NSHostingMenu(rootView: content)
    menu.delegate?.menuNeedsUpdate?(menu)
    menu.update()
    return menu.items.filter { !$0.isSeparatorItem }
  }

  @Test func menuActionButtonTogglesIconVisibilityForMenusAndAccessibilityActions() throws {
    let items = menuItems(
      of: Group {
        MenuActionButton("Open", icon: .open, showIcon: true) {}
        MenuActionButton("Delete", icon: .delete, showIcon: false, role: .destructive) {}
      })
    #expect(items.map(\.title) == ["Open", "Delete"])
    #expect(items[0].image != nil)
    #expect(items[1].image == nil)
  }

  @Test func spaceMenuContentExposesOrderedActionsIconsAndDisabledState() throws {
    let base = BrowserSession.fresh()
    let profile = BrowserProfile(name: "Personal")
    let first = BrowserSpace(
      profileID: profile.id, name: "Home", symbol: "house", tint: base.selectedSpace.tint)
    let second = BrowserSpace(
      profileID: profile.id, name: "Work", symbol: "briefcase", tint: base.selectedSpace.tint)
    let session = try BrowserSession(
      profiles: [profile], spaces: [first, second], selectedSpaceID: first.id)
    let store = BrowserStore(session: session)

    let items = menuItems(of: SpaceMenuContent(store: store, space: first))
    #expect(
      items.map(\.title) == [
        ShellL10n.string("Change Space Icon…"),
        ShellL10n.string("Rename Space…"),
        ShellL10n.string("Edit Theme Color…"),
        ShellL10n.string("Set Profile"),
        ShellL10n.string("New Folder"),
        ShellL10n.string("Move left"),
        ShellL10n.string("Move right"),
        ShellL10n.string("Delete Space"),
      ])
    for item in items {
      #expect(item.image != nil, "Missing icon on Space menu item '\(item.title)'")
    }
    #expect(items[5].isEnabled == false)
    #expect(items[6].isEnabled == true)
    #expect(items[7].isEnabled == true)

    let profileSub = try #require(items[3].submenu)
    profileSub.delegate?.menuNeedsUpdate?(profileSub)
    profileSub.update()
    let newProfile = try #require(
      profileSub.items.first { $0.title == ShellL10n.string("New Profile…") })
    #expect(newProfile.image != nil)
    #expect(newProfile.isEnabled == false)
  }

  @Test func sidebarTabAndSplitMemberMenusExposeOrderedActionsIconsAndDisabledState() throws {
    let base = BrowserSession.fresh()
    let profile = BrowserProfile(name: "Personal")
    let tab1 = BrowserTab(url: URL(string: "https://one.example")!, title: "One")
    let tab2 = BrowserTab(url: URL(string: "https://two.example")!, title: "Two")
    let folder = BrowserFolder(name: "Reading")
    let home = BrowserSpace(
      profileID: profile.id, name: "Home", symbol: "house", tint: base.selectedSpace.tint,
      tabs: [tab1, tab2], selectedTabID: tab1.id, folders: [folder])
    let work = BrowserSpace(
      profileID: profile.id, name: "Work", symbol: "briefcase", tint: base.selectedSpace.tint)
    let launch = BrowserSpace(
      profileID: profile.id, name: "Launch", symbol: "🚀", tint: base.selectedSpace.tint)
    let session = try BrowserSession(
      profiles: [profile], spaces: [home, work, launch], selectedSpaceID: home.id)
    let store = BrowserStore(session: session)
    let drafts = SidebarNameDrafts()

    let tabItems = menuItems(
      of: SidebarTabMenu(store: store, tabID: tab1.id, spaceID: home.id, drafts: drafts))
    #expect(
      tabItems.map(\.title) == [
        ShellL10n.string("Reload"),
        ShellL10n.string("Duplicate Tab"),
        ShellL10n.string("Copy URL"),
        ShellL10n.string("Split View with…"),
        ShellL10n.string("Add to Favorites"),
        ShellL10n.string("Pin tab"),
        ShellL10n.string("Keep tab alive"),
        ShellL10n.string("Move up"),
        ShellL10n.string("Move down"),
        ShellL10n.string("Move to Folder"),
        ShellL10n.string("Move to Space"),
        ShellL10n.string("Close tab"),
        ShellL10n.string("Close Other Tabs"),
      ])
    for item in tabItems {
      #expect(item.image != nil, "Missing icon on SidebarTabMenu item '\(item.title)'")
    }
    #expect(tabItems[0].isEnabled == false)
    #expect(tabItems[1].isEnabled == true)
    #expect(tabItems[7].isEnabled == false)
    #expect(tabItems[8].isEnabled == true)
    #expect(tabItems[12].isEnabled == true)

    let folderSub = try #require(tabItems[9].submenu)
    folderSub.delegate?.menuNeedsUpdate?(folderSub)
    folderSub.update()
    let readingItem = try #require(folderSub.items.first { $0.title == "Reading" })
    #expect(readingItem.image != nil)

    let spaceSub = try #require(tabItems[10].submenu)
    spaceSub.delegate?.menuNeedsUpdate?(spaceSub)
    spaceSub.update()
    #expect(spaceSub.items.map(\.title) == ["Work", "Launch"])
    for item in spaceSub.items {
      #expect(item.image != nil, "Missing Space icon for '\(item.title)'")
    }

    store.splitTabs(tab1.id, tab2.id)
    let splitItems = menuItems(
      of: SidebarSplitMemberMenu(store: store, tabID: tab1.id, spaceID: home.id, drafts: drafts))
    #expect(
      splitItems.map(\.title) == [
        ShellL10n.string("Reload"),
        ShellL10n.string("Duplicate Tab"),
        ShellL10n.string("Copy URL"),
        ShellL10n.string("Add to Favorites"),
        ShellL10n.string("Move to Folder"),
        ShellL10n.string("Separate from Split"),
        ShellL10n.string("Keep tab alive"),
        ShellL10n.string("Close tab"),
        ShellL10n.string("Close Other Tabs"),
      ])
    for item in splitItems {
      #expect(item.image != nil, "Missing icon on SidebarSplitMemberMenu item '\(item.title)'")
    }
  }

  @Test func recentDownloadsPopoverContextMenuExposesOrderedActionsWithIcons() throws {
    let profile = BrowserProfile(name: "Personal")
    let dir = FileManager.default.temporaryDirectory.appending(path: "menu-dl-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "notes.txt")
    try Data("hello".utf8).write(to: file)
    let download = try #require(
      BrowserDownload(
        id: UUID().uuidString.lowercased(), profileID: profile.id, filename: "notes.txt",
        path: file.path, sourceURL: "https://example.com/notes.txt", state: .finished,
        paused: false, dangerous: false, offTheRecord: false, received: 5, total: 5,
        startTime: 1_800_000_000))

    let recentPage = UnseenPage(
      RecentDownloadsPopover(
        items: [download], profileID: profile.id, selectedProfileID: { profile.id },
        dragURL: { _ in file }, dismiss: {}),
      size: NSSize(width: 320, height: 240))
    defer { recentPage.close() }
    let row = try #require(recentPage.elements.first { $0.text.contains("notes.txt") })
    #expect(
      recentPage.menuTitles(of: row) == [
        PanelsL10n.string("Quick Look"),
        PanelsL10n.string("Show in Finder"),
      ])
    #expect(row.actions.map(\.name).contains(PanelsL10n.string("Quick Look")))
    #expect(row.actions.map(\.name).contains(PanelsL10n.string("Show in Finder")))
  }

  @Test func historyRowContextMenuAndAccessibilityActionsStayInSync() async throws {
    let example = try HistoryExample.make(inHebrew: false)
    let source = HistorySourceFixture()
    source.visit("https://again.example/", "News", daysAgo: 0)
    let text = HistoryDateText(
      calendar: HistorySourceFixture.calendar, today: HistorySourceFixture.day(ago: 0))
    let model = HistoryPageModel(
      source: source, profileID: example.store.session.selectedSpace.profileID,
      calendar: text.calendar, delays: .init(typing: .zero, undo: .seconds(60)),
      now: { HistorySourceFixture.now })
    model.open()
    for _ in 0..<200 where model.pages.isEmpty {
      try await Task.sleep(for: .milliseconds(10))
    }
    let page = UnseenPage(
      HistoryPageView(store: example.store, model: model).shellLocalization(),
      size: NSSize(width: 1200, height: 800))
    defer { page.close() }
    let row = try #require(
      page.elements.first { $0.role == .button && $0.text.contains("again.example") })
    let menuTitles = page.menuTitles(of: row).filter { $0 != "-" }
    #expect(
      menuTitles == [
        PanelsL10n.string("Open"),
        PanelsL10n.string("Open in New Tab"),
        PanelsL10n.string("Copy Link"),
        PanelsL10n.format("Show Only %@", .string("again.example")),
        PanelsL10n.string("Delete from History"),
        PanelsL10n.format("Delete All from %@…", .string("again.example")),
      ])
    for title in menuTitles {
      #expect(row.actions.map(\.name).contains(title), "Missing VoiceOver action '\(title)'")
    }
  }

  @Test func libraryPanelBookmarkContextMenuCoversFolderAndBookmarkActions() throws {
    let store = BrowserStore(session: .fresh())
    let profileID = store.session.selectedSpace.profileID
    let barID = UUID()
    let otherID = UUID()
    let folderID = UUID()
    let bookmarkID = UUID()
    let payload: [String: Any] = [
      "bar": [
        "id": barID.uuidString,
        "k": "f",
        "t": "Bookmarks Bar",
        "c": [
          [
            "id": folderID.uuidString,
            "k": "f",
            "t": "Reading",
            "c": [
              [
                "id": bookmarkID.uuidString,
                "k": "u",
                "t": "Shaar",
                "u": "https://shaar.arcusis.com/",
              ]
            ],
          ]
        ],
      ],
      "other": [
        "id": otherID.uuidString,
        "k": "f",
        "t": "Other Bookmarks",
        "c": [] as [[String: Any]],
      ],
    ]
    store.library.onLoad = { _, _, done in done(.success(payload)) }
    store.library.refresh(profileID, section: .bookmarks)

    let page = UnseenPage(
      LibraryPanel(store: store, profileID: profileID, section: .bookmarks),
      size: NSSize(width: 600, height: 480))
    defer { page.close() }

    let folderRow = try #require(page.elements.first { $0.text.contains("Reading") })
    #expect(
      page.menuTitles(of: folderRow).filter { $0 != "-" } == [
        PanelsL10n.string("New folder inside…"),
        PanelsL10n.string("Add bookmark here…"),
        PanelsL10n.string("Edit…"),
        PanelsL10n.string("Move to folder"),
        PanelsL10n.string("Delete…"),
      ])
    #expect(page.choose(PanelsL10n.string("New folder inside…"), fromMenuOf: folderRow))
    #expect(page.choose(PanelsL10n.string("Add bookmark here…"), fromMenuOf: folderRow))
    #expect(page.choose(PanelsL10n.string("Edit…"), fromMenuOf: folderRow))
    #expect(
      page.choose(
        PanelsL10n.string("Move to folder"), "Other Bookmarks", fromMenuOf: folderRow))
    #expect(page.choose(PanelsL10n.string("Delete…"), fromMenuOf: folderRow))
  }

  @Test func historyRowMenuActionsInvokeCallbacks() async throws {
    let example = try HistoryExample.make(inHebrew: false)
    let source = HistorySourceFixture()
    source.visit("https://again.example/", "News", daysAgo: 0)
    let text = HistoryDateText(
      calendar: HistorySourceFixture.calendar, today: HistorySourceFixture.day(ago: 0))
    let model = HistoryPageModel(
      source: source, profileID: example.store.session.selectedSpace.profileID,
      calendar: text.calendar, delays: .init(typing: .zero, undo: .seconds(60)),
      now: { HistorySourceFixture.now })
    model.open()
    for _ in 0..<200 where model.pages.isEmpty {
      try await Task.sleep(for: .milliseconds(10))
    }
    let page = UnseenPage(
      HistoryPageView(store: example.store, model: model).shellLocalization(),
      size: NSSize(width: 1200, height: 800))
    defer { page.close() }
    let row = try #require(
      page.elements.first { $0.role == .button && $0.text.contains("again.example") })
    #expect(page.choose(PanelsL10n.string("Open"), fromMenuOf: row))
    #expect(page.choose(PanelsL10n.string("Open in New Tab"), fromMenuOf: row))
    #expect(page.choose(PanelsL10n.string("Copy Link"), fromMenuOf: row))
    #expect(
      page.choose(PanelsL10n.format("Show Only %@", .string("again.example")), fromMenuOf: row))
    #expect(
      page.choose(
        PanelsL10n.format("Delete All from %@…", .string("again.example")), fromMenuOf: row))
    #expect(page.choose(PanelsL10n.string("Delete from History"), fromMenuOf: row))
  }

  @Test func libraryDownloadsViewCoversRowActionsAndMediaFileActions() async throws {
    let store = BrowserStore(session: .fresh())
    let profile = store.session.selectedSpace.profileID
    let dir = FileManager.default.temporaryDirectory.appending(path: "lib-dl-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "photo.png")
    let bitmap = try #require(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
        bitsPerPixel: 0))
    let pngData = try #require(bitmap.representation(using: .png, properties: [:]))
    try pngData.write(to: file)
    let model = DownloadsModel(profileDirectory: { _ in dir })
    model.changed(
      [
        "id": UUID().uuidString.lowercased(),
        "filename": "photo.png",
        "path": file.path,
        "url": "https://example.com/photo.png",
        "state": "finished",
        "paused": false,
        "dangerous": false,
        "offTheRecord": false,
        "received": 100.0,
        "total": 100.0,
        "startTime": 1_800_000_000.0,
      ],
      profileID: profile)
    model.changed(
      [
        "id": UUID().uuidString.lowercased(),
        "filename": "archive.zip",
        "path": dir.appending(path: "archive.zip").path,
        "url": "https://example.com/archive.zip",
        "state": "downloading",
        "paused": false,
        "dangerous": false,
        "offTheRecord": false,
        "received": 50.0,
        "total": 100.0,
        "startTime": 1_800_000_100.0,
      ],
      profileID: profile)
    for _ in 0..<200
    where model.items(in: profile).count < 2
      || model.items(in: profile).first(where: { $0.filename == "photo.png" }).flatMap({
        model.previewURL(id: $0.id, profileID: profile)
      }) == nil
    {
      try await Task.sleep(for: .milliseconds(10))
    }

    let listPage = UnseenPage(
      LibraryDownloadsView(store: store, profileID: profile, mediaOnly: false, downloads: model),
      size: NSSize(width: 520, height: 360))
    defer { listPage.close() }
    #expect(listPage.elements.contains { $0.text.contains("photo.png") })
    #expect(listPage.elements.contains { $0.text.contains("archive.zip") })

    let mediaPage = UnseenPage(
      LibraryDownloadsView(store: store, profileID: profile, mediaOnly: true, downloads: model),
      size: NSSize(width: 400, height: 480))
    defer { mediaPage.close() }
    let card = try #require(mediaPage.button("photo.png"))
    #expect(
      mediaPage.menuTitles(of: card) == [
        PanelsL10n.string("Quick Look"),
        PanelsL10n.string("Show in Finder"),
        PanelsL10n.string("Open"),
      ])
    #expect(card.actions.map(\.name).contains(PanelsL10n.string("Quick Look")))
    #expect(card.actions.map(\.name).contains(PanelsL10n.string("Show in Finder")))
    #expect(card.actions.map(\.name).contains(PanelsL10n.string("Open")))
  }
}
