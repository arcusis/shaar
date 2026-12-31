// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct WorkspaceQuitPersistenceTests {
  @Test(arguments: [false, true])
  func quitRetainsWindowsAndOrdinaryTabsOnDisk(nativeInitiated: Bool) throws {
    let fixture = try QuitWorkspaceFixture(additionalWindow: true)
    defer { fixture.cleanUp() }
    let before = fixture.workspace.workspace
    if nativeInitiated {
      fixture.runtime.quit()
    } else {
      fixture.host.perform(.quit)
    }
    try fixture.workspace.flushSaves()
    let loaded = try fixture.file.load()
    let saved = try #require(loaded)
    #expect(fixture.host.contexts.isEmpty)
    #expect(saved.windows.map(\.id) == before.windows.map(\.id))
    #expect(saved.windows.map(\.session) == before.windows.map(\.session))
  }

  @Test func cancelledQuitAllowsLaterUserTabAndWindowCloses() throws {
    let fixture = try QuitWorkspaceFixture()
    defer { fixture.cleanUp() }
    fixture.runtime.cancelQuit = true
    fixture.host.perform(.quit)
    let context = try #require(fixture.host.contexts.values.first)
    let tab = try #require(context.store.session.selectedPage?.tab.id)
    fixture.runtime.tabWindows[tab.uuidString] = nil
    fixture.runtime.onTabClosed?(tab.uuidString, context.nativeID)
    #expect(context.store.session.page(forTabID: tab) == nil)
    #expect(context.store.session.closedTabs.contains { $0.tab.id == tab })
    fixture.runtime.onWindowClosed?(context.nativeID, false)
    try fixture.workspace.flushSaves()
    let loaded = try fixture.file.load()
    #expect(loaded?.windows.isEmpty == true)
  }

  @Test func everyWindowHearsThatSettingsClearsTheHistory() throws {
    let fixture = try QuitWorkspaceFixture()
    defer { fixture.cleanUp() }
    var heard: [UUID] = []
    let window = BrowserRuntimeClient(windowID: "listener") { [] }
    window.onHistoryClearing = { heard.append($0) }
    try fixture.host.events.router.register(window)
    let profileID = UUID()
    try #require(fixture.host.settingsController).state.onClearHistory(profileID)
    #expect(heard == [profileID])
  }

  /// A page can end loading while another one asks whether to leave it.
  @Test func aCancelledQuitHandsOverTheLastReportOfEachTab() throws {
    let fixture = try QuitWorkspaceFixture()
    defer { fixture.cleanUp() }
    let context = try #require(fixture.host.contexts.values.first)
    let tab = try #require(context.store.session.selectedPage?.tab.id)
    fixture.report(tab, "https://example.com/ordinary", "", loading: true)
    #expect(context.engine.pages[tab]?.loading == true)
    fixture.runtime.holdsQuit = true
    fixture.host.perform(.quit)

    let before = context.store.session
    fixture.report(tab, "https://example.com/between", "Between", loading: true)
    fixture.report(tab, "https://example.com/arrived", "Arrived", loading: false, back: true)
    #expect(context.engine.pages[tab]?.loading == true)
    #expect(context.store.session == before)

    var reports = 0
    let client = try #require(
      fixture.host.events.router.client(
        forTab: tab.uuidString, nativeWindowID: context.nativeID))
    let receive = client.onTabChanged
    client.onTabChanged = {
      reports += 1
      receive?($0, $1, $2, $3, $4, $5)
    }
    fixture.runtime.cancelHeldQuit()
    #expect(reports == 1)
    #expect(context.engine.pages[tab]?.loading == false)
    #expect(context.engine.pages[tab]?.canGoBack == true)
    let page = try #require(context.store.session.page(forTabID: tab)?.tab)
    #expect(page.url.absoluteString == "https://example.com/arrived")
    #expect(page.title == "Arrived")

    fixture.runtime.reportQuit()
    fixture.runtime.cancelHeldQuit()
    #expect(reports == 1, "An old report does not come again")
  }

  @Test func aCancelledQuitSaysNothingAboutAClosedTab() throws {
    let fixture = try QuitWorkspaceFixture()
    defer { fixture.cleanUp() }
    let context = try #require(fixture.host.contexts.values.first)
    let tab = try #require(context.store.session.selectedPage?.tab.id)
    let client = try #require(
      fixture.host.events.router.client(
        forTab: tab.uuidString, nativeWindowID: context.nativeID))
    var reports = 0
    client.onTabChanged = { _, _, _, _, _, _ in reports += 1 }
    client.onTabActivated = { _, _ in reports += 1 }
    fixture.runtime.holdsQuit = true
    fixture.host.perform(.quit)

    fixture.report(tab, "about:blank", "", loading: false)
    fixture.runtime.onTabActivated?(
      tab.uuidString, context.store.session.selectedSpace.profileID.uuidString)
    fixture.runtime.onTabClosed?(tab.uuidString, context.nativeID)
    // The same tab is there again, so only the forgetting keeps the reports away.
    #expect(fixture.host.events.router.bindTab(tab.uuidString, windowID: context.nativeID))
    fixture.runtime.cancelHeldQuit()
    #expect(reports == 0)
  }

  @Test func aCancelledQuitShowsTheTabThatTheEngineSelected() throws {
    let fixture = try QuitWorkspaceFixture()
    defer { fixture.cleanUp() }
    let context = try #require(fixture.host.contexts.values.first)
    let selected = try #require(context.store.session.selectedPage?.tab.id)
    let other = try #require(
      context.store.session.selectedSpace.tabs.first { $0.id != selected }?.id)
    let profile = context.store.session.selectedSpace.profileID.uuidString
    fixture.runtime.holdsQuit = true
    fixture.host.perform(.quit)

    fixture.runtime.onTabActivated?(other.uuidString, profile)
    #expect(context.store.session.selectedPage?.tab.id == selected)
    fixture.runtime.cancelHeldQuit()
    #expect(context.store.session.selectedPage?.tab.id == other)
  }

  @Test func aQuitThatGoesThroughSavesNoReport() throws {
    let fixture = try QuitWorkspaceFixture()
    defer { fixture.cleanUp() }
    let context = try #require(fixture.host.contexts.values.first)
    let tab = try #require(context.store.session.selectedPage?.tab.id)
    let before = context.store.session
    fixture.runtime.holdsQuit = true
    fixture.host.perform(.quit)

    fixture.report(tab, "about:blank", "", loading: false)
    fixture.runtime.onTabClosed?(tab.uuidString, context.nativeID)
    fixture.runtime.onWindowClosed?(context.nativeID, false)
    try fixture.workspace.flushSaves()
    #expect(try fixture.file.load()?.windows.map(\.session) == [before])
  }

  @Test func appKitCloseRetiresWindowBeforeSavedTabCanReload() throws {
    let fixture = try QuitWorkspaceFixture(additionalWindow: true)
    defer { fixture.cleanUp() }
    let context = try #require(fixture.host.contexts.values.first)
    let tab = try #require(context.store.session.selectedPage?.tab.id)

    context.window.close()
    context.engine.reconcile()

    #expect(context.engine.isClosed)
    #expect(fixture.host.contexts[context.id] == nil)
    #expect(!context.store.reloadCurrentPage())
    #expect(!fixture.host.events.router.bindTab(tab.uuidString, windowID: context.nativeID))
  }

  @Test func quitSnapshotFlushesGeometryBeforeDetach() throws {
    let fixture = try QuitWorkspaceFixture()
    defer { fixture.cleanUp() }
    let context = try #require(fixture.host.contexts.values.first)
    let frame = NSRect(x: 120, y: 140, width: 1111, height: 777)
    context.window.setFrame(frame, display: false)

    fixture.host.persistQuitSnapshot()
    fixture.host.detach()

    let saved = try #require(try fixture.file.load())
    let geometry = try #require(saved.windows.first { $0.id == context.id }?.geometry)
    #expect(geometry.width == 1111 && geometry.height == 777)
  }

  @Test func updateRelaunchSavesTheSessionAndKeepsTheHostAttachedForTheQuit() throws {
    let fixture = try QuitWorkspaceFixture(additionalWindow: true)
    defer { fixture.cleanUp() }
    let before = fixture.workspace.workspace
    let context = try #require(fixture.host.contexts.values.first)
    context.window.setFrame(NSRect(x: 80, y: 90, width: 1234, height: 765), display: false)
    fixture.file.markSessionActive()

    fixture.host.prepareForUpdateRelaunch()

    let prepared = try #require(try fixture.file.load())
    #expect(prepared.windows.first { $0.id == context.id }?.geometry?.width == 1234)
    // Sparkle's quit event reaches the engine, which reports it; the host adds the runtime's
    // quit for its fail-safe, as Cmd-Q does.
    fixture.runtime.reportQuit()
    try fixture.workspace.flushSaves()
    let saved = try #require(try fixture.file.load())
    #expect(fixture.runtime.quitCount == 1)
    #expect(fixture.host.contexts.isEmpty)
    #expect(saved.windows.map(\.id) == before.windows.map(\.id))
    #expect(saved.windows.map(\.session) == before.windows.map(\.session))
    // The session is marked clean only when the run loop ends, as for any quit.
    #expect(fixture.file.markSessionActive())
  }

  @Test func cancelledUpdateQuitLeavesLaterQuitsOrdinary() throws {
    let fixture = try QuitWorkspaceFixture()
    defer { fixture.cleanUp() }
    fixture.runtime.cancelQuit = true
    fixture.host.prepareForUpdateRelaunch()

    fixture.runtime.reportQuit()
    #expect(fixture.runtime.quitCount == 1)
    #expect(!fixture.host.updateRelaunchPending)
    #expect(!fixture.host.contexts.isEmpty)

    fixture.runtime.reportQuit()
    #expect(fixture.runtime.quitCount == 1)
  }

  @Test func abortedUpdateLeavesACancelledQuitOrdinary() throws {
    let fixture = try QuitWorkspaceFixture()
    defer { fixture.cleanUp() }
    fixture.runtime.cancelQuit = true
    fixture.host.prepareForUpdateRelaunch()

    fixture.host.updateCycleEnded()
    fixture.runtime.reportQuit()

    #expect(!fixture.host.updateRelaunchPending)
    #expect(fixture.runtime.quitCount == 0)
    #expect(!fixture.host.contexts.isEmpty)
  }

  @Test func updateRelaunchAsksInItsOwnSheetAndInstallQuitsWithoutPagePrompts() throws {
    let fixture = try QuitWorkspaceFixture()
    defer { fixture.cleanUp() }
    fixture.runtime.holdsQuit = true
    let context = try #require(fixture.host.contexts.values.first)
    fixture.host.prepareForUpdateRelaunch()
    fixture.runtime.reportQuit()

    let dialog = try #require(fixture.requestBeforeUnload(in: context))
    #expect(dialog.isUpdateRelaunch)
    context.store.resolveJavaScriptDialog(dialog.id, accepted: true, input: nil)

    // The engine answers Leave for every page itself; the app sends no reply of its own.
    #expect(fixture.runtime.quitsWithoutPrompts == 1)
    #expect(fixture.runtime.dialogReplies.isEmpty)
    #expect(context.store.sheet == nil)
  }

  @Test func notNowInTheUpdateSheetKeepsTheAppAndClearsTheRelaunch() throws {
    let fixture = try QuitWorkspaceFixture()
    defer { fixture.cleanUp() }
    fixture.runtime.holdsQuit = true
    let context = try #require(fixture.host.contexts.values.first)
    fixture.host.prepareForUpdateRelaunch()
    fixture.runtime.reportQuit()

    let dialog = try #require(fixture.requestBeforeUnload(in: context))
    context.store.resolveJavaScriptDialog(dialog.id, accepted: false, input: nil)
    #expect(fixture.runtime.dialogReplies == [false])
    #expect(fixture.runtime.quitsWithoutPrompts == 0)
    // Stay makes Chromium cancel the quit.
    fixture.runtime.cancelHeldQuit()

    #expect(!fixture.host.updateRelaunchPending)
    #expect(!fixture.host.contexts.isEmpty)
    fixture.runtime.reportQuit()
    let later = try #require(fixture.requestBeforeUnload(in: context, id: "later"))
    #expect(!later.isUpdateRelaunch)
  }

  @Test func installAfterTheQuitWasCancelledSendsThePlainAnswer() throws {
    let fixture = try QuitWorkspaceFixture()
    defer { fixture.cleanUp() }
    fixture.runtime.holdsQuit = true
    let context = try #require(fixture.host.contexts.values.first)
    fixture.host.prepareForUpdateRelaunch()
    fixture.runtime.reportQuit()

    let dialog = try #require(fixture.requestBeforeUnload(in: context))
    #expect(dialog.isUpdateRelaunch)
    fixture.runtime.cancelHeldQuit()
    context.store.resolveJavaScriptDialog(dialog.id, accepted: true, input: nil)

    // No new quit starts; the open prompt gets its normal reply.
    #expect(fixture.runtime.quitsWithoutPrompts == 0)
    #expect(fixture.runtime.dialogReplies == [true])
  }

  @Test func aMiniWindowPageAlsoAsksInTheUpdateSheet() throws {
    let fixture = try QuitWorkspaceFixture()
    defer { fixture.cleanUp() }
    fixture.runtime.holdsQuit = true
    fixture.host.perform(.newMiniWindow)
    let mini = try #require(fixture.host.miniWindows.values.first)
    let page = try #require(URL(string: "https://example.com/draft"))
    let opened = mini.store.session.open(page)
    let tab = try #require(opened)
    mini.engine.liveTabs.insert(tab)
    fixture.runtime.tabWindows[tab.uuidString] = mini.engine.windowID
    #expect(fixture.host.events.router.bindTab(tab.uuidString, windowID: mini.engine.windowID))
    fixture.host.prepareForUpdateRelaunch()
    fixture.runtime.reportQuit()

    let dialog = try #require(
      fixture.requestBeforeUnload(in: mini.store, windowID: mini.engine.windowID))
    #expect(dialog.isUpdateRelaunch)
  }

  @Test func installFallsBackToLeaveOnAnEngineWithoutQuitOptions() throws {
    let fixture = try QuitWorkspaceFixture()
    defer { fixture.cleanUp() }
    fixture.runtime.holdsQuit = true
    fixture.runtime.supportsQuitOptions = false
    let context = try #require(fixture.host.contexts.values.first)
    fixture.host.prepareForUpdateRelaunch()
    fixture.runtime.reportQuit()

    let dialog = try #require(fixture.requestBeforeUnload(in: context))
    context.store.resolveJavaScriptDialog(dialog.id, accepted: true, input: nil)

    #expect(fixture.runtime.dialogReplies == [true])
  }

  @Test func anOrdinaryQuitKeepsThePagePrompt() throws {
    let fixture = try QuitWorkspaceFixture()
    defer { fixture.cleanUp() }
    fixture.runtime.holdsQuit = true
    let context = try #require(fixture.host.contexts.values.first)
    fixture.runtime.reportQuit()

    let dialog = try #require(fixture.requestBeforeUnload(in: context))
    #expect(!dialog.isUpdateRelaunch)
    context.store.resolveJavaScriptDialog(dialog.id, accepted: true, input: nil)

    #expect(fixture.runtime.dialogReplies == [true])
    #expect(fixture.runtime.quitsWithoutPrompts == 0)
  }

  @Test func closingAWindowWithTabsRecordsItForReopen() throws {
    let fixture = try QuitWorkspaceFixture(additionalWindow: true)
    defer { fixture.cleanUp() }
    let context = try #require(fixture.host.contexts.values.first)

    fixture.runtime.onWindowClosed?(context.nativeID, false)

    #expect(fixture.host.lastClosedWindowSnapshot?.id == context.id)
  }

  @Test func reopeningAClosedWindowLeavesOutBlobTabs() throws {
    let fixture = try QuitWorkspaceFixture(additionalWindow: true)
    defer { fixture.cleanUp() }
    let context = try #require(fixture.host.contexts.values.first)
    let store = context.store
    let page = BrowserTab(url: URL(string: "blob:https://shop.example/550e8400")!)
    #expect(
      store.nativeTabOpened(
        page, profileID: store.session.selectedSpace.profileID, openerID: nil, foreground: true))
    let remaining = store.session.spaces.flatMap(\.tabs).map(\.id).filter { $0 != page.id }

    fixture.runtime.onWindowClosed?(context.nativeID, false)

    let closed = try #require(fixture.host.lastClosedWindowSnapshot)
    #expect(closed.session.spaces.flatMap(\.tabs).map(\.id) == remaining)
  }

  @Test func popupsAndEmptyWindowsAreNotRecordedForReopen() throws {
    var session = BrowserSession.fresh()
    let opened = session.open(URL(string: "https://example.com/page")!)
    let tab = try #require(opened)
    let withTabs = try #require(BrowserWorkspace(session: session).windows.first)
    session.closeTab(tab)
    let empty = try #require(BrowserWorkspace(session: session).windows.first)

    #expect(NativeBrowserHost.shouldRecordClosedWindow(withTabs, isPopup: false))
    #expect(!NativeBrowserHost.shouldRecordClosedWindow(withTabs, isPopup: true))
    #expect(!NativeBrowserHost.shouldRecordClosedWindow(empty, isPopup: false))
    #expect(!NativeBrowserHost.shouldRecordClosedWindow(nil, isPopup: false))
  }

  @Test func miniWindowRetargetsWhenItsTargetWindowCloses() throws {
    let fixture = try QuitWorkspaceFixture(additionalWindow: true)
    defer { fixture.cleanUp() }
    fixture.host.perform(.newMiniWindow)
    let mini = try #require(fixture.host.miniWindows.values.first)
    let target = try #require(fixture.host.contexts.values.first { $0.store === mini.target })
    let other = try #require(fixture.host.contexts.values.first { $0 !== target })

    fixture.runtime.onWindowClosed?(target.nativeID, false)

    #expect(fixture.host.contexts[target.id] == nil)
    #expect(mini.target === other.store)
    #expect(mini.targetWindow === other.window)
    #expect(other.store.session.spaces.contains { $0.id == mini.destinationID })
    #expect(!fixture.runtime.closedWindowIDs.contains(mini.engine.windowID))
  }

  @Test func miniWindowClosesWhenNoWindowCanReceiveItsPage() throws {
    let fixture = try QuitWorkspaceFixture()
    defer { fixture.cleanUp() }
    fixture.host.perform(.newMiniWindow)
    let mini = try #require(fixture.host.miniWindows.values.first)
    let target = try #require(fixture.host.contexts.values.first)

    fixture.runtime.onWindowClosed?(target.nativeID, false)

    #expect(fixture.runtime.closedWindowIDs.contains(mini.engine.windowID))
  }

  @Test func closedReplacementWindowStopsRecoveryWithoutReenteringAttach() throws {
    let fixture = try QuitWorkspaceFixture()
    defer { fixture.cleanUp() }
    let context = try #require(fixture.host.contexts.values.first)
    fixture.runtime.reportsWindowsOpen = false

    context.engine.reconcile()

    #expect(fixture.host.contexts[context.id] == nil)
    #expect(fixture.host.lastError != nil)
    #expect(fixture.runtime.createdWindowIDs.count == 2)
  }

  @Test func closingLastWindowRestoresTabsOnNewWindowAndDockReopenExactlyOnce() throws {
    let fixture = try QuitWorkspaceFixture()
    defer { fixture.cleanUp() }
    let first = try #require(fixture.host.contexts.values.first)
    let savedURLs = first.store.session.spaces.flatMap { $0.tabs.map(\.url.absoluteString) }
    #expect(!savedURLs.isEmpty)

    // Close the last regular window.
    fixture.runtime.onWindowClosed?(first.nativeID, false)
    #expect(fixture.host.contexts.isEmpty)
    #expect(fixture.workspace.closedWindows.count == 1)

    // Command-N while 0 regular windows are open restores the saved window once (and pops it).
    fixture.host.perform(.newWindow)
    #expect(fixture.host.contexts.count == 1)
    #expect(fixture.workspace.closedWindows.isEmpty)
    let restored = try #require(fixture.host.contexts.values.first)
    let restoredURLs = restored.store.session.spaces.flatMap { $0.tabs.map(\.url.absoluteString) }
    #expect(restoredURLs == savedURLs)

    // Close again and reopen via Dock (applicationShouldHandleReopen).
    fixture.runtime.onWindowClosed?(restored.nativeID, false)
    #expect(fixture.host.contexts.isEmpty)
    _ = fixture.host.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
    #expect(fixture.host.contexts.count == 1)
    #expect(fixture.workspace.closedWindows.isEmpty)
    let dockRestored = try #require(fixture.host.contexts.values.first)
    #expect(
      dockRestored.store.session.spaces.flatMap { $0.tabs.map(\.url.absoluteString) } == savedURLs)
  }

  @Test func closingTwoWindowsRestoresNewestThenPrevious() throws {
    let fixture = try QuitWorkspaceFixture(additionalWindow: true)
    defer { fixture.cleanUp() }
    let ordered = Array(fixture.host.contexts.values)
    #expect(ordered.count == 2)
    let first = ordered[0]
    let second = ordered[1]
    first.store.perform(.open(URL(string: "https://example.com/window-one")!))
    second.store.perform(.open(URL(string: "https://example.com/window-two")!))

    // Close first, then second -> closedWindows is [second, first].
    fixture.runtime.onWindowClosed?(first.nativeID, false)
    fixture.runtime.onWindowClosed?(second.nativeID, false)
    #expect(fixture.host.contexts.isEmpty)
    #expect(fixture.workspace.closedWindows.count == 2)

    // Reopen Last Closed Window brings back second first, then first.
    fixture.host.perform(.reopenClosedWindow)
    let reopenedNewest = try #require(fixture.host.contexts.values.first)
    #expect(
      reopenedNewest.store.session.spaces.flatMap(\.tabs).contains {
        $0.url.absoluteString == "https://example.com/window-two"
      })
    #expect(fixture.workspace.closedWindows.count == 1)

    fixture.host.perform(.reopenClosedWindow)
    #expect(fixture.host.contexts.count == 2)
    #expect(fixture.workspace.closedWindows.isEmpty)
    let allURLs = fixture.host.contexts.values.flatMap {
      $0.store.session.spaces.flatMap { $0.tabs.map(\.url.absoluteString) }
    }
    #expect(allURLs.contains("https://example.com/window-one"))
    #expect(allURLs.contains("https://example.com/window-two"))
  }

  @Test func agentWindowWhileZeroWindowsOpenDoesNotConsumeOrReplaceLastClosedWindow()
    throws
  {
    let fixture = try QuitWorkspaceFixture()
    defer { fixture.cleanUp() }
    let userWindow = try #require(fixture.host.contexts.values.first)
    userWindow.store.perform(.open(URL(string: "https://example.com/user-work")!))
    let spaceID = userWindow.store.session.selectedSpaceID

    // User closes their last regular window.
    fixture.runtime.onWindowClosed?(userWindow.nativeID, false)
    #expect(fixture.host.contexts.isEmpty)
    #expect(fixture.workspace.closedWindows.count == 1)

    // AI agent opens a window behind while 0 regular windows are open and opens a tab in it.
    let agentWindow = try fixture.host.openWindowBehind(showing: spaceID)
    agentWindow.store.perform(.open(URL(string: "https://example.com/agent-task")!))
    #expect(fixture.workspace.closedWindows.count == 1)

    // Agent closes its window -> MUST NOT replace the user's saved closed window.
    fixture.runtime.onWindowClosed?(agentWindow.nativeID, false)
    #expect(fixture.workspace.closedWindows.count == 1)
    let savedURLs = fixture.workspace.lastClosedWindow?.session.spaces.flatMap {
      $0.tabs.map(\.url.absoluteString)
    }
    #expect(savedURLs?.contains("https://example.com/user-work") == true)
    #expect(savedURLs?.contains("https://example.com/agent-task") == false)

    // User's next open brings back their saved window!
    fixture.host.perform(.newWindow)
    let restored = try #require(fixture.host.contexts.values.first)
    let restoredURLs = restored.store.session.spaces.flatMap { $0.tabs.map(\.url.absoluteString) }
    #expect(restoredURLs.contains("https://example.com/user-work"))
  }

  @Test func restartFrom037LegacySingleWindowLastClosedFileRestoresTabs() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "legacy-037-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = WorkspaceFile(
      url: root.appending(path: "workspace.json"),
      legacySessionURL: root.appending(path: "session.json"))

    // Write a 0-window workspace and a legacy 0.3.7 single-object last-closed-window.json.
    var session = BrowserSession.fresh()
    _ = session.open(URL(string: "https://example.com/from-037")!)
    var ws = try BrowserWorkspace(session: session)
    let win = try #require(ws.windows.first)
    try JSONEncoder().encode(win).write(to: file.lastClosedWindowURL)
    try ws.removeWindow(win.id)
    try file.save(ws)

    let store = try BrowserWorkspaceStore(file: file)
    let runtime = WorkspaceQuitRuntime()
    let host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: store, presentation: .hiddenProbe)
    try host.restore()
    defer { host.detach() }

    #expect(host.contexts.count == 1)
    #expect(store.closedWindows.isEmpty)
    let restored = try #require(host.contexts.values.first)
    #expect(
      restored.store.session.spaces.flatMap(\.tabs).contains {
        $0.url.absoluteString == "https://example.com/from-037"
      })
  }

  @Test func crashDuringClosingLeavesProtectedPreDropBackupForRecovery() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "crash-close-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = WorkspaceFile(
      url: root.appending(path: "workspace.json"),
      legacySessionURL: root.appending(path: "session.json"))

    var session = BrowserSession.fresh()
    for i in 1...8 { _ = session.open(URL(string: "https://example.com/c\(i)")!) }
    var ws = try BrowserWorkspace(session: session)
    let winID = try #require(ws.windows.first?.id)
    file.saveRollingBackupNow(ws, now: Date().addingTimeInterval(-30))
    _ = file.markSessionActive()  // Unclean marker left behind (crash).
    try ws.removeWindow(winID)
    try file.save(ws)

    // Next launch sees the unclean exit + protected pre-drop backup (no last-closed-window.json).
    let store = try BrowserWorkspaceStore(file: file)
    let banner = try #require(store.recoverableSessionBackup)
    #expect(banner.tabCount == 8)
    #expect(banner.restorableTabCount == 8)
    #expect(!file.listProtectedBackups().isEmpty)
  }

  @Test func humanInteractionInAgentWindowPromotesItSoItsTabsAreSavedOnClose() throws {
    let fixture = try QuitWorkspaceFixture()
    defer { fixture.cleanUp() }
    let first = try #require(fixture.host.contexts.values.first)
    let spaceID = first.store.session.selectedSpaceID
    fixture.runtime.onWindowClosed?(first.nativeID, false)

    // Agent opens a window behind, then the human activates/focuses it (didBecomeKeyNotification).
    let agentWindow = try fixture.host.openWindowBehind(showing: spaceID)
    NotificationCenter.default.post(
      name: NSWindow.didBecomeKeyNotification, object: agentWindow.window)
    agentWindow.store.perform(.open(URL(string: "https://example.com/human-worked-here")!))

    // Closing the window now MUST preserve the user's tabs.
    fixture.runtime.onWindowClosed?(agentWindow.nativeID, false)
    let savedWindow = fixture.workspace.lastClosedRegularWindowForAutoRestore
    let savedURLs = savedWindow?.session.spaces.flatMap { $0.tabs.map(\.url.absoluteString) }
    #expect(savedURLs?.contains("https://example.com/human-worked-here") == true)
  }

  @Test func nonLastClosedWindowDoesNotAutoRestoreButStaysAvailableForReopenCommand() throws {
    let fixture = try QuitWorkspaceFixture(additionalWindow: true)
    defer { fixture.cleanUp() }
    let ordered = Array(fixture.host.contexts.values)
    let w1 = ordered[0]
    let w2 = ordered[1]
    w1.store.perform(.open(URL(string: "https://example.com/old-window")!))
    w2.store.perform(.open(URL(string: "https://example.com/active-window")!))

    // Close w1 while w2 still has ordinary tabs -> recorded with wasLastRegularWindow == false.
    fixture.runtime.onWindowClosed?(w1.nativeID, false)
    #expect(fixture.workspace.lastClosedRegularWindowForAutoRestore == nil)
    #expect(fixture.workspace.lastClosedWindow != nil)

    // User closes all ordinary tabs in w2 individually, then closes empty w2.
    for tab in w2.store.session.spaces.flatMap(\.tabs).filter({ !$0.isPinned }) {
      w2.store.closeTab(tab.id)
    }
    fixture.runtime.onWindowClosed?(w2.nativeID, false)
    #expect(fixture.host.contexts.isEmpty)

    // Command-N must NOT auto-restore w1 (it was closed while another populated window was open).
    fixture.host.perform(.newWindow)
    let fresh = try #require(fixture.host.contexts.values.first)
    #expect(
      !fresh.store.session.spaces.flatMap(\.tabs).contains {
        $0.url.absoluteString == "https://example.com/old-window"
      })

    // Explicit Reopen Last Closed Window still brings w1 back!
    fixture.host.perform(.reopenClosedWindow)
    let allURLs = fixture.host.contexts.values.flatMap {
      $0.store.session.spaces.flatMap { $0.tabs.map(\.url.absoluteString) }
    }
    #expect(allURLs.contains("https://example.com/old-window"))
  }

  @Test func crashMidRestoreBeforePopStillPreservesAllTabsOnRestart() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "crash-mid-restore-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = WorkspaceFile(
      url: root.appending(path: "workspace.json"),
      legacySessionURL: root.appending(path: "session.json"))

    var session = BrowserSession.fresh()
    _ = session.open(URL(string: "https://example.com/survive-1")!)
    _ = session.open(URL(string: "https://example.com/survive-2")!)
    var ws = try BrowserWorkspace(session: session)
    let win = try #require(ws.windows.first)
    file.saveLastClosedWindowRecords([.init(window: win, wasLastRegularWindow: true)])
    try ws.removeWindow(win.id)
    try file.save(ws)

    // Step 1: restore into workspace and flush workspace.json, then simulate crash BEFORE pop.
    let store1 = try BrowserWorkspaceStore(file: file)
    let candidate = try #require(store1.lastClosedRegularWindowForAutoRestore)
    _ = try store1.restoreWindow(candidate, removeFromArchive: false)
    store1.persistSnapshot()
    // Crash before popLastClosedWindow(): workspace.json ALREADY has all tabs!

    let store2 = try BrowserWorkspaceStore(file: file)
    let runtime = WorkspaceQuitRuntime()
    let host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: store2, presentation: .hiddenProbe)
    try host.restore()
    defer { host.detach() }

    let restoredURLs = host.contexts.values.flatMap {
      $0.store.session.spaces.flatMap { $0.tabs.map(\.url.absoluteString) }
    }
    #expect(restoredURLs.contains("https://example.com/survive-1"))
    #expect(restoredURLs.contains("https://example.com/survive-2"))
  }

  @Test func failedWorkspaceWriteKeepsClosedWindowRecordAndClosedTabArchiveIntact() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "unwritable-\(UUID())")
    let archiveDir = FileManager.default.temporaryDirectory.appending(path: "archive-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: archiveDir, withIntermediateDirectories: true)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
      try? FileManager.default.removeItem(at: root)
      try? FileManager.default.removeItem(at: archiveDir)
    }

    let file = WorkspaceFile(
      url: root.appending(path: "workspace.json"),
      legacySessionURL: root.appending(path: "session.json"))
    let archive = ClosedTabArchive(url: archiveDir.appending(path: "closed-tabs.sqlite"))

    var session = BrowserSession.fresh()
    _ = session.open(URL(string: "https://example.com/keep-safe-1")!)
    _ = session.open(URL(string: "https://example.com/keep-safe-2")!)
    var ws = try BrowserWorkspace(session: session)
    let win = try #require(ws.windows.first)
    try ws.removeWindow(win.id)
    try file.save(ws)

    let store = try BrowserWorkspaceStore(file: file, closedTabArchive: archive)
    store.recordClosedWindow(win, wasLastRegularWindow: true)
    archive.flush()
    #expect(store.closedWindows.count == 1)
    #expect(try await archive.tabs().count == 2)

    // Replace workspace.json with a directory so persistSnapshot() fails deterministically.
    try FileManager.default.removeItem(at: file.url)
    try FileManager.default.createDirectory(at: file.url, withIntermediateDirectories: true)
    _ = try store.restoreWindow(win, removeFromArchive: false)
    store.finishRestoringLastClosedWindow(win)
    archive.flush()

    // Both the closed-window record and closedTabArchive must remain intact.
    #expect(store.closedWindows.map(\.id) == [win.id])
    #expect(file.loadLastClosedWindows().map(\.id) == [win.id])
    #expect(try await archive.tabs().count == 2)
  }

  @Test func popupClosingAfterMainWindowDoesNotBeatMainWindowOnReopen() throws {
    let fixture = try QuitWorkspaceFixture()
    defer { fixture.cleanUp() }
    let mainWindow = try #require(fixture.host.contexts.values.first)
    let profileID = mainWindow.store.session.selectedSpace.profileID.uuidString
    let popupNative = try #require(
      fixture.runtime.onWindowRequest?(profileID, "popup", true, nil))
    let popupWindow = try #require(
      fixture.host.contexts.values.first { $0.nativeID == popupNative })

    for index in 1...49 {
      mainWindow.store.perform(.open(URL(string: "https://example.com/main-\(index)")!))
    }
    popupWindow.store.perform(.open(URL(string: "https://accounts.example.com/signin")!))
    if let tabID = popupWindow.store.session.selectedPage?.tab.id {
      popupWindow.engine.liveTabs.insert(tabID)
    }

    // Both windows leave the screen, popup closing AFTER mainWindow.
    // First verify leavingContext (canComeBack == true) picks mainWindow over popupWindow.
    let earlier = ContinuousClock.Instant.now - .seconds(1)
    let later = ContinuousClock.Instant.now
    mainWindow.engine.offScreen.since = earlier
    popupWindow.engine.offScreen.since = later
    #expect(mainWindow.engine.canComeBack && popupWindow.engine.canComeBack)
    _ = fixture.host.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
    #expect(!mainWindow.engine.hasLeftScreen)
    #expect(popupWindow.engine.hasLeftScreen)

    // Now verify finishingClosingContext (canComeBack == false) also picks mainWindow over popup.
    mainWindow.engine.offScreen.since = earlier
    mainWindow.engine.liveTabs.removeAll()
    popupWindow.engine.liveTabs.removeAll()
    #expect(!mainWindow.engine.canComeBack && !popupWindow.engine.canComeBack)

    _ = fixture.host.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
    let reopened = try #require(
      fixture.host.contexts.values.first { $0.id != mainWindow.id && $0.id != popupWindow.id })
    let urls = reopened.store.session.spaces.flatMap { $0.tabs.map(\.url.absoluteString) }
    #expect(urls.contains("https://example.com/main-49"))
    #expect(!urls.contains("https://accounts.example.com/signin"))
  }

  @Test func failedRestoreOfFinishingClosingWindowPreservesSnapshotAsClosedWindow() throws {
    let fixture = try QuitWorkspaceFixture()
    defer { fixture.cleanUp() }
    let closing = try #require(fixture.host.contexts.values.first)
    closing.store.perform(.open(URL(string: "https://example.com/must-not-lose")!))

    // Put the window in finishingClosingContext state (hasLeftScreen, !canComeBack).
    closing.engine.offScreen.since = .now
    closing.engine.liveTabs.removeAll()
    #expect(closing.engine.hasLeftScreen && !closing.engine.canComeBack)

    // Force restoreWindow(snapshot) to throw when creating the replacement native window.
    fixture.runtime.failCreateWindow = true
    fixture.host.perform(.newWindow)
    #expect(fixture.host.lastError != nil)

    // Snapshot must be preserved as a closed regular window in memory and on disk.
    let savedURLs = fixture.workspace.lastClosedRegularWindowForAutoRestore?.session.spaces.flatMap
    {
      $0.tabs.map(\.url.absoluteString)
    }
    #expect(savedURLs?.contains("https://example.com/must-not-lose") == true)
    let diskURLs = fixture.file.loadLastClosedWindow()?.session.spaces.flatMap {
      $0.tabs.map(\.url.absoluteString)
    }
    #expect(diskURLs?.contains("https://example.com/must-not-lose") == true)

    // When the original closing window finishes teardown, the preserved record stays intact.
    fixture.runtime.onWindowClosed?(closing.nativeID, false)
    #expect(fixture.workspace.lastClosedRegularWindowForAutoRestore != nil)
  }

  @Test func mainWindowClosedWhilePopupStaysOpenRestoresOnNewWindowAndDockAfterPopupCloses()
    throws
  {
    let fixture = try QuitWorkspaceFixture()
    defer { fixture.cleanUp() }
    let mainWindow = try #require(fixture.host.contexts.values.first)
    let profileID = mainWindow.store.session.selectedSpace.profileID.uuidString
    let popupNative = try #require(
      fixture.runtime.onWindowRequest?(profileID, "popup", true, nil))
    let popupWindow = try #require(
      fixture.host.contexts.values.first { $0.nativeID == popupNative })

    for index in 1...49 {
      mainWindow.store.perform(.open(URL(string: "https://example.com/main-\(index)")!))
    }
    popupWindow.store.perform(.open(URL(string: "https://accounts.example.com/signin")!))

    // Close the 49-tab main window while the sign-in popup is still open.
    fixture.runtime.onWindowClosed?(mainWindow.nativeID, false)
    #expect(fixture.workspace.lastClosedRegularWindowForAutoRestore != nil)

    // Command-N while only the popup is open must restore the 49-tab regular window.
    fixture.host.perform(.newWindow)
    let restoredViaCmdN = try #require(
      fixture.host.contexts.values.first { $0.id != popupWindow.id })
    let cmdNURLs = restoredViaCmdN.store.session.spaces.flatMap(\.tabs).map(\.url.absoluteString)
    #expect(cmdNURLs.contains("https://example.com/main-49"))

    // Close the regular window again, then close the popup, then reopen via Dock.
    fixture.runtime.onWindowClosed?(restoredViaCmdN.nativeID, false)
    fixture.runtime.onWindowClosed?(popupWindow.nativeID, false)
    #expect(fixture.host.contexts.isEmpty)

    _ = fixture.host.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
    let restoredViaDock = try #require(fixture.host.contexts.values.first)
    let dockURLs = restoredViaDock.store.session.spaces.flatMap(\.tabs).map(\.url.absoluteString)
    #expect(dockURLs.contains("https://example.com/main-1"))
    #expect(dockURLs.contains("https://example.com/main-49"))
    #expect(!dockURLs.contains("https://accounts.example.com/signin"))
  }

  @Test func normalRequestedWindowWithOneOrFortyTabsRestoresOnDock() throws {
    let fixture = try QuitWorkspaceFixture()
    defer { fixture.cleanUp() }
    let initial = try #require(fixture.host.contexts.values.first)
    let profileID = initial.store.session.selectedSpace.profileID.uuidString
    fixture.runtime.onWindowClosed?(initial.nativeID, false)

    // 1. "normal" requested window with 1 tab -> close -> Dock -> restored!
    let nativeOne = try #require(
      fixture.runtime.onWindowRequest?(profileID, "normal", true, nil))
    let winOne = try #require(fixture.host.contexts.values.first { $0.nativeID == nativeOne })
    winOne.store.perform(.open(URL(string: "https://example.com/shift-click-one")!))
    #expect(!fixture.host.isPopup(winOne))
    fixture.runtime.onWindowClosed?(winOne.nativeID, false)
    _ = fixture.host.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
    let restoredOne = try #require(fixture.host.contexts.values.first)
    let oneURLs = restoredOne.store.session.spaces.flatMap(\.tabs).map(\.url.absoluteString)
    #expect(oneURLs.contains("https://example.com/shift-click-one"))

    // 2. "normal" requested window with 40 tabs -> close -> Dock -> all 40 tabs restored!
    fixture.runtime.onWindowClosed?(restoredOne.nativeID, false)
    let nativeForty = try #require(
      fixture.runtime.onWindowRequest?(profileID, "normal", true, nil))
    let winForty = try #require(fixture.host.contexts.values.first { $0.nativeID == nativeForty })
    for index in 1...40 {
      winForty.store.perform(.open(URL(string: "https://example.com/shift-\(index)")!))
    }
    fixture.runtime.onWindowClosed?(winForty.nativeID, false)
    _ = fixture.host.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
    let restoredForty = try #require(fixture.host.contexts.values.first)
    let fortyURLs = restoredForty.store.session.spaces.flatMap(\.tabs).map(\.url.absoluteString)
    #expect(fortyURLs.contains("https://example.com/shift-1"))
    #expect(fortyURLs.contains("https://example.com/shift-40"))
  }

  @Test func popupWithOneTabIsNotRecordedWhilePopupWithFiveTabsIsRecordedAndRestored() throws {
    let fixture = try QuitWorkspaceFixture()
    defer { fixture.cleanUp() }
    let initial = try #require(fixture.host.contexts.values.first)
    let profileID = initial.store.session.selectedSpace.profileID.uuidString
    fixture.runtime.onWindowClosed?(initial.nativeID, false)
    fixture.workspace.saveLastClosedWindow(nil)

    // 3. "popup" type with 1 tab -> close -> NOT recorded!
    let nativeSmall = try #require(
      fixture.runtime.onWindowRequest?(profileID, "popup", true, nil))
    let smallPopup = try #require(
      fixture.host.contexts.values.first { $0.nativeID == nativeSmall })
    smallPopup.store.perform(.open(URL(string: "https://accounts.example.com/oauth")!))
    #expect(fixture.host.isPopup(smallPopup))
    fixture.runtime.onWindowClosed?(smallPopup.nativeID, false)
    #expect(fixture.workspace.closedWindows.isEmpty)

    // 4. "popup" type filled with 5 ordinary tabs -> close -> RECORDED and restored on Dock!
    let nativeFull = try #require(
      fixture.runtime.onWindowRequest?(profileID, "popup", true, nil))
    let fullPopup = try #require(
      fixture.host.contexts.values.first { $0.nativeID == nativeFull })
    for index in 1...5 {
      fullPopup.store.perform(.open(URL(string: "https://example.com/popup-tab-\(index)")!))
    }
    #expect(!fixture.host.isPopup(fullPopup))
    fixture.runtime.onWindowClosed?(fullPopup.nativeID, false)
    #expect(fixture.workspace.lastClosedRegularWindowForAutoRestore != nil)

    _ = fixture.host.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
    let restored = try #require(fixture.host.contexts.values.first)
    let urls = restored.store.session.spaces.flatMap(\.tabs).map(\.url.absoluteString)
    #expect(urls.contains("https://example.com/popup-tab-1"))
    #expect(urls.contains("https://example.com/popup-tab-5"))
  }
}

