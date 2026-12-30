// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Testing

@testable import ArcusisBrowser

private final class MenuPageRuntime: ARCChromiumRuntime {
  nonisolated(unsafe) var page: NSView?
  nonisolated(unsafe) var owner: String?
  @MainActor var resourceReply: ((String) -> [String: Any])?
  override func endDeveloperSession(forTabID tabID: String, profileID: String, windowID: String) {}
  @MainActor override func inspectorCall(
    _ method: String, params: [AnyHashable: Any], tabID: String, profileID: String,
    windowID: String, completion: @escaping @MainActor @Sendable ([String: Any]?, Error?) -> Void
  ) {
    completion(resourceReply?(method) ?? [:], nil)
  }
  override func view(forTabID tabID: String) -> NSView? { page }
  override func windowID(forTabID tabID: String) -> String? { "menu-window" }
  override func profileID(forTabID tabID: String) -> String? { owner }
  override func view(forPrivateTabID tabID: String, windowID: String, contextID: String) -> NSView?
  {
    guard tabID == owner, windowID == "private-window", contextID == "private-context" else {
      return nil
    }
    return page
  }
  override func openPrivateTabID(
    _ tabID: String, windowID: String, contextID: String, url: String
  ) throws {}
  override func selectPrivateTabID(_ tabID: String, windowID: String, contextID: String) -> Bool {
    true
  }
}

