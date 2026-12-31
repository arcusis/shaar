// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import BrowserCore
  import ChromiumBridge
  import Foundation
  import Testing
  import os

  @testable import ArcusisBrowser

  private final class ZermMenuTestRuntime: ARCChromiumRuntime {
    nonisolated(unsafe) var page: NSView?
    nonisolated(unsafe) var owner: String?
    override func endDeveloperSession(forTabID tabID: String, profileID: String, windowID: String) {
    }
    override func view(forTabID tabID: String) -> NSView? { page }
    override func windowID(forTabID tabID: String) -> String? { "zerm-menu-window" }
    override func profileID(forTabID tabID: String) -> String? { owner }
    override func view(forPrivateTabID tabID: String, windowID: String, contextID: String)
      -> NSView?
    {
      guard tabID == owner, windowID == "zerm-private-window", contextID == "zerm-private-context"
      else { return nil }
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
  struct ZermReadAloudMenuTests {
    private func makeFakeZermBundle(services: [[String: Any]]?) throws -> URL {
      let root = FileManager.default.temporaryDirectory.appending(
        path: "zerm-bundle-\(UUID().uuidString)", directoryHint: .isDirectory)
      let contents = root.appending(path: "Zerm.app/Contents", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
      var plist: [String: Any] = [
        "CFBundleIdentifier": ZermReadAloudService.bundleIdentifier,
        "CFBundleName": "Zerm",
      ]
      if let services { plist["NSServices"] = services }
      let data = try PropertyListSerialization.data(
        fromPropertyList: plist, format: .xml, options: 0)
      try data.write(to: contents.appending(path: "Info.plist"))
      return root.appending(path: "Zerm.app", directoryHint: .isDirectory)
    }

    private func validZermServices() -> [[String: Any]] {
      [
        [
          "NSMenuItem": ["default": ZermReadAloudService.serviceName],
          "NSMessage": "readAloud",
          "NSPortName": "Zerm",
          "NSSendTypes": ["NSStringPboardType"],
        ]
      ]
    }

    private func makeRegularPage(
      url: URL, zerm: ZermReadAloudService
    ) throws -> (BrowserStore, BrowserEngine, PageContextActions, NSPasteboard) {
      let store = BrowserStore(sessionFile: nil)
      store.perform(.open(url))
      let tab = try #require(store.session.selectedPage?.tab.id)
      let profile = store.session.selectedSpace.profileID.uuidString
      let runtime = ZermMenuTestRuntime()
      let view = NSView()
      runtime.page = view
      runtime.owner = profile
      let engine = try BrowserEngine(
        events: BrowserRuntimeEvents(runtime: runtime), windowID: "zerm-menu-window",
        store: store, presentsNativePanels: false)
      engine.liveTabs.insert(tab)
      #expect(engine.events.router.bindTab(tab.uuidString, windowID: engine.windowID))
      runtime.onTabChanged?(tab.uuidString, url.absoluteString, "Page", false, false, false)
      runtime.onDocumentCommitted?(tab.uuidString, profile, false)
      let board = NSPasteboard.withUniqueName()
      let actions = try #require(
        PageContextActions(
          engine: engine, tabID: tab, source: view, pasteboard: board, zermReadAloud: zerm))
      return (store, engine, actions, board)
    }

    @Test func bundleServiceDetectionChecksInfoPlistNSServices() throws {
      let validApp = try makeFakeZermBundle(services: validZermServices())
      defer { try? FileManager.default.removeItem(at: validApp.deletingLastPathComponent()) }
      #expect(
        ZermReadAloudService.bundleDeclaresService(
          at: validApp, named: ZermReadAloudService.serviceName))

      let oldAppNoServices = try makeFakeZermBundle(services: nil)
      defer {
        try? FileManager.default.removeItem(at: oldAppNoServices.deletingLastPathComponent())
      }
      #expect(
        !ZermReadAloudService.bundleDeclaresService(
          at: oldAppNoServices, named: ZermReadAloudService.serviceName))

      let wrongServiceApp = try makeFakeZermBundle(services: [
        ["NSMenuItem": ["default": "Some Other Service"]]
      ])
      defer { try? FileManager.default.removeItem(at: wrongServiceApp.deletingLastPathComponent()) }
      #expect(
        !ZermReadAloudService.bundleDeclaresService(
          at: wrongServiceApp, named: ZermReadAloudService.serviceName))
    }

    @Test func regularWindowLaunchesBackgroundIfNeededUsesUniquePasteboardAndMatchesNeighborStyle()
      async throws
    {
      let appURL = try makeFakeZermBundle(services: validZermServices())
      defer { try? FileManager.default.removeItem(at: appURL.deletingLastPathComponent()) }

      var launchedURL: URL?
      var invokedService: String?
      var invokedText: String?
      var invokedPasteboardName: NSPasteboard.Name?
      let service = ZermReadAloudService(
        locateApp: { $0 == ZermReadAloudService.bundleIdentifier ? appURL : nil },
        isAppRunning: { _ in false },
        launchInBackground: { url in
          await MainActor.run { launchedURL = url }
          return true
        },
        performService: { name, pasteboard in
          invokedService = name
          invokedText = pasteboard.string(forType: .string)
          invokedPasteboardName = pasteboard.name
          return true
        })

      let url = URL(string: "https://example.org/article")!
      let (store, engine, actions, board) = try makeRegularPage(url: url, zerm: service)
      defer {
        board.releaseGlobally()
        engine.suspensionTask?.cancel()
        engine.memoryPressureSource?.cancel()
      }

      let generalBeforeCount = NSPasteboard.general.changeCount
      let generalBeforeText = NSPasteboard.general.string(forType: .string)

      let menu = NSMenu()
      let hit = try #require(
        PageContextHit(value: ["page": url.absoluteString, "selection": "Hello world"], page: url))
      actions.append(hit, to: menu)

      let copyNeighbor = try #require(
        menu.item(withTitle: ShellL10n.string("Copy Quote with Source")))
      let item = try #require(menu.item(withTitle: ShellL10n.string("Read Aloud with Zerm")))
      #expect(item.image === copyNeighbor.image)

      _ = (item.target as? NSObject)?.perform(item.action, with: item)
      for _ in 0..<40 where invokedService == nil {
        try? await Task.sleep(for: .milliseconds(5))
      }

      #expect(launchedURL == appURL)
      #expect(invokedService == ZermReadAloudService.serviceName)
      #expect(invokedText == "Hello world")
      #expect(invokedPasteboardName != nil)
      #expect(invokedPasteboardName != .general)
      #expect(store.toast == nil)
      #expect(NSPasteboard.general.changeCount == generalBeforeCount)
      #expect(NSPasteboard.general.string(forType: .string) == generalBeforeText)
    }

    @Test func failureShowsShortNoticeAndPreservesGeneralClipboard() async throws {
      let appURL = try makeFakeZermBundle(services: validZermServices())
      defer { try? FileManager.default.removeItem(at: appURL.deletingLastPathComponent()) }

      let service = ZermReadAloudService(
        locateApp: { _ in appURL },
        isAppRunning: { _ in true },
        performService: { _, _ in false })

      let url = URL(string: "https://example.org/fail")!
      let (store, engine, actions, board) = try makeRegularPage(url: url, zerm: service)
      defer {
        board.releaseGlobally()
        engine.suspensionTask?.cancel()
        engine.memoryPressureSource?.cancel()
      }

      let generalBeforeCount = NSPasteboard.general.changeCount
      let menu = NSMenu()
      let hit = try #require(
        PageContextHit(value: ["page": url.absoluteString, "selection": "Try me"], page: url))
      actions.append(hit, to: menu)

      let item = try #require(menu.item(withTitle: ShellL10n.string("Read Aloud with Zerm")))
      _ = (item.target as? NSObject)?.perform(item.action, with: item)
      for _ in 0..<40 where store.toast == nil {
        try? await Task.sleep(for: .milliseconds(5))
      }

      #expect(store.toast == ShellL10n.string("Could not read aloud with Zerm"))
      #expect(NSPasteboard.general.changeCount == generalBeforeCount)
    }

    @Test func hebrewSelectionPassesLosslesslyToUniquePasteboard() async throws {
      let appURL = try makeFakeZermBundle(services: validZermServices())
      defer { try? FileManager.default.removeItem(at: appURL.deletingLastPathComponent()) }

      let hebrew = "שלום עולם — בדיקת הקראה בעברית"
      var receivedText: String?
      let service = ZermReadAloudService(
        locateApp: { _ in appURL },
        isAppRunning: { _ in true },
        performService: { _, pasteboard in
          receivedText = pasteboard.string(forType: .string)
          return true
        })

      let url = URL(string: "https://example.org/he")!
      let (store, engine, actions, board) = try makeRegularPage(url: url, zerm: service)
      defer {
        _ = store
        board.releaseGlobally()
        engine.suspensionTask?.cancel()
        engine.memoryPressureSource?.cancel()
      }

      let generalBeforeCount = NSPasteboard.general.changeCount
      let menu = NSMenu()
      let hit = try #require(
        PageContextHit(value: ["page": url.absoluteString, "selection": hebrew], page: url))
      actions.append(hit, to: menu)

      let item = try #require(menu.item(withTitle: ShellL10n.string("Read Aloud with Zerm")))
      _ = (item.target as? NSObject)?.perform(item.action, with: item)
      for _ in 0..<40 where receivedText == nil {
        try? await Task.sleep(for: .milliseconds(5))
      }

      #expect(receivedText == hebrew)
      #expect(NSPasteboard.general.changeCount == generalBeforeCount)
    }

    @Test func hiddenWithoutSelectionOrWhenZermMissingOrOutdated() throws {
      let validApp = try makeFakeZermBundle(services: validZermServices())
      let oldApp = try makeFakeZermBundle(services: nil)
      defer {
        try? FileManager.default.removeItem(at: validApp.deletingLastPathComponent())
        try? FileManager.default.removeItem(at: oldApp.deletingLastPathComponent())
      }
      let url = URL(string: "https://example.org/check")!

      do {
        let service = ZermReadAloudService(locateApp: { _ in validApp })
        let (store, engine, actions, board) = try makeRegularPage(url: url, zerm: service)
        defer {
          _ = store
          board.releaseGlobally()
          engine.suspensionTask?.cancel()
          engine.memoryPressureSource?.cancel()
        }
        let menu = NSMenu()
        let hit = try #require(
          PageContextHit(value: ["page": url.absoluteString, "selection": "   "], page: url))
        actions.append(hit, to: menu)
        #expect(menu.item(withTitle: ShellL10n.string("Read Aloud with Zerm")) == nil)
      }

      do {
        let service = ZermReadAloudService(locateApp: { _ in nil })
        let (store, engine, actions, board) = try makeRegularPage(url: url, zerm: service)
        defer {
          _ = store
          board.releaseGlobally()
          engine.suspensionTask?.cancel()
          engine.memoryPressureSource?.cancel()
        }
        let menu = NSMenu()
        let hit = try #require(
          PageContextHit(value: ["page": url.absoluteString, "selection": "Selected"], page: url))
        actions.append(hit, to: menu)
        #expect(menu.item(withTitle: ShellL10n.string("Read Aloud with Zerm")) == nil)
      }

      do {
        let service = ZermReadAloudService(locateApp: { _ in oldApp })
        let (store, engine, actions, board) = try makeRegularPage(url: url, zerm: service)
        defer {
          _ = store
          board.releaseGlobally()
          engine.suspensionTask?.cancel()
          engine.memoryPressureSource?.cancel()
        }
        let menu = NSMenu()
        let hit = try #require(
          PageContextHit(value: ["page": url.absoluteString, "selection": "Selected"], page: url))
        actions.append(hit, to: menu)
        #expect(menu.item(withTitle: ShellL10n.string("Read Aloud with Zerm")) == nil)
      }
    }

    @Test func hiddenInPrivateWindowEvenWithSelectionAndValidZerm() throws {
      let validApp = try makeFakeZermBundle(services: validZermServices())
      defer { try? FileManager.default.removeItem(at: validApp.deletingLastPathComponent()) }
      let located = OSAllocatedUnfairLock(initialState: false)
      let service = ZermReadAloudService(locateApp: { _ in
        located.withLock { $0 = true }
        return validApp
      })

      let first = UUID()
      let store = BrowserStore(
        privateSession: try .privateWindow(sourceProfileID: UUID(), firstTabID: first))
      let runtime = ZermMenuTestRuntime()
      let session = PrivatePageSession(
        runtime: runtime, contextID: "zerm-private-context", windowID: "zerm-private-window",
        firstTabID: first, store: store)
      defer { session.stopSleepingTabWatch() }
      let url = URL(string: "https://example.org/private")!
      store.perform(.open(url))
      let tab = try #require(store.session.selectedPage?.tab.id)
      let page = NSView()
      runtime.owner = tab.uuidString
      runtime.page = page
      session.tabChanged(
        tab, url: url.absoluteString, title: "Private", loading: false, back: false, forward: false)
      let board = NSPasteboard.withUniqueName()
      defer { board.releaseGlobally() }

      let actions = try #require(
        PageContextActions(
          session: session, tabID: tab, source: page, pasteboard: board, zermReadAloud: service))
      let menu = NSMenu()
      let hit = try #require(
        PageContextHit(value: ["page": url.absoluteString, "selection": "Secret text"], page: url))
      actions.append(hit, to: menu)

      #expect(menu.item(withTitle: ShellL10n.string("Read Aloud with Zerm")) == nil)
      #expect(!located.withLock { $0 })
    }
  }
#endif
