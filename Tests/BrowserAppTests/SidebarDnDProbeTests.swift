// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import ArcusisBrowser

@Suite(.serialized) @MainActor
struct SidebarDnDProbeTests {
  init() throws {
    let type = UTType("com.arcusis.browser.sidebar-item")
    try #require(
      type?.isDeclared == true && type?.conforms(to: .data) == true,
      "Native drop probes require the registered_sidebar_type fixture used by ci-stage.py and sidebar-dnd-probe.py."
    )
  }

  @Test(arguments: [0, 1]) func pinnedToFavoritesOffscreenDrop(existingFavorites: Int) async throws
  {
    _ = NSApplication.shared
    let store = BrowserStore()
    let opened = store.session.open(URL(string: "https://pinned.example")!)
    let id = try #require(opened)
    store.togglePin(id)
    if existingFavorites > 0 {
      _ = store.session.addFavorite(
        profileID: store.session.selectedSpace.profileID,
        originalURL: URL(string: "https://favorite.example")!, title: "Existing")
    }
    store.tabDrag = TabDrag(tabID: id, fromSplitPane: false)
    let item = SidebarTransfer.tab(
      sessionID: store.dragSessionID, sourceSpaceID: store.session.selectedSpaceID, tabID: id)
    store.sidebarDrag = item
    let host = NSHostingView(rootView: BrowserSidebar(store: store))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 260, height: 700), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(150))
    host.layoutSubtreeIfNeeded()
    func receivers(_ view: NSView) -> [NSView] {
      (view.registeredDraggedTypes.isEmpty ? [] : [view]) + view.subviews.flatMap(receivers)
    }
    let point = NSPoint(x: 40, y: 20)
    let candidates = receivers(host).filter { $0.convert($0.bounds, to: host).contains(point) }
    print("OFFSCREEN_RECEIVERS: \(candidates.map { $0.convert($0.bounds, to: host) })")
    let receiver = try #require(candidates.last)
    let info = try OffscreenSidebarDrag(window: window, item: item)
    info.location = host.convert(point, to: nil)
    let operation = receiver.draggingEntered(info)
    print("OFFSCREEN_FAVORITES_OPERATION: \(operation.rawValue)")
    #expect(!operation.isEmpty)
    if receiver.prepareForDragOperation(info) { _ = receiver.performDragOperation(info) }
    try await Task.sleep(for: .milliseconds(150))
    #expect(store.session.favoritePages.contains { $0.tab.id == id })
    #expect(!store.session.selectedSpace.tabs.contains { $0.id == id })
    #expect(!window.isVisible && !window.isKeyWindow)
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
      .appending(path: "build/Verification/sidebar-dnd")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    host.layoutSubtreeIfNeeded()
    _ = try VisualCapture.render(
      host, to: root.appending(path: "favorites-\(existingFavorites).png"))
  }

  @Test func splitMemberOutAfterDragStateExpires() async throws {
    let store = BrowserStore()
    let space = store.session.selectedSpaceID
    let openedFirst = store.session.open(URL(string: "https://one.example")!)
    let openedSecond = store.session.open(URL(string: "https://two.example")!)
    let first = try #require(openedFirst)
    let second = try #require(openedSecond)
    store.togglePin(first)
    store.togglePin(second)
    store.splitTabs(first, second)
    let transfer = store.beginTabDrag(second, spaceID: space, fromSplitPane: true)
    // AppKit may deliver the drop after the transient drag presentation is cleared.
    store.tabDrag = nil
    #expect(store.acceptSidebarDrop(transfer, into: space, pinned: true))
    #expect(store.session.selectedSpace.splits.isEmpty)
  }
}

@MainActor
private final class OffscreenSidebarDrag: NSObject, NSDraggingInfo {
  let draggingDestinationWindow: NSWindow?
  let draggingPasteboard = NSPasteboard.withUniqueName()
  let draggingSourceOperationMask: NSDragOperation = .every
  var location = NSPoint(x: 120, y: 20)
  var draggingLocation: NSPoint { location }
  var draggedImageLocation: NSPoint { .zero }
  nonisolated var draggedImage: NSImage? { nil }
  var draggingSource: Any? { draggingDestinationWindow?.contentView }
  var draggingSequenceNumber: Int { 383 }
  var draggingFormation: NSDraggingFormation = .none
  var animatesToDestination = false
  var numberOfValidItemsForDrop = 1
  var springLoadingHighlight: NSSpringLoadingHighlight { .none }

  init(window: NSWindow, item: SidebarTransfer) throws {
    draggingDestinationWindow = window
    super.init()
    draggingPasteboard.setData(
      try JSONEncoder().encode(item),
      forType: NSPasteboard.PasteboardType("com.arcusis.browser.sidebar-item"))
  }

  init(window: NSWindow, fileURL: URL) {
    draggingDestinationWindow = window
    super.init()
    draggingPasteboard.writeObjects([fileURL as NSURL])
  }

  func slideDraggedImage(to point: NSPoint) {}
  nonisolated override func namesOfPromisedFilesDropped(atDestination destination: URL) -> [String]?
  { nil }
  func resetSpringLoading() {}
  func enumerateDraggingItems(
    options: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes: [AnyClass],
    searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
  ) {
    for (index, item) in (draggingPasteboard.pasteboardItems ?? []).enumerated() {
      var stop: ObjCBool = false
      block(NSDraggingItem(pasteboardWriter: item), index, &stop)
      if stop.boolValue { break }
    }
  }
}