@MainActor
struct NativePageContextMenuTests {
  @Test func onlyDocumentReplacementReleasesPendingActivation() throws {
    let store = BrowserStore(sessionFile: nil)
    store.perform(.open(URL(string: "https://example.org/video")!))
    let departing = try #require(store.session.selectedPage?.tab.id)
    store.perform(.open(URL(string: "https://example.org/next")!))
    let profile = store.session.selectedSpace.profileID.uuidString
    let runtime = MenuPageRuntime()
    runtime.owner = profile
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "menu-window",
      store: store, presentsNativePanels: false)
    defer {
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
    }
    engine.liveTabs.insert(departing)
    #expect(engine.events.router.bindTab(departing.uuidString, windowID: engine.windowID))
    let commit = try #require(runtime.onDocumentCommitted)
    let gate = engine.pictureInPictureEnterGate
    gate.startSwitch(target: store.visiblePageIDs)
    _ = gate.begin(for: departing)
    var activations = 0
    #expect(gate.deferActivationIfRequested(timeout: 10) { activations += 1 })
    commit(departing.uuidString, profile, true)
    #expect(activations == 0)
    commit(departing.uuidString, profile, false)
    #expect(activations == 1)
  }

  @Test func onlyDocumentReplacementInvalidatesMenuAndPendingImage() async throws {
    let store = BrowserStore(sessionFile: nil)
    let url = URL(string: "https://example.org/story")!
    let image = URL(string: "https://example.org/photo.png")!
    store.perform(.open(url))
    let tab = try #require(store.session.selectedPage?.tab.id)
    let profile = store.session.selectedSpace.profileID.uuidString
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let runtime = MenuPageRuntime()
    let view = NSView()
    runtime.page = view
    runtime.owner = profile
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "menu-window",
      store: store, presentsNativePanels: false)
    defer {
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
    }
    engine.liveTabs.insert(tab)
    #expect(engine.events.router.bindTab(tab.uuidString, windowID: engine.windowID))
    runtime.onTabChanged?(tab.uuidString, url.absoluteString, "Story", false, false, false)
    let commit = try #require(runtime.onDocumentCommitted)
    commit(tab.uuidString, profile, false)
    let click = try #require(
      PageContextActions(engine: engine, tabID: tab, source: view, pasteboard: board))
    let menu = NSMenu()
    let hit = try #require(
      PageContextHit(value: ["page": url.absoluteString, "selection": "old"], page: url))
    click.append(hit, to: menu)
    let item = try #require(menu.item(withTitle: ShellL10n.string("Copy as Plain Text")))

    commit(tab.uuidString, profile, true)
    runtime.onTabChanged?(tab.uuidString, url.absoluteString, "Updated", false, true, false)
    #expect(click.isCurrent)

    var receivedImage = false
    runtime.resourceReply = { method in
      switch method {
      case "Page.getResourceTree":
        let tree: [String: Any] = [
          "frame": ["id": "main", "url": url.absoluteString],
          "resources": [["url": image.absoluteString, "type": "Image"]],
        ]
        return ["frameTree": tree]
      case "Page.getResourceContent":
        receivedImage = true
        commit(tab.uuidString, profile, false)
        return [
          "base64Encoded": true,
          "content":
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=",
        ]
      default: return [:]
      }
    }
    let revision = board.changeCount
    await click.exportImage(image, action: .copy, clipboardCount: revision)
    #expect(receivedImage)
    #expect(!click.isCurrent)
    _ = (item.target as? NSObject)?.perform(item.action, with: item)
    #expect(board.changeCount == revision)
    let replacement = try #require(
      PageContextActions(engine: engine, tabID: tab, source: view, pasteboard: board))
    #expect(replacement.isCurrent)
  }

  @Test func nativeMenuAppendsOnlyAdvancedCommandsAndRejectsForeignOrStalePages() throws {
    let store = BrowserStore(sessionFile: nil)
    store.perform(.open(URL(string: "https://example.org/other")!))
    let other = try #require(store.session.selectedPage?.tab.id)
    let url = try #require(URL(string: "https://example.org/story?utm_medium=ad&id=7"))
    store.perform(.open(url))
    let tab = try #require(store.session.selectedPage?.tab.id)
    store.splitTabs(other, tab)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let runtime = MenuPageRuntime()
    let view = NSView()
    let renderer = NSView()
    view.addSubview(renderer)
    runtime.page = view
    runtime.owner = store.session.selectedSpace.profileID.uuidString
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "menu-window",
      store: store, presentsNativePanels: false)
    defer {
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
    }
    engine.liveTabs.formUnion([other, tab])
    #expect(engine.events.router.bindTab(tab.uuidString, windowID: engine.windowID))
    runtime.onTabChanged?(tab.uuidString, url.absoluteString, "Story", false, false, false)
    let container = ChromiumPageContainerView()
    #if !SHAAR_APPSTORE
      container.contextMenuActions = ChromiumPage.contextMenuActions(
        engine: engine, tabID: tab, pasteboard: board,
        zermReadAloud: ZermReadAloudService(locateApp: { _ in nil }))
    #else
      container.contextMenuActions = ChromiumPage.contextMenuActions(
        engine: engine, tabID: tab, pasteboard: board)
    #endif
    _ = container.select(view, tabID: tab, liveTabs: [tab])
    defer { container.dismantle() }
    let marker = try #require(NSProtocolFromString("NSObject"))
    let nativeLookup: (String) -> Protocol? = { $0 == "ShaarPageMenuExtension" ? marker : nil }
    let legacyLookup: (String) -> Protocol? = { _ in nil }
    #expect(!container.usesFallbackMenu(for: view, lookup: nativeLookup))
    #expect(container.usesFallbackMenu(for: view, lookup: legacyLookup))
    let selector = NSSelectorFromString("shaarExtendPageMenu:fromView:withContext:")
    #expect(container.responds(to: selector))
    let menu = NSMenu()
    let original = menu.addItem(withTitle: "Chromium", action: nil, keyEquivalent: "")
    var payload: [String: Any] = [
      "page": url.absoluteString, "editable": true, "selection": "menu [text]",
      "link": "https://example.org/link?utm_medium=ad&id=2", "label": "Page",
      "image": "https://example.org/picture.png",
    ]
    container.extendPageMenu(menu, from: renderer, context: payload)
    #expect(!container.usesFallbackMenu(for: view, lookup: nativeLookup))
    #expect(container.usesFallbackMenu(for: view, lookup: legacyLookup))
    payload["editable"] = false
    container.extendPageMenu(menu, from: NSView(), context: payload)
    var stale = payload
    stale["page"] = "https://example.org/old"
    container.extendPageMenu(menu, from: renderer, context: stale)
    runtime.page = NSView()
    container.extendPageMenu(menu, from: renderer, context: payload)
    #expect(menu.items.count == 1)
    #expect(store.session.selectedPage?.tab.id == other)
    runtime.page = view
    container.extendPageMenu(menu, from: renderer, context: payload)
    #expect(!container.usesFallbackMenu(for: view, lookup: legacyLookup))
    #expect(container.usesFallbackMenu(for: NSView(), lookup: legacyLookup))
    #expect(store.session.selectedPage?.tab.id == tab)
    #expect(menu.items.first === original)
    #expect(menu.items.last?.isSeparatorItem == false)
    let names = menu.items.dropFirst().filter { !$0.isSeparatorItem }.map(\.title)
    #expect(
      names
        == [
          "Copy as Plain Text", "Copy as Markdown", "Copy Quote with Source",
          "Copy Clean Link", "Copy Link as Markdown", "Download Image",
        ].map(ShellL10n.string))
    let item = try #require(menu.item(withTitle: ShellL10n.string("Copy as Markdown")))
    _ = (item.target as? NSObject)?.perform(item.action, with: item)
    #expect(board.string(forType: .string) == #"menu \[text\]"#)
    let background = NSMenu()
    let pagePayload: [String: Any] = ["page": url.absoluteString, "editable": false]
    container.extendPageMenu(background, from: renderer, context: pagePayload)
    container.extendPageMenu(background, from: renderer, context: pagePayload)
    #expect(background.items.map(\.title) == [ShellL10n.string("Copy URL")])
    let copyURL = try #require(background.items.first)
    _ = (copyURL.target as? NSObject)?.perform(copyURL.action, with: copyURL)
    #expect(board.string(forType: .string) == "https://example.org/story?id=7")
    #expect(store.toast == ShellL10n.string("Copied URL"))
    let revision = board.changeCount
    runtime.owner = UUID().uuidString
    _ = (item.target as? NSObject)?.perform(item.action, with: item)
    _ = (copyURL.target as? NSObject)?.perform(copyURL.action, with: copyURL)
    #expect(board.changeCount == revision)
  }

  @Test func privateSplitClickRequiresOwnedPageAndCannotReclaimFocusAfterDelay() async throws {
    let first = UUID()
    let store = BrowserStore(
      privateSession: try .privateWindow(sourceProfileID: UUID(), firstTabID: first))
    let runtime = MenuPageRuntime()
    let session = PrivatePageSession(
      runtime: runtime, contextID: "private-context", windowID: "private-window",
      firstTabID: first, store: store)
    defer { session.stopSleepingTabWatch() }
    let url = URL(string: "https://example.org/second")!
    store.perform(.open(url))
    let second = try #require(store.session.selectedPage?.tab.id)
    let page = NSView()
    runtime.owner = second.uuidString
    runtime.page = page
    session.tabChanged(
      second, url: url.absoluteString, title: "Second", loading: false, back: false, forward: false)
    store.splitTabs(first, second)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    @MainActor func context(_ source: NSView) -> PageContextActions? {
      PageContextActions(session: session, tabID: second, source: source, pasteboard: board)
    }
    #expect(context(NSView()) == nil)
    store.showAddressEditor()
    #expect(context(page) == nil)
    store.dismissCommand()
    #expect(store.session.selectedPage?.tab.id == first)
    let previous = try #require(context(page))
    session.documentCommitted(second, sameDocument: true)
    #expect(previous.isCurrent)
    session.documentCommitted(second, sameDocument: false)
    session.tabChanged(
      second, url: url.absoluteString, title: "Reload", loading: false, back: false, forward: false)
    #expect(!previous.isCurrent)
    let click = try #require(context(page))
    #expect(click.isCurrent)
    #expect(store.session.selectedPage?.tab.id == second)
    store.focusSplitTab(first)
    let show = await click.populate(NSMenu(), x: 0.5, y: 0.5)
    #expect(!show)
    #expect(store.session.selectedPage?.tab.id == first)
    store.session.unsplitTab(second, in: store.session.selectedSpaceID)
    #expect(context(page) == nil)
    #expect(store.session.selectedPage?.tab.id == first)
  }
}