@MainActor
private final class QuitWorkspaceFixture {
  let root = FileManager.default.temporaryDirectory.appending(path: "quit-\(UUID())")
  let file: WorkspaceFile
  let workspace: BrowserWorkspaceStore
  let runtime = WorkspaceQuitRuntime()
  let host: NativeBrowserHost

  init(additionalWindow: Bool = false) throws {
    file = WorkspaceFile(
      url: root.appending(path: "workspace.json"),
      legacySessionURL: root.appending(path: "session.json"))
    var session = BrowserSession.fresh()
    let opened = session.open(URL(string: "https://example.com/pin")!)
    let pin = try #require(opened)
    session.togglePin(pin)
    _ = session.open(URL(string: "https://example.com/ordinary")!)
    workspace = try BrowserWorkspaceStore(file: file, initialSession: session)
    if additionalWindow {
      let window = try workspace.newWindow(from: workspace.workspace.focusedWindowID)
      workspace.stores[window]?.perform(.open(URL(string: "https://example.com/second-window")!))
    }
    host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
      presentation: .hiddenProbe, usesPrimaryWindow: false)
    try host.restore()
    for context in host.contexts.values {
      for tab in context.store.session.spaces.flatMap(\.tabs) {
        context.engine.liveTabs.insert(tab.id)
        runtime.tabWindows[tab.id.uuidString] = context.nativeID
        runtime.tabProfiles[tab.id.uuidString] =
          context.store.session.profileID(forTabID: tab.id)?.uuidString
        #expect(host.events.router.bindTab(tab.id.uuidString, windowID: context.nativeID))
      }
    }
    #expect(workspace.persistSnapshot())
  }

  func report(_ tab: UUID, _ url: String, _ title: String, loading: Bool, back: Bool = false) {
    runtime.onTabChanged?(tab.uuidString, url, title, loading, back, false)
  }

  /// The engine asks the selected page's beforeunload question, as it does during a quit.
  func requestBeforeUnload(in context: NativeBrowserContext, id: String = "quit-prompt")
    -> JavaScriptDialogRequest?
  {
    requestBeforeUnload(in: context.store, windowID: context.nativeID, id: id)
  }

  func requestBeforeUnload(in store: BrowserStore, windowID: String, id: String = "quit-prompt")
    -> JavaScriptDialogRequest?
  {
    guard let tab = store.session.selectedPage?.tab else { return nil }
    runtime.onJavaScriptDialogRequest?([
      "schemaVersion": 1, "id": id, "windowID": windowID,
      "profileID": store.session.selectedSpace.profileID.uuidString,
      "tabID": tab.id.uuidString, "pageURL": tab.url.absoluteString,
      "origin": "https://example.com", "dialogType": "beforeUnload", "message": "",
      "defaultPrompt": "",
    ])
    guard case .javascriptDialog(let request) = store.sheet, request.id == id else {
      return nil
    }
    return request
  }

  func cleanUp() {
    host.detach()
    for window in runtime.windows.values { window.close() }
    try? FileManager.default.removeItem(at: root)
  }
}