@MainActor
private final class OffscreenSidebarMount {
  let host: NSHostingView<AnyView>
  let window: NSWindow
  private(set) var lastOperation: NSDragOperation = []
  final class Measurements { var grid = FavoritesGridPresentation() }
  let measurements = Measurements()

  init(
    store: BrowserStore, draft: SidebarFolderDraft? = nil, rtl: Bool = false, reduced: Bool = false
  ) {
    _ = NSApplication.shared
    let measurements = measurements
    host = NSHostingView(
      rootView: AnyView(
        BrowserSidebar(store: store, previewFolderDraft: draft)
          .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
          .environment(
            \.browserChromeAccessibilityOverrides,
            BrowserChromeAccessibilityOverrides(reduceMotion: reduced)
          )
          .onPreferenceChange(FavoritesGridPresentationKey.self) { measurements.grid = $0 }
      ))
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 260, height: 700), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
  }

  var receivers: [NSView] {
    func collect(_ view: NSView) -> [NSView] {
      (view.registeredDraggedTypes.isEmpty ? [] : [view]) + view.subviews.flatMap(collect)
    }
    return collect(host)
  }

  func settle() async throws {
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(150))
    host.layoutSubtreeIfNeeded()
    #expect(!window.isVisible && !window.isKeyWindow)
  }

  func drop(
    _ item: SidebarTransfer, on receiver: NSView, hold: Duration = .zero,
    busyMainActor: Bool = false, point: CGPoint? = nil,
    duringHover: (() async throws -> Void)? = nil
  ) async throws
    -> Bool
  {
    let info = try OffscreenSidebarDrag(window: window, item: item)
    info.location = receiver.convert(
      point ?? NSPoint(x: receiver.bounds.midX, y: receiver.bounds.midY), to: nil)
    if busyMainActor {
      // Queue work ahead of the hover task, as other native suites do in a full test run.
      Task { @MainActor in Self.blockMainActor() }
    }
    let operation = receiver.draggingEntered(info)
    lastOperation = operation
    if hold > .zero {
      _ = receiver.draggingUpdated(info)
      try await Task.sleep(for: hold)
    }
    try await duringHover?()
    let accepted =
      !operation.isEmpty && receiver.prepareForDragOperation(info)
      && receiver.performDragOperation(info)
    try await Task.sleep(for: .milliseconds(150))
    receiver.draggingExited(info)
    #expect(!window.isVisible && !window.isKeyWindow)
    return accepted
  }

  func renderedText() async throws -> String {
    host.layoutSubtreeIfNeeded()
    guard host.bounds.width > 1, host.bounds.height > 1,
      let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)
    else { throw VisualTextRecognitionError.unreadableImage }
    host.cacheDisplay(in: host.bounds, to: bitmap)
    guard let image = bitmap.cgImage else { throw VisualTextRecognitionError.unreadableImage }
    return try await VisualTextRecognition.literalLines(in: image).joined(separator: "\n")
  }

  private static func blockMainActor() {
    Thread.sleep(forTimeInterval: 1)
  }

  func capture(_ name: String, root: URL) throws {
    host.layoutSubtreeIfNeeded()
    _ = try VisualCapture.render(host, to: root.appending(path: name))
  }

  func close() { window.close() }
}