private final class WorkspaceQuitRuntime: ARCShaarRuntime, @unchecked Sendable {
  var windows: [String: NSWindow] = [:]
  var tabWindows: [String: String] = [:]
  var tabProfiles: [String: String] = [:]
  var createdWindowIDs: [String] = []
  var closedWindowIDs: [String] = []
  var reportsWindowsOpen = true
  var cancelQuit = false
  /// The quit waits, as Chromium does while a page's beforeunload question is open.
  var holdsQuit = false
  var supportsQuitOptions = true
  var quitCount = 0
  var quitsWithoutPrompts = 0
  var dialogReplies: [Bool] = []
  nonisolated(unsafe) var quittingForTest = false
  override var isQuitting: Bool { quittingForTest }
  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {}
  nonisolated(unsafe) var failCreateWindow = false
  override func createWindowID(_ windowID: String) throws {
    if failCreateWindow { throw WorkspaceError.invalidState }
    MainActor.assumeIsolated {
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720),
        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      windows[windowID] = window
      createdWindowIDs.append(windowID)
    }
  }
  override func closeWindowID(_ windowID: String) -> Bool {
    closedWindowIDs.append(windowID)
    return true
  }
  override func isWindowOpenID(_ windowID: String) -> Bool {
    reportsWindowsOpen && windows[windowID] != nil
  }
  override func window(forID windowID: String) -> NSWindow? { windows[windowID] }
  override func hostView(forWindowID windowID: String) -> NSView? {
    MainActor.assumeIsolated { windows[windowID]?.contentView }
  }
  override func windowID(forTabID tabID: String) -> String? { tabWindows[tabID] }
  override func profileID(forTabID tabID: String) -> String? { tabProfiles[tabID] }
  override func quit() {
    MainActor.assumeIsolated {
      quitCount += 1
      // The engine refuses a second quit request while one is in progress.
      guard !quittingForTest else { return }
      reportQuit()
    }
  }

  override func quitWithoutBeforeUnloadPrompts() -> Bool {
    guard supportsQuitOptions else { return false }
    MainActor.assumeIsolated { quitsWithoutPrompts += 1 }
    return true
  }

  override func resolveJavaScriptDialogRequestID(
    _ requestID: String, accepted: Bool, input: String?
  ) {
    MainActor.assumeIsolated { dialogReplies.append(accepted) }
  }

  func cancelHeldQuit() {
    MainActor.assumeIsolated {
      quittingForTest = false
      onQuitCancelled?()
    }
  }

  /// The engine reports a quit it received directly, such as Sparkle's quit event.
  func reportQuit() {
    MainActor.assumeIsolated {
      quittingForTest = true
      onQuitRequested?()
      if holdsQuit { return }
      if cancelQuit {
        quittingForTest = false
        onQuitCancelled?()
        return
      }
      for tab in Array(tabWindows.keys) {
        onTabChanged?(tab, "about:blank", "", false, false, false)
        if let owner = tabWindows.removeValue(forKey: tab) {
          onTabClosed?(tab, owner)
        }
      }
      // Quit intent belongs to the app even when an individual native close
      // arrives without the engine's quitting flag.
      for window in windows.keys { onWindowClosed?(window, false) }
    }
  }
}