extension SidebarDnDProbeTests {
  @Test func nativeFavoritePinnedAndTodayDropsCoverEveryDirection() async throws {
    let store = BrowserStore()
    let space = store.session.selectedSpaceID
    let favoriteNames: [String] = ["favorite-a", "favorite-b"]
    let favorites = favoriteNames.compactMap { name in
      store.session.addFavorite(
        profileID: store.session.selectedSpace.profileID,
        originalURL: URL(string: "https://\(name).example")!, title: name)
    }
    #expect(favorites.count == 2)
    let today = ["today-a", "today-b"].map {
      store.session.open(URL(string: "https://\($0).example")!)!
    }
    let pinned = ["pinned-a", "pinned-b"].map {
      store.session.open(URL(string: "https://\($0).example")!)!
    }
    for tab in pinned { store.togglePin(tab) }

    let mounted = OffscreenSidebarMount(store: store)
    defer { mounted.close() }
    try await mounted.settle()

    func favoriteReceiver() throws -> NSView {
      let receiver = mounted.receivers.last {
        $0.convert($0.bounds, to: mounted.host).minY < 10
      }
      return try #require(receiver)
    }
    func sectionReceiver(pinned: Bool) throws -> NSView {
      let receiver = mounted.receivers.first {
        abs($0.bounds.height - (pinned ? 8 : 32)) < 1 && $0.bounds.width > 100
      }
      return try #require(receiver)
    }
    func transfer(_ tab: UUID) -> SidebarTransfer {
      .tab(sessionID: store.dragSessionID, sourceSpaceID: space, tabID: tab)
    }
    func favoriteTransfer(_ favorite: UUID) -> SidebarTransfer {
      .favorite(
        ProfileFavoriteDrag(
          profileID: store.session.selectedSpace.profileID,
          dragSessionID: store.dragSessionID,
          favoriteID: favorite,
          favoriteIDs: store.profileFavorites.map(\.id)))
    }

    // Today -> Favorites and Pinned -> Favorites use the native grid receiver.
    #expect(try await mounted.drop(transfer(today[0]), on: favoriteReceiver()))
    try await mounted.settle()
    #expect(try await mounted.drop(transfer(pinned[0]), on: favoriteReceiver()))
    try await mounted.settle()

    // Favorites -> Pinned and Favorites -> Today use the native section receivers.
    #expect(
      try await mounted.drop(favoriteTransfer(favorites[0]), on: sectionReceiver(pinned: true)))
    try await mounted.settle()
    #expect(
      try await mounted.drop(favoriteTransfer(favorites[1]), on: sectionReceiver(pinned: false)))
    try await mounted.settle()

    // Today -> Pinned and Pinned -> Today complete the remaining cross-zone directions.
    #expect(try await mounted.drop(transfer(today[1]), on: sectionReceiver(pinned: true)))
    try await mounted.settle()
    #expect(try await mounted.drop(transfer(pinned[1]), on: sectionReceiver(pinned: false)))

    #expect(
      store.profileFavorites.map(\.originalURL.host) == ["pinned-a.example", "today-a.example"])
    #expect(
      store.session.selectedSpace.tabs.filter(\.isPinned).map(\.url.host) == [
        "favorite-a.example", "today-b.example",
      ])
    #expect(
      store.session.selectedSpace.tabs.filter { !$0.isPinned }.map(\.url.host) == [
        "favorite-b.example", "pinned-b.example",
      ])
    try store.session.validate()
  }

  @Test func nativeSplitMemberOutAfterDragPresentationExpires() async throws {
    let store = BrowserStore()
    let space = store.session.selectedSpaceID
    let first = store.session.open(URL(string: "https://one.example")!)!
    let second = store.session.open(URL(string: "https://two.example")!)!
    store.togglePin(first)
    store.togglePin(second)
    store.splitTabs(first, second)
    let transfer = store.beginTabDrag(second, spaceID: space, fromSplitPane: true)
    store.tabDrag = nil
    let mounted = OffscreenSidebarMount(store: store)
    defer { mounted.close() }
    try await mounted.settle()
    let footer = try #require(
      mounted.receivers.last { abs($0.bounds.height - 32) < 1 && $0.bounds.width > 100 })
    #expect(try await mounted.drop(transfer, on: footer))
    #expect(store.session.selectedSpace.splits.isEmpty)
    #expect(store.session.selectedSpace.tabs.first { $0.id == second }?.isPinned == false)
  }

  @Test(arguments: [false, true], [false, true])
  func nativeHeldDropCreatesFolderAndRefusesStackFavoriteDrop(
    existingFavorite: Bool, busyMainActor: Bool
  ) async throws {
    let store = BrowserStore()
    let space = store.session.selectedSpaceID
    if existingFavorite {
      _ = store.session.addFavorite(
        profileID: store.session.selectedSpace.profileID,
        originalURL: URL(string: "https://favorite.example")!, title: "Favorite")
    }
    let first = store.session.open(URL(string: "https://first.example")!)!
    let second = store.session.open(URL(string: "https://second.example")!)!
    store.togglePin(first)
    store.togglePin(second)
    store.tabDrag = TabDrag(tabID: second, fromSplitPane: false)
    let mounted = OffscreenSidebarMount(store: store)
    defer { mounted.close() }
    try await mounted.settle()
    let target = try #require(mounted.receivers.first { abs($0.bounds.height - 34) < 1 })
    // Synthetic dragging info has no pressed mouse button. Keep drag presentation alive
    // explicitly, as AppKit does throughout a real mouse or trackpad hold.
    let transfer = SidebarTransfer.tab(
      sessionID: store.dragSessionID, sourceSpaceID: space, tabID: second)
    #expect(
      try await mounted.drop(
        transfer, on: target, hold: .milliseconds(750), busyMainActor: busyMainActor))
    let folder = try #require(store.session.selectedSpace.folders.first)
    #expect(store.session.selectedSpace.tabs.allSatisfy { $0.folderID == folder.id })
    #expect(store.session.selectedSpace.splits.isEmpty)
    #expect(store.renameFolder(folder.id, in: space, name: "Projects"))
    store.splitTabs(first, second)
    let split = try #require(store.session.selectedSpace.splits.first)
    let stack = SidebarTransfer.split(
      sessionID: store.dragSessionID, sourceSpaceID: space, splitID: split.id)
    let folderPayload = SidebarTransfer.folder(
      sessionID: store.dragSessionID, sourceSpaceID: space, folderID: folder.id)
    for refused in [stack, folderPayload] {
      store.sidebarDrag = refused
      try await mounted.settle()
      let favoriteTarget = try #require(
        mounted.receivers.last { $0.convert($0.bounds, to: mounted.host).minY < 10 })
      let before = store.session
      _ = try await mounted.drop(refused, on: favoriteTarget)
      #expect(mounted.lastOperation.isEmpty)
      #expect(store.session == before)
      #expect(store.favoritesDropIsRefused)
    }
  }

  @Test func restartProbePhase() async throws {
    let environment = ProcessInfo.processInfo.environment
    guard let phase = environment["SHAAR_SIDEBAR_DND_PHASE"],
      let path = environment["SHAAR_SIDEBAR_DND_ROOT"]
    else { return }
    let root = URL(fileURLWithPath: path)
    let file = WorkspaceFile(
      url: root.appending(path: "workspace.json"),
      legacySessionURL: root.appending(path: "legacy.json"))
    let zoneFile = WorkspaceFile(
      url: root.appending(path: "zone-order-workspace.json"),
      legacySessionURL: root.appending(path: "zone-order-legacy.json"))
    if phase == "initial" {
      let store = BrowserStore()
      let space = store.session.selectedSpaceID
      let tabs = (0..<4).map { store.session.open(URL(string: "https://pane\($0).example")!)! }
      for tab in tabs { store.togglePin(tab) }
      let transfer = SidebarTransfer.tab(
        sessionID: store.dragSessionID, sourceSpaceID: space, tabID: tabs[3])
      let created = store.createFolderFromDrop(transfer, onto: tabs[2], name: "Projects")
      let folder = try #require(created)
      store.splitTabs(tabs[0], tabs[1])
      store.applySplitLayout(.rows)
      let split = try #require(store.session.selectedSpace.splits.first)
      store.setSplitWeights([0.3, 0.7], at: [], splitID: split.id)
      let stack = SidebarTransfer.split(
        sessionID: store.dragSessionID, sourceSpaceID: space, splitID: split.id)
      #expect(store.acceptSidebarDrop(stack, into: space, pinned: true, folderID: folder))
      #expect(!store.acceptFavoritesDrop(stack))
      #expect(store.acceptSidebarDrop(transfer, into: space, pinned: false))
      let empty = store.createFolder(name: "Empty", in: space)
      #expect(empty != nil)
      let temporary = store.createFolder(name: "Temporary", in: space)
      let removed = try #require(temporary)
      #expect(store.removeFolder(removed, in: space))
      let mounted = OffscreenSidebarMount(store: store)
      defer { mounted.close() }
      try await mounted.settle()
      try mounted.capture("initial.png", root: root)
      let draftMount = OffscreenSidebarMount(
        store: store, draft: SidebarFolderDraft(route: .create(spaceID: space, parentID: nil)))
      defer { draftMount.close() }
      try await draftMount.settle()
      try draftMount.capture("inline-folder.png", root: root)
      let favoriteTab = store.session.open(URL(string: "https://saved-favorite.example")!)!
      #expect(
        store.acceptFavoritesDrop(
          .tab(
            sessionID: store.dragSessionID, sourceSpaceID: space, tabID: favoriteTab)))
      var workspace = try BrowserWorkspace(session: store.session)
      let liveFile = WorkspaceFile(
        url: root.appending(path: "open-workspace.json"),
        legacySessionURL: root.appending(path: "legacy.json"))
      try liveFile.save(workspace)
      try workspace.removeWindow(workspace.windows[0].id)
      try file.save(workspace)

      let zoneStore = BrowserStore()
      let zoneSpace = zoneStore.session.selectedSpaceID
      let zoneFavoriteNames: [String] = ["favorite-a", "favorite-b"]
      let zoneFavorites = zoneFavoriteNames.compactMap { name in
        zoneStore.session.addFavorite(
          profileID: zoneStore.session.selectedSpace.profileID,
          originalURL: URL(string: "https://\(name).example")!, title: name)
      }
      let zoneToday = ["today-a", "today-b"].map {
        zoneStore.session.open(URL(string: "https://\($0).example")!)!
      }
      let zonePinned = ["pinned-a", "pinned-b"].map {
        zoneStore.session.open(URL(string: "https://\($0).example")!)!
      }
      for tab in zonePinned { zoneStore.togglePin(tab) }
      let zoneMount = OffscreenSidebarMount(store: zoneStore)
      defer { zoneMount.close() }
      try await zoneMount.settle()
      func zoneTransfer(_ tab: UUID) -> SidebarTransfer {
        .tab(sessionID: zoneStore.dragSessionID, sourceSpaceID: zoneSpace, tabID: tab)
      }
      func zoneFavoriteTransfer(_ favorite: UUID) -> SidebarTransfer {
        .favorite(
          ProfileFavoriteDrag(
            profileID: zoneStore.session.selectedSpace.profileID,
            dragSessionID: zoneStore.dragSessionID,
            favoriteID: favorite,
            favoriteIDs: zoneStore.profileFavorites.map(\.id)))
      }
      func zoneTarget(_ predicate: (NSView) -> Bool) throws -> NSView {
        let receiver = zoneMount.receivers.first(where: predicate)
        return try #require(receiver)
      }
      func favoriteTarget() throws -> NSView {
        try zoneTarget { $0.convert($0.bounds, to: zoneMount.host).minY < 10 }
      }
      func sectionTarget(pinned: Bool) throws -> NSView {
        try zoneTarget {
          abs($0.bounds.height - (pinned ? 8 : 32)) < 1 && $0.bounds.width > 100
        }
      }
      #expect(try await zoneMount.drop(zoneTransfer(zoneToday[0]), on: favoriteTarget()))
      try await zoneMount.settle()
      #expect(try await zoneMount.drop(zoneTransfer(zonePinned[0]), on: favoriteTarget()))
      try await zoneMount.settle()
      #expect(
        try await zoneMount.drop(
          zoneFavoriteTransfer(zoneFavorites[0]), on: sectionTarget(pinned: true)))
      try await zoneMount.settle()
      #expect(
        try await zoneMount.drop(
          zoneFavoriteTransfer(zoneFavorites[1]), on: sectionTarget(pinned: false)))
      try await zoneMount.settle()
      #expect(try await zoneMount.drop(zoneTransfer(zoneToday[1]), on: sectionTarget(pinned: true)))
      try await zoneMount.settle()
      #expect(
        try await zoneMount.drop(zoneTransfer(zonePinned[1]), on: sectionTarget(pinned: false)))
      #expect(
        zoneStore.profileFavorites.map(\.originalURL.host) == [
          "pinned-a.example", "today-a.example",
        ])
      #expect(
        zoneStore.session.selectedSpace.tabs.filter(\.isPinned).map(\.url.host) == [
          "favorite-a.example", "today-b.example",
        ])
      #expect(
        zoneStore.session.selectedSpace.tabs.filter { !$0.isPinned }.map(\.url.host) == [
          "favorite-b.example", "pinned-b.example",
        ])
      let zoneWorkspace = try BrowserWorkspace(session: zoneStore.session)
      try zoneFile.save(zoneWorkspace)
    } else {
      let liveFile = WorkspaceFile(
        url: root.appending(path: "open-workspace.json"),
        legacySessionURL: root.appending(path: "legacy.json"))
      let liveLoaded = try liveFile.load()
      let live = try #require(liveLoaded)
      let liveSession = try #require(live.windows.first?.session)
      #expect(
        liveSession.selectedSpace.tabs.filter { !$0.isPinned }.map(\.url.host) == ["pane3.example"])
      #expect(liveSession.selectedSpace.splits.first?.tabIDs.count == 2)
      #expect(liveSession.favorites.first?.originalURL.host == "saved-favorite.example")
      #expect(liveSession.selectedSpace.selectedFavoriteID == liveSession.favorites.first?.id)
      let loaded = try file.load()
      var workspace = try #require(loaded)
      #expect(workspace.windows.isEmpty)
      let opened = try workspace.addWindow()
      let session = try #require(workspace.window(opened)?.session)
      let split = try #require(session.selectedSpace.splits.first)
      #expect(split.tabIDs.count == 2)
      #expect(SplitLayoutPreset.matching(split.root) == .rows)
      if case .group(_, _, let weights) = split.root {
        #expect(weights == [0.3, 0.7])
      } else {
        Issue.record("Saved split was flattened")
      }
      #expect(
        session.selectedSpace.tabs.filter { split.tabIDs.contains($0.id) }.map(\.url.host) == [
          "pane0.example", "pane1.example",
        ])
      let folder = try #require(session.selectedSpace.folders.first { $0.name == "Projects" })
      #expect(
        session.selectedSpace.tabs.filter { split.tabIDs.contains($0.id) }.allSatisfy {
          $0.isPinned && $0.folderID == folder.id
        })
      #expect(session.selectedSpace.folders.contains { $0.name == "Empty" })
      #expect(!session.selectedSpace.folders.contains { $0.name == "Temporary" })
      try workspace.validate()
      let mounted = OffscreenSidebarMount(store: BrowserStore(session: session))
      defer { mounted.close() }
      try await mounted.settle()
      try mounted.capture("restart.png", root: root)

      let zoneLoaded = try zoneFile.load()
      let zoneWorkspace = try #require(zoneLoaded)
      let zoneWindow = try #require(zoneWorkspace.windows.first)
      let zoneSession = zoneWindow.session
      #expect(
        zoneSession.favorites.map(\.originalURL.host) == ["pinned-a.example", "today-a.example"])
      #expect(
        zoneSession.selectedSpace.tabs.filter(\.isPinned).map(\.url.host) == [
          "favorite-a.example", "today-b.example",
        ])
      #expect(
        zoneSession.selectedSpace.tabs.filter { !$0.isPinned }.map(\.url.host) == [
          "favorite-b.example", "pinned-b.example",
        ])
      try zoneSession.validate()
    }
    try JSONSerialization.data(
      withJSONObject: [
        "phase": phase, "passed": true, "visibleWindows": false, "physicalInput": false,
        "scope":
          "Native offscreen drop dispatch and separate-process workspace restoration; no physical mouse or trackpad input.",
      ], options: [.prettyPrinted, .sortedKeys]
    ).write(to: root.appending(path: "\(phase).json"), options: .atomic)
  }
}

extension SidebarDnDProbeTests {
  @Test(arguments: ["today", "pinned", "folder", "split"])
  func favoriteInsertionGapReflowsBeforeNativeDrop(source: String) async throws {
    let store = BrowserStore()
    let space = store.session.selectedSpaceID
    for index in 0..<4 {
      _ = store.session.addFavorite(
        profileID: store.session.selectedSpace.profileID,
        originalURL: URL(string: "https://favorite\(index).example")!)
    }
    let tab = store.session.open(URL(string: "https://incoming.example")!)!
    if source != "today" { store.togglePin(tab) }
    if source == "folder" {
      let folder = try #require(store.createFolder(name: "Projects", in: space))
      #expect(store.moveTab(tab, from: space, to: space, folderID: folder))
    }
    if source == "split" {
      let other = store.session.open(URL(string: "https://other.example")!)!
      store.togglePin(other)
      store.splitTabs(other, tab)
    }
    let item = SidebarTransfer.tab(
      sessionID: store.dragSessionID, sourceSpaceID: space, tabID: tab)
    store.sidebarDrag = item
    let mounted = OffscreenSidebarMount(store: store)
    defer { mounted.close() }
    try await mounted.settle()
    let receiver = try #require(
      mounted.receivers.last {
        $0.convert($0.bounds, to: mounted.host).minY < 10
      })
    let originalIDs = store.profileFavorites.map(\.id)
    let before = store.session
    let accepted = try await mounted.drop(
      item, on: receiver, hold: .milliseconds(200), point: CGPoint(x: 1, y: 10),
      duringHover: {
        #expect(store.session == before)
        #expect(mounted.measurements.grid.ids == [nil] + originalIDs.map(Optional.some))
        #expect(FavoritesGridLayout.rows(for: mounted.measurements.grid.ids.count) == [3, 2])
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
          .appending(path: "build/Verification/sidebar-dnd")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try mounted.capture("insertion-\(source).png", root: root)
      })
    #expect(accepted)
    #expect(store.profileFavorites.count == 5)
    #expect(
      store.session.favoritePages.first { $0.favoriteID == store.profileFavorites.first?.id }?.tab
        .id == tab)
    #expect(store.session.selectedSpace.splits.isEmpty)
    try store.session.validate()
  }

  @Test(arguments: [false, true])
  func nativeReorderAtCapacityAndThirteenthRefusal(rtl: Bool) async throws {
    let store = BrowserStore()
    for index in 0..<12 {
      _ = store.session.addFavorite(
        profileID: store.session.selectedSpace.profileID,
        originalURL: URL(string: "https://favorite\(index).example")!)
    }
    let ids = store.profileFavorites.map(\.id)
    let item = SidebarTransfer.favorite(
      ProfileFavoriteDrag(
        profileID: store.session.selectedSpace.profileID, dragSessionID: store.dragSessionID,
        favoriteID: ids.last!, favoriteIDs: ids))
    store.sidebarDrag = item
    let mounted = OffscreenSidebarMount(store: store, rtl: rtl)
    defer { mounted.close() }
    try await mounted.settle()
    let receiver = try #require(
      mounted.receivers.last {
        $0.convert($0.bounds, to: mounted.host).minY < 10
      })
    let accepted = try await mounted.drop(
      item, on: receiver, hold: .milliseconds(200),
      point: CGPoint(x: rtl ? receiver.bounds.maxX - 1 : 1, y: 10),
      duringHover: {
        #expect(mounted.measurements.grid.ids == [nil] + ids.dropLast().map(Optional.some))
      })
    #expect(accepted)
    #expect(store.profileFavorites.map(\.id) == [ids.last!] + ids.dropLast())
    let tab = store.session.open(URL(string: "https://thirteenth.example")!)!
    let extra = SidebarTransfer.tab(
      sessionID: store.dragSessionID, sourceSpaceID: store.session.selectedSpaceID, tabID: tab)
    store.sidebarDrag = extra
    try await mounted.settle()
    let target = try #require(
      mounted.receivers.last {
        $0.convert($0.bounds, to: mounted.host).minY < 10
      })
    let before = store.session
    let refused = try await mounted.drop(
      extra, on: target, hold: .milliseconds(200),
      duringHover: {
        #expect(
          mounted.measurements.grid.refusal
            == "Favorites are full (12). Remove one to add another.")
        #expect(mounted.measurements.grid.ids.count == 12)
        #expect(!mounted.measurements.grid.ids.contains(nil))
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
          .appending(path: "build/Verification/sidebar-dnd")
        try mounted.capture("thirteenth-refused.png", root: root)
      })
    #expect(!refused)
    #expect(mounted.lastOperation.isEmpty)
    #expect(store.session == before)
  }

  @Test(arguments: [false, true], [1, 5])
  func nativeFavoriteDragOutReflows(pinned: Bool, favoriteCount: Int) async throws {
    let store = BrowserStore()
    for index in 0..<favoriteCount {
      _ = store.session.addFavorite(
        profileID: store.session.selectedSpace.profileID,
        originalURL: URL(string: "https://favorite\(index).example")!)
    }
    let favorite = store.profileFavorites[0].id
    let pageID = try #require(store.session.favoritePage(for: favorite)?.tab.id)
    let item = SidebarTransfer.favorite(
      ProfileFavoriteDrag(
        profileID: store.session.selectedSpace.profileID, dragSessionID: store.dragSessionID,
        favoriteID: favorite, favoriteIDs: store.profileFavorites.map(\.id)))
    store.sidebarDrag = item
    let mounted = OffscreenSidebarMount(store: store)
    defer { mounted.close() }
    try await mounted.settle()
    let grid = try #require(
      mounted.receivers.last {
        $0.convert($0.bounds, to: mounted.host).minY < 10
      })
    let info = try OffscreenSidebarDrag(window: mounted.window, item: item)
    info.location = grid.convert(CGPoint(x: 1, y: 10), to: nil)
    _ = grid.draggingEntered(info)
    _ = grid.draggingUpdated(info)
    grid.draggingExited(info)
    try await mounted.settle()
    #expect(mounted.measurements.grid.ids.count == favoriteCount - 1)
    #expect(!mounted.measurements.grid.ids.contains(favorite))
    // The empty grid remains a usable return target while its last tile is dragged out.
    if favoriteCount == 1 { #expect(grid.bounds.height >= 40) }
    let target = try #require(
      mounted.receivers.first {
        abs($0.bounds.height - (pinned ? 8 : 32)) < 1 && $0.bounds.width > 100
      })
    #expect(try await mounted.drop(item, on: target))
    #expect(store.profileFavorites.count == favoriteCount - 1)
    #expect(store.session.selectedSpace.tabs.first { $0.id == pageID }?.isPinned == pinned)
    try store.session.validate()
  }
}

extension SidebarDnDProbeTests {
  @Test(arguments: [false, true], [false, true])
  func nativeGapFollowsPointerAndCancellationRestoresGrid(rtl: Bool, reduced: Bool) async throws {
    let store = BrowserStore()
    for index in 0..<4 {
      _ = store.session.addFavorite(
        profileID: store.session.selectedSpace.profileID,
        originalURL: URL(string: "https://favorite\(index).example")!)
    }
    let tab = store.session.open(URL(string: "https://incoming.example")!)!
    let item = SidebarTransfer.tab(
      sessionID: store.dragSessionID, sourceSpaceID: store.session.selectedSpaceID, tabID: tab)
    store.sidebarDrag = item
    let mounted = OffscreenSidebarMount(store: store, rtl: rtl, reduced: reduced)
    defer { mounted.close() }
    try await mounted.settle()
    let receiver = try #require(
      mounted.receivers.last {
        $0.convert($0.bounds, to: mounted.host).minY < 10
      })
    let ids = store.profileFavorites.map(\.id).map(Optional.some)
    let before = store.session
    let info = try OffscreenSidebarDrag(window: mounted.window, item: item)
    info.location = receiver.convert(CGPoint(x: rtl ? receiver.bounds.maxX - 1 : 1, y: 10), to: nil)
    #expect(!receiver.draggingEntered(info).isEmpty)
    _ = receiver.draggingUpdated(info)
    try await mounted.settle()
    #expect(mounted.measurements.grid.ids == [nil] + ids)
    let slots = FavoritesGridLayout.frames(
      count: 5, width: receiver.bounds.width, isRightToLeft: rtl)
    let last = try #require(slots.last)
    info.location = receiver.convert(CGPoint(x: last.midX, y: last.midY), to: nil)
    for _ in 0..<3 {
      _ = receiver.draggingUpdated(info)
      try await mounted.settle()
      #expect(mounted.measurements.grid.ids == ids + [nil])
    }
    receiver.draggingExited(info)
    store.sidebarDrag = nil
    try await mounted.settle()
    #expect(mounted.measurements.grid.ids == ids)
    #expect(store.session == before)
  }

  @Test func tabRowEdgeHoverMatchesReorderDropWithoutSplitOrFolder() async throws {
    let store = BrowserStore()
    let space = store.session.selectedSpaceID
    let tabs = ["first", "second", "third"].map {
      store.session.open(URL(string: "https://\($0).example")!)!
    }
    let mounted = OffscreenSidebarMount(store: store, reduced: true)
    defer { mounted.close() }
    try await mounted.settle()

    func firstRowReceiver() throws -> NSView {
      let receiver = mounted.receivers
        .filter { abs($0.bounds.height - 34) < 1 }
        .min {
          $0.convert($0.bounds, to: mounted.host).minY
            < $1.convert($1.bounds, to: mounted.host).minY
        }
      return try #require(receiver)
    }

    // Holding over the top edge (4pt below the edge) shows the reorder line, not "Split with",
    // and releasing reorders without creating a split.
    let topItem = store.beginTabDrag(tabs[2], spaceID: space, fromSplitPane: false)
    try await mounted.settle()
    let firstRow = try firstRowReceiver()
    let topDropped = try await mounted.drop(
      topItem, on: firstRow, hold: .milliseconds(150),
      point: CGPoint(x: firstRow.bounds.midX, y: 4),
      duringHover: {
        try await mounted.settle()
        let painted = try await mounted.renderedText()
        #expect(!painted.contains("Split with"), "top edge must not show Split with: \(painted)")
      })
    #expect(topDropped)
    #expect(store.session.selectedSpace.tabs.map(\.id) == [tabs[2], tabs[0], tabs[1]])
    #expect(store.session.selectedSpace.splits.isEmpty)

    // Holding over the bottom edge (30pt) also reorders without showing "Split with".
    let bottomItem = store.beginTabDrag(tabs[1], spaceID: space, fromSplitPane: false)
    try await mounted.settle()
    let topRowAfterMove = try firstRowReceiver()
    let bottomDropped = try await mounted.drop(
      bottomItem, on: topRowAfterMove, hold: .milliseconds(150),
      point: CGPoint(x: topRowAfterMove.bounds.midX, y: 30),
      duringHover: {
        try await mounted.settle()
        let painted = try await mounted.renderedText()
        #expect(
          !painted.contains("Split with"), "bottom edge must not show Split with: \(painted)")
      })
    #expect(bottomDropped)
    #expect(store.session.selectedSpace.tabs.map(\.id) == [tabs[2], tabs[1], tabs[0]])
    #expect(store.session.selectedSpace.splits.isEmpty)

    // Holding over the middle band (17pt) shows "Split with" and creates a split on drop.
    let splitItem = store.beginTabDrag(tabs[0], spaceID: space, fromSplitPane: false)
    try await mounted.settle()
    let splitTarget = try firstRowReceiver()
    let splitDropped = try await mounted.drop(
      splitItem, on: splitTarget, hold: .milliseconds(150),
      point: CGPoint(x: splitTarget.bounds.midX, y: 17),
      duringHover: {
        try await mounted.settle()
        let painted = try await mounted.renderedText()
        #expect(painted.contains("Split with"), "middle band must show Split with: \(painted)")
      })
    #expect(splitDropped)
    #expect(store.session.selectedSpace.splits.count == 1)
    #expect(store.session.selectedSpace.splits[0].tabIDs == [tabs[2], tabs[0]])
  }

  @Test func pinnedTabEdgeHoldDoesNotTriggerFolderCreation() async throws {
    let store = BrowserStore()
    let space = store.session.selectedSpaceID
    let first = store.session.open(URL(string: "https://first.example")!)!
    let second = store.session.open(URL(string: "https://second.example")!)!
    store.togglePin(first)
    store.togglePin(second)
    store.tabDrag = TabDrag(tabID: second, fromSplitPane: false)
    let mounted = OffscreenSidebarMount(store: store, reduced: true)
    defer { mounted.close() }
    try await mounted.settle()

    let target = try #require(
      mounted.receivers
        .filter { abs($0.bounds.height - 34) < 1 }
        .min {
          $0.convert($0.bounds, to: mounted.host).minY
            < $1.convert($1.bounds, to: mounted.host).minY
        })
    let transfer = SidebarTransfer.tab(
      sessionID: store.dragSessionID, sourceSpaceID: space, tabID: second)
    let pinnedDropped = try await mounted.drop(
      transfer, on: target, hold: .milliseconds(750),
      point: CGPoint(x: target.bounds.midX, y: 4),
      duringHover: {
        try await mounted.settle()
        let painted = try await mounted.renderedText()
        #expect(!painted.contains("Split with"), "top edge must not show Split with: \(painted)")
        #expect(
          !painted.contains("Create folder"),
          "top edge must not trigger folder creation: \(painted)")
      })
    #expect(pinnedDropped)
    #expect(store.session.selectedSpace.folders.isEmpty)
    #expect(store.session.selectedSpace.splits.isEmpty)
    #expect(store.session.selectedSpace.tabs.map(\.id) == [second, first])
  }

  @Test func fileURLDropOnTabRowCopiesAndOpensWithoutSplitHover() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "dropped.html")
    try Data("<h1>Dropped</h1>".utf8).write(to: file)
    let expectedURL = file.resolvingSymlinksInPath().standardizedFileURL

    let store = BrowserStore()
    let existing = store.session.open(URL(string: "https://existing.example")!)!
    store.togglePin(existing)
    let mounted = OffscreenSidebarMount(store: store, reduced: true)
    defer { mounted.close() }
    try await mounted.settle()

    let target = try #require(
      mounted.receivers
        .filter { abs($0.bounds.height - 34) < 1 }
        .min {
          $0.convert($0.bounds, to: mounted.host).minY
            < $1.convert($1.bounds, to: mounted.host).minY
        })

    let info = OffscreenSidebarDrag(window: mounted.window, fileURL: file)
    info.location = target.convert(CGPoint(x: target.bounds.midX, y: 17), to: nil)
    let entered = target.draggingEntered(info)
    let updated = target.draggingUpdated(info)
    try await Task.sleep(for: .milliseconds(750))
    try await mounted.settle()
    let painted = try await mounted.renderedText()
    #expect(!entered.isEmpty && !entered.contains(.move))
    #expect(updated == .copy)
    #expect(!painted.contains("Split with"), "file drop must not show Split with: \(painted)")
    #expect(
      !painted.contains("Create folder"),
      "file drop must not trigger folder creation: \(painted)")

    let prepared = target.prepareForDragOperation(info)
    let performed = prepared && target.performDragOperation(info)
    try await Task.sleep(for: .milliseconds(250))
    target.draggingExited(info)
    #expect(performed)
    #expect(store.session.selectedSpace.folders.isEmpty)
    #expect(store.session.selectedSpace.splits.isEmpty)
    #expect(store.session.selectedSpace.tabs.count == 2)
    #expect(store.session.selectedSpace.tabs.contains { $0.id == existing })
    #expect(store.session.selectedSpace.tabs.contains { $0.url == expectedURL })
  }

  @Test func switchingSpacesClearsTabRowDropIndicator() async throws {
    let store = BrowserStore()
    let initialSpace = store.session.selectedSpaceID
    let otherSpace = try #require(store.session.spaces.first { $0.id != initialSpace })
    _ = store.session.open(URL(string: "https://first.example")!)
    let openedSecond = store.session.open(URL(string: "https://second.example")!)
    let second = try #require(openedSecond)
    let mounted = OffscreenSidebarMount(store: store, reduced: true)
    defer { mounted.close() }
    try await mounted.settle()

    let target = try #require(
      mounted.receivers
        .filter { abs($0.bounds.height - 34) < 1 }
        .min {
          $0.convert($0.bounds, to: mounted.host).minY
            < $1.convert($1.bounds, to: mounted.host).minY
        })

    let transfer = store.beginTabDrag(second, spaceID: initialSpace, fromSplitPane: false)
    let info = try OffscreenSidebarDrag(window: mounted.window, item: transfer)
    info.location = target.convert(CGPoint(x: target.bounds.midX, y: 17), to: nil)
    #expect(!target.draggingEntered(info).isEmpty)
    _ = target.draggingUpdated(info)
    try await mounted.settle()
    let hovered = try await mounted.renderedText()
    #expect(hovered.contains("Split with"), "hover must show Split with before switching spaces")

    store.perform(.space(otherSpace.id))
    try await mounted.settle()
    store.perform(.space(initialSpace))
    try await mounted.settle()
    let afterSwitch = try await mounted.renderedText()
    #expect(
      !afterSwitch.contains("Split with"),
      "switching spaces must clear stuck Split with indicator: \(afterSwitch)")
    target.draggingExited(info)
  }
}
