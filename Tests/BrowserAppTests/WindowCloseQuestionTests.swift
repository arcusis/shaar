// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Testing
import WebKit

@testable import ArcusisBrowser

/// Pages ask whether to leave them before their window closes. The windows are never on screen.
@Suite(.serialized) @MainActor
struct WindowCloseQuestionTests {
  enum Way: CaseIterable { case command, redButton }

  @Test(arguments: Way.allCases)
  func aWindowWithoutQuestionsClosesAndKeepsItsTabs(way: Way) async throws {
    let fixture = try await Fixture(pages: 3)
    defer { fixture.cleanUp() }
    let front = fixture.front
    fixture.close(way)
    #expect(await fixture.reaches { fixture.runtime.closedWindows == [fixture.context.nativeID] })
    // A page that has not ended would run on without its window.
    #expect(fixture.runtime.pagesAtClose == 0)
    #expect(fixture.context.store.session.selectedSpace.tabs.map(\.id) == fixture.tabs)
    #expect(fixture.front == front)
    #expect(await fixture.reaches { fixture.host.contexts.isEmpty })
  }

  @Test func whenThePageInFrontStaysNothingElseEnds() async throws {
    let fixture = try await Fixture(pages: 3)
    defer { fixture.cleanUp() }
    let front = fixture.front
    fixture.runtime.asking = [front]
    for way in Way.allCases {
      fixture.close(way)
      #expect(await fixture.reaches { fixture.question == front })
      fixture.answer(leave: false)
      await fixture.settle()
      #expect(fixture.runtime.ended.isEmpty)
      #expect(fixture.runtime.closedWindows.isEmpty)
      #expect(fixture.question == nil)
    }

    // The window works: it opens a tab and closes it, and the page asks again.
    fixture.context.store.perform(.open(URL(string: "https://later.example/")!))
    let later = fixture.front
    #expect(await fixture.reaches { fixture.runtime.tabWindows[later.uuidString] != nil })
    fixture.context.store.closeTab(later)
    #expect(await fixture.reaches { !fixture.sessionTabs.contains(later) })
    fixture.close(.redButton)
    #expect(await fixture.reaches { fixture.question == front })
    fixture.answer(leave: true)
    #expect(await fixture.reaches { !fixture.runtime.closedWindows.isEmpty })
    #expect(fixture.runtime.pagesAtClose == 0)
    #expect(fixture.sessionTabs == fixture.tabs)
  }

  /// The page was asked because its tab moves to the macOS web engine. The window goes first.
  @Test func aTabThatChangesItsEngineEndsWithItsWindow() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let (engine, front) = (fixture.context.engine, fixture.front)
    let player = try #require(URL(string: "https://player.example/"))
    fixture.context.store.preferences.openSiteInWebKit(
      player, profileID: fixture.context.store.session.selectedSpace.profileID)
    fixture.runtime.asking = [front]
    #expect(engine.navigateCurrentPage(to: player))
    #expect(await fixture.reaches { fixture.question == front })
    #expect(engine.tabEngines[front]?.move != nil)
    fixture.close(.redButton)
    #expect(engine.windowClose.leaving.contains(front))
    fixture.answer(leave: true)
    #expect(await fixture.reaches { !fixture.runtime.closedWindows.isEmpty })
    #expect(engine.tabEngines[front]?.move == nil)
    #expect(engine.webKitTabs.ids.isEmpty)
    #expect(fixture.sessionTabs == fixture.tabs)
  }

  @Test func aPageBehindComesToTheFrontWithItsQuestion() async throws {
    let fixture = try await Fixture(pages: 3)
    defer { fixture.cleanUp() }
    let (front, behind) = (fixture.front, fixture.tabs[0])
    fixture.context.engine.tabsMutedByUser = [front]
    fixture.runtime.asking = [behind]
    fixture.close(.command)
    #expect(await fixture.reaches { fixture.question == behind })
    #expect(fixture.front == behind)
    fixture.answer(leave: false)
    await fixture.settle()
    #expect(fixture.runtime.closedWindows.isEmpty)
    #expect(fixture.front == behind)
    #expect(fixture.runtime.tabWindows[behind.uuidString] != nil)
    #expect(fixture.sessionTabs == fixture.tabs)

    // The page that ended without a question opens again, muted as before.
    #expect(!fixture.context.engine.liveTabs.contains(front))
    fixture.context.store.selectPage(front)
    #expect(await fixture.reaches { fixture.context.engine.liveTabs.contains(front) })
    #expect(fixture.context.engine.tabsMutedByUser == [front])

    // After Leave the window closes and remembers the page that was in front.
    fixture.close(.command)
    #expect(await fixture.reaches { fixture.question == behind })
    fixture.answer(leave: true)
    #expect(await fixture.reaches { !fixture.runtime.closedWindows.isEmpty })
    #expect(fixture.front == front)
    #expect(fixture.sessionTabs == fixture.tabs)
    #expect(fixture.runtime.pagesAtClose == 0)
  }

  @Test func oneStayEndsTheOtherQuestionsAndKeepsTheirPages() async throws {
    let fixture = try await Fixture(pages: 4)
    defer { fixture.cleanUp() }
    fixture.runtime.asking = Set(fixture.tabs.dropLast())
    fixture.close(.command)
    #expect(await fixture.reaches { fixture.context.store.leaveQuestions.count == 3 })
    // The engine makes another page active whenever one ends. The question's page stays in front.
    let shown = try #require(fixture.question)
    let other = try #require(fixture.tabs.first { $0 != shown })
    fixture.runtime.onTabActivated?(other.uuidString, fixture.profile)
    #expect(fixture.front == shown)
    fixture.answer(leave: false)
    await fixture.settle()
    #expect(fixture.question == nil)
    #expect(fixture.context.store.leaveQuestions.isEmpty)
    #expect(fixture.runtime.ended == [fixture.tabs[3]])
    #expect(fixture.runtime.closedWindows.isEmpty)
  }

  @Test func aPageThatAsksAfterTheStayIsKeptWithoutAQuestion() async throws {
    let fixture = try await Fixture(pages: 3)
    defer { fixture.cleanUp() }
    let late = fixture.tabs[0]
    fixture.runtime.asking = [fixture.tabs[1]]
    fixture.runtime.silent = [late]
    fixture.close(.command)
    #expect(await fixture.reaches { fixture.question == fixture.tabs[1] })
    fixture.answer(leave: false)
    fixture.runtime.ask(late.uuidString)
    #expect(await fixture.reaches { fixture.runtime.replies == [false, false] })
    #expect(fixture.question == nil)
    #expect(fixture.sessionTabs == fixture.tabs)
  }

  /// The engine keeps a page without a word when eight others ask.
  @Test func moreThanEightPagesCanAsk() async throws {
    let fixture = try await Fixture(pages: 9)
    defer { fixture.cleanUp() }
    fixture.runtime.asking = Set(fixture.tabs)
    fixture.close(.command)
    for _ in fixture.tabs {
      #expect(await fixture.reaches { fixture.question != nil })
      fixture.answer(leave: true)
    }
    #expect(await fixture.reaches { !fixture.runtime.closedWindows.isEmpty })
    #expect(fixture.runtime.ended.count == 9)
  }

  @Test func onlyTheWindowThatClosesIsAsked() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let otherID = try fixture.host.newWindow(from: fixture.context.id)
    let other = try #require(fixture.host.contexts[otherID])
    other.store.perform(.open(URL(string: "https://other.example/")!))
    let page = try #require(other.store.session.selectedPage?.tab.id)
    #expect(await fixture.reaches { fixture.runtime.tabWindows[page.uuidString] != nil })
    fixture.runtime.asking = [page]
    fixture.close(.redButton)
    #expect(await fixture.reaches { fixture.runtime.closedWindows == [fixture.context.nativeID] })
    #expect(!fixture.runtime.ended.contains(page))
    #expect(other.store.sheet == nil)
  }

  @Test func theRedButtonOfAMiniWindowAsksItsPage() async throws {
    let fixture = try await Fixture(pages: 1)
    defer { fixture.cleanUp() }
    fixture.host.perform(.newMiniWindow)
    let mini = try #require(fixture.host.miniWindows.values.first)
    mini.engine.windowClosePatience = .seconds(3600)
    mini.store.perform(.open(URL(string: "https://mini.example/")!))
    let page = try #require(mini.store.session.selectedPage?.tab.id)
    #expect(await fixture.reaches { fixture.runtime.tabWindows[page.uuidString] != nil })
    fixture.runtime.asking = [page]
    for leave in [false, true] {
      mini.window.performClose(nil)
      #expect(await fixture.reaches { mini.store.leaveQuestions.count == 1 })
      #expect(fixture.runtime.closedWindows.isEmpty)
      let question = try #require(mini.store.leaveQuestions.first)
      mini.store.resolveJavaScriptDialog(question.id, accepted: leave, input: nil)
      await fixture.settle()
      #expect(mini.store.session.selectedPage?.tab.id == page)
    }
    #expect(await fixture.reaches { !fixture.runtime.closedWindows.isEmpty })
    #expect(fixture.runtime.closedWindows == [mini.engine.windowID])
    #expect(fixture.runtime.pagesAtClose == 0)
    fixture.runtime.onWindowClosed?(mini.engine.windowID, false)
    #expect(fixture.host.miniWindows.isEmpty)
    #expect(fixture.context.store.session.closedTabs.last?.tab.url.host == "mini.example")
  }

  @Test func aCancelledQuitLeavesTheWindowAsBefore() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let (front, behind) = (fixture.front, fixture.tabs[0])
    fixture.runtime.asking = [front]
    fixture.close(.command)
    #expect(await fixture.reaches { fixture.question == front })
    fixture.runtime.isQuittingNow = true
    fixture.answer(leave: true)
    #expect(await fixture.reaches { fixture.runtime.ended == [front] })
    await fixture.settle()
    #expect(fixture.runtime.closedWindows.isEmpty)
    fixture.runtime.isQuittingNow = false
    fixture.runtime.onQuitCancelled?()
    #expect(await fixture.reaches { fixture.context.engine.liveTabs == [front, behind] })
    #expect(fixture.front == front)
  }

  /// The question names only the site, so the user has to see which page asks.
  @Test(arguments: [false, true])
  func theQuestionOfAQuitBringsItsPageToTheFront(leave: Bool) async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let (store, runtime, front) = (fixture.context.store, fixture.runtime, fixture.front)
    let (space, other) = (store.session.selectedSpaceID, try #require(store.session.spaces.last).id)
    #expect(space != other)
    store.perform(.space(other))
    store.perform(.open(URL(string: "https://asks.example/")!))
    let asks = fixture.front
    #expect(await fixture.reaches { runtime.tabWindows[asks.uuidString] != nil })
    store.perform(.space(space))
    #expect(fixture.front == front)

    runtime.isQuittingNow = true
    runtime.onQuitRequested?()
    runtime.ask(asks.uuidString)
    #expect(await fixture.reaches { fixture.question == asks })
    await fixture.settle()
    #expect(fixture.front == asks && store.session.selectedSpaceID == other)
    #expect(runtime.activated.last == asks.uuidString)

    fixture.answer(leave: leave)
    if leave {
      runtime.onWindowClosed?(fixture.context.nativeID, true)
    } else {
      runtime.isQuittingNow = false
      runtime.onQuitCancelled?()
    }
    await fixture.settle()
    #expect(fixture.front == (leave ? front : asks))
  }

  /// A page of the macOS web engine is no page of Chromium, which shows the one that asks.
  @Test(arguments: [false, true])
  func theQuestionOfAQuitComesOverAPageOfTheMacOSWebEngine(leave: Bool) async throws {
    let fixture = try await Fixture(pages: 1)
    defer { fixture.cleanUp() }
    let (store, runtime, asks) = (fixture.context.store, fixture.runtime, fixture.front)
    let view = try fixture.openWebKitPage()
    let front = fixture.front
    await fixture.settle()
    #expect(front != asks && fixture.context.engine.liveTabs == [asks])
    runtime.activated = []

    runtime.isQuittingNow = true
    runtime.onQuitRequested?()
    runtime.ask(asks.uuidString)
    #expect(await fixture.reaches { fixture.question == asks })
    await fixture.settle()
    #expect(fixture.front == asks && runtime.activated == [asks.uuidString])

    fixture.answer(leave: leave)
    if leave {
      runtime.onWindowClosed?(fixture.context.nativeID, true)
    } else {
      runtime.isQuittingNow = false
      runtime.onQuitCancelled?()
    }
    await fixture.settle()
    #expect(fixture.front == (leave ? front : asks))
    #expect((view.emptied == 1) == leave)
    #expect(store.session.page(forTabID: front) != nil)
  }

  /// The user closes the tab of a page that takes long. The window waits only for the others.
  @Test(arguments: [true, false])
  func aTabThatIsClosedMeanwhileDoesNotHoldTheWindow(inFront: Bool) async throws {
    let fixture = try await Fixture(pages: 3)
    defer { fixture.cleanUp() }
    let slow = inFront ? fixture.front : fixture.tabs[0]
    fixture.runtime.silent = [slow]
    fixture.close(.redButton)
    #expect(await fixture.reaches { fixture.waitsOnly(for: slow) })
    fixture.context.store.closeTab(slow)
    fixture.runtime.end(slow.uuidString)
    #expect(await fixture.reaches { !fixture.runtime.closedWindows.isEmpty })
    #expect(fixture.runtime.pagesAtClose == 0)
    #expect(fixture.sessionTabs == fixture.tabs.filter { $0 != slow })
  }

  @Test func aStayInATabThatIsClosedMeanwhileKeepsTheWindow() async throws {
    let fixture = try await Fixture(pages: 3)
    defer { fixture.cleanUp() }
    let slow = fixture.tabs[0]
    fixture.runtime.silent = [slow]
    fixture.close(.redButton)
    #expect(await fixture.reaches { fixture.waitsOnly(for: slow) })
    fixture.context.store.closeTab(slow)
    fixture.runtime.ask(slow.uuidString)
    #expect(await fixture.reaches { fixture.question == slow })
    #expect(fixture.front == slow)
    fixture.answer(leave: false)
    await fixture.settle()
    #expect(fixture.context.engine.windowClose.close == nil)
    #expect(fixture.context.engine.windowClose.ended.isEmpty)
    #expect(fixture.sessionTabs == fixture.tabs)
  }

  /// With developer tools open, the engine waits without end for a page that hangs.
  @Test func aPageThatHangsDoesNotHoldTheWindow() async throws {
    let fixture = try await Fixture(pages: 3)
    defer { fixture.cleanUp() }
    let (hangs, asks) = (fixture.front, fixture.tabs[0])
    fixture.context.engine.windowClosePatience = .milliseconds(20)
    fixture.runtime.silent = [hangs]
    fixture.runtime.asking = [asks]
    fixture.close(.redButton)
    #expect(await fixture.reaches { fixture.question == asks })
    // The user can take any time to answer.
    try await Task.sleep(for: .milliseconds(100))
    #expect(!fixture.windowIsGone)
    fixture.answer(leave: true)
    #expect(await fixture.reaches { fixture.windowIsGone })
    #expect(fixture.runtime.ended.contains(asks))
    #expect(fixture.front == hangs)
    #expect(fixture.sessionTabs == fixture.tabs)
  }

  @Test func aPageThatCrashesDoesNotHoldTheWindow() async throws {
    let fixture = try await Fixture(pages: 3)
    defer { fixture.cleanUp() }
    let crashes = fixture.tabs[0]
    fixture.runtime.silent = [crashes]
    fixture.close(.command)
    #expect(await fixture.reaches { fixture.waitsOnly(for: crashes) })
    fixture.runtime.silent = []
    fixture.runtime.onRendererGone?(crashes.uuidString, fixture.profile, "crashed", 5)
    #expect(await fixture.reaches { !fixture.runtime.closedWindows.isEmpty })
    #expect(fixture.sessionTabs == fixture.tabs)
  }

  @Test func aPageThatEndedWithItsWindowDidNotFail() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    fixture.runtime.reportsProcessEnd = true
    fixture.runtime.asking = [fixture.tabs[0]]
    fixture.close(.command)
    #expect(await fixture.reaches { fixture.question == fixture.tabs[0] })
    fixture.answer(leave: false)
    await fixture.settle()
    #expect(fixture.context.store.rendererFailures.isEmpty)
    #expect(fixture.runtime.told == [fixture.tabs[1], fixture.tabs[0]])
  }

  /// The engine refused the ninth page. Later its own question must reach the user.
  @Test func aRefusedPageCanAskSomeTimeAfterTheStay() async throws {
    let fixture = try await Fixture(pages: 10)
    defer { fixture.cleanUp() }
    fixture.context.engine.windowClosePatience = .milliseconds(20)
    fixture.runtime.asking = Set(fixture.tabs.dropLast())
    fixture.close(.command)
    #expect(await fixture.reaches { fixture.context.store.leaveQuestions.count == 8 })
    fixture.answer(leave: false)
    let refused = try #require(fixture.context.engine.windowClose.leaving.first)
    #expect(await fixture.reaches { fixture.context.engine.windowClose.leaving.isEmpty })
    fixture.runtime.ask(refused.uuidString)
    #expect(await fixture.reaches { fixture.context.store.leaveQuestions.count == 1 })
  }

  @Test func theProfileOfAPageIsDeletedWithoutAQuestion() async throws {
    let fixture = try await Fixture(pages: 3)
    defer { fixture.cleanUp() }
    let front = fixture.front
    fixture.runtime.asking = Set(fixture.tabs)
    fixture.context.store.closeTab(front)
    #expect(await fixture.reaches { fixture.question == front })
    let profile = fixture.context.store.session.selectedSpace.profileID
    await fixture.context.engine.prepareForProfileDeletion(profile)
    #expect(fixture.question == nil)
    #expect(!fixture.runtime.replies.contains(false))
    #expect(Set(fixture.runtime.ended) == Set(fixture.tabs))
  }

  /// What the macOS web engine saved is no part of the folder that Chromium deletes.
  @Test func theDataOfTheMacOSWebEngineGoesWithItsProfile() async throws {
    let fixture = try await Fixture(pages: 1)
    defer { fixture.cleanUp() }
    let settings = try #require(fixture.host.settingsController?.state)
    let deleted = fixture.context.store.session.selectedSpace.profileID
    let kept = try #require(settings.profiles.first { $0.id != deleted }).id
    try await saveWebKitCookies(forProfiles: [deleted, kept])

    try await settings.deleteProfile(deleted, movingSpacesTo: kept)
    #expect(fixture.runtime.deletedProfiles == [deleted.uuidString])
    try await removeDeletedWebKitStores(noting: fixture.host.preferences) { $0 == kept }
    let saved = await WKWebsiteDataStore.allDataStoreIdentifiers
    #expect(!saved.contains(deleted))
    #expect(saved.contains(kept))

    fixture.host.preferences.updateWebKit { $0.storesToRemove = [kept] }
    try await removeDeletedWebKitStores(noting: fixture.host.preferences) { _ in false }
  }

  /// The engine deletes no profile that still has a page or a window.
  @Test func aMiniWindowDoesNotStopTheDeletionOfItsProfile() async throws {
    let fixture = try await Fixture(pages: 1)
    defer { fixture.cleanUp() }
    fixture.host.perform(.newMiniWindow)
    let mini = try #require(fixture.host.miniWindows.values.first)
    mini.store.perform(.open(URL(string: "https://mini.example/")!))
    let page = try #require(mini.store.session.selectedPage?.tab.id)
    #expect(await fixture.reaches { fixture.runtime.tabWindows[page.uuidString] != nil })
    fixture.runtime.asking = [page]
    let settings = try #require(fixture.host.settingsController?.state)
    let other = try #require(settings.profiles.first { $0.id != mini.profileID })
    let deletion = Task {
      try await settings.deleteProfile(mini.profileID, movingSpacesTo: other.id)
    }
    #expect(await fixture.reaches { fixture.runtime.closedWindows == [mini.engine.windowID] })
    #expect(fixture.runtime.deletedProfiles.isEmpty)
    fixture.runtime.onWindowClosed?(mini.engine.windowID, false)
    try await deletion.value
    #expect(fixture.runtime.deletedProfiles == [mini.profileID.uuidString])
    #expect(fixture.runtime.pagesAtClose == 0)
    #expect(fixture.host.miniWindows.isEmpty)
    #expect(mini.store.leaveQuestions.isEmpty)
    #expect(!settings.profiles.contains { $0.id == mini.profileID })
  }
}

@MainActor
private final class Fixture {
  let root = FileManager.default.temporaryDirectory.appending(path: "window-close-\(UUID())")
  let runtime = AskingRuntime()
  let host: NativeBrowserHost
  let context: NativeBrowserContext
  private(set) var tabs: [UUID] = []

  init(pages: Int) async throws {
    _ = NSApplication.shared
    host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime),
      workspace: try BrowserWorkspaceStore(
        file: WorkspaceFile(
          url: root.appending(path: "workspace.json"),
          legacySessionURL: root.appending(path: "session.json")),
        initialSession: .fresh()),
      presentation: .visible, usesPrimaryWindow: false, keyWindow: { nil },
      screens: { [NSRect(x: 0, y: 0, width: 1600, height: 1000)] },
      deferReveal: { _ in })
    try host.restore()
    context = try #require(host.contexts.values.first)
    // Only the tests about this time may reach it, however slow the Mac is.
    context.engine.windowClosePatience = .seconds(3600)
    for number in 0..<pages {
      context.store.perform(.open(URL(string: "https://page\(number).example/")!))
      let tab = front
      #expect(await reaches { runtime.tabWindows[tab.uuidString] != nil })
    }
    tabs = sessionTabs
    #expect(context.engine.liveTabs == Set(tabs) && tabs.count == pages)
  }

  /// Opens a tab in front whose page WebKit has.
  func openWebKitPage() throws -> FullscreenView {
    let address = try #require(URL(string: "https://player.example/"))
    let opened = context.store.session.open(address)
    let tab = try #require(opened)
    let view = FullscreenView(state: .notInFullscreen)
    context.engine.webKitTabs.add(
      WebKitPage(
        tabID: tab, profileID: context.store.session.selectedSpace.profileID, address: address,
        view: view))
    context.store.save()
    return view
  }

  var front: UUID { context.store.session.selectedPage!.tab.id }
  var profile: String { context.store.session.selectedSpace.profileID.uuidString }
  var sessionTabs: [UUID] { context.store.session.selectedSpace.tabs.map(\.id) }

  /// The page whose question is on screen.
  var question: UUID? {
    guard case .javascriptDialog(let dialog) = context.store.sheet else { return nil }
    return dialog.tabID
  }

  func close(_ way: WindowCloseQuestionTests.Way) {
    switch way {
    case .command:
      context.store.launcherActions?.run(BrowserMenuCommand.closeWindow.rawValue)
    case .redButton: context.window.performClose(nil)
    }
  }

  func answer(leave: Bool) {
    guard case .javascriptDialog(let dialog) = context.store.sheet else { return }
    context.store.resolveJavaScriptDialog(dialog.id, accepted: leave, input: nil)
  }

  /// Whether the state is reached. Counts looks and not time: other tests can hold the main thread
  /// for a minute, and nothing here goes on meanwhile.
  func reaches(_ state: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<2_000 {
      if state() { return true }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return state()
  }

  /// Lets everything run that is waiting for the main thread, and what follows from it.
  func settle() async {
    for _ in 0..<4 {
      await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }
  }

  func waitsOnly(for page: UUID) -> Bool { context.engine.windowClose.leaving == [page] }

  var windowIsGone: Bool { (context.window as? UnseenWindow)?.isGone == true }

  func cleanUp() {
    host.detach()
    for window in runtime.windows.values { window.close() }
    try? FileManager.default.removeItem(at: root)
  }
}

private final class UnseenWindow: NSWindow {
  override func makeKeyAndOrderFront(_ sender: Any?) {}
  override func orderFront(_ sender: Any?) {}
  private(set) var isGone = false
  override func close() {
    isGone = true
    super.close()
  }
}

/// Ends a page as the engine does: at once, or after its question was answered with Leave.
private final class AskingRuntime: ARCShaarRuntime, @unchecked Sendable {
  static let openQuestions = 8
  var windows: [String: NSWindow] = [:]
  var tabWindows: [String: String] = [:]
  var tabProfiles: [String: String] = [:]
  var asking: Set<UUID> = []
  /// Pages that take their time and have not answered yet.
  var silent: Set<UUID> = []
  var ended: [UUID] = []
  var closedWindows: [String] = []
  var pagesAtClose: Int?
  var replies: [Bool] = []
  var reportsProcessEnd = false
  var deletedProfiles: [String] = []
  /// Pages that were told to end, once for each time.
  var told: [UUID] = []
  nonisolated(unsafe) var isQuittingNow = false
  private var questions: [String: String] = [:]

  override var isQuitting: Bool { isQuittingNow }
  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    completion(nil)
  }
  override func profileDataDirectory(forProfileID profileID: String) -> URL? {
    FileManager.default.temporaryDirectory.appending(path: "window-close-profile-\(profileID)")
  }
  @MainActor override func deleteEngineProfileID(
    _ profileID: String, completion: @escaping @MainActor (Error?) -> Void
  ) {
    guard !tabProfiles.values.contains(profileID) else {
      return completion(CocoaError(.featureUnsupported))
    }
    deletedProfiles.append(profileID)
    completion(nil)
  }
  override func createWindowID(_ windowID: String) throws {
    MainActor.assumeIsolated {
      let window = UnseenWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720),
        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      windows[windowID] = window
    }
  }
  override func isWindowOpenID(_ windowID: String) -> Bool { windows[windowID] != nil }
  override func window(forID windowID: String) -> NSWindow? { windows[windowID] }
  override func hostView(forWindowID windowID: String) -> NSView? {
    MainActor.assumeIsolated { windows[windowID]?.contentView }
  }
  override func closeWindowID(_ windowID: String) -> Bool {
    closedWindows.append(windowID)
    pagesAtClose = tabWindows.values.count { $0 == windowID }
    DispatchQueue.main.async { [self] in windows[windowID]?.close() }
    return true
  }
  override func windowID(forTabID tabID: String) -> String? { tabWindows[tabID] }
  override func profileID(forTabID tabID: String) -> String? { tabProfiles[tabID] }
  var activated: [String] = []
  override func activateTabID(_ tabID: String) { activated.append(tabID) }

  override func openTabID(
    _ tabID: String, profileID: String, windowID: String, url: String
  ) throws {
    tabWindows[tabID] = windowID
    tabProfiles[tabID] = profileID
    onTabChanged?(tabID, url, "Page", false, false, false)
  }

  override func closeTabID(_ tabID: String) {
    guard let id = UUID(uuidString: tabID), tabWindows[tabID] != nil, !silent.contains(id),
      !questions.values.contains(tabID)
    else { return }
    told.append(id)
    guard asking.contains(id) else {
      let profile = tabProfiles[tabID] ?? ""
      if reportsProcessEnd {
        MainActor.assumeIsolated { onRendererGone?(tabID, profile, "killed", 0) }
      }
      return end(tabID)
    }
    if questions.count < Self.openQuestions { ask(tabID) }
  }

  func ask(_ tabID: String) {
    let question = UUID().uuidString
    questions[question] = tabID
    DispatchQueue.main.async { [self] in
      guard tabWindows[tabID] != nil else { return }
      onJavaScriptDialogRequest?([
        "schemaVersion": 1, "id": question, "windowID": tabWindows[tabID] ?? "",
        "profileID": tabProfiles[tabID] ?? "", "tabID": tabID, "pageURL": "https://page.example/",
        "origin": "https://page.example", "dialogType": "beforeUnload", "message": "",
        "defaultPrompt": "",
      ])
    }
  }

  override func resolveJavaScriptDialogRequestID(
    _ requestID: String, accepted: Bool, input: String?
  ) {
    replies.append(accepted)
    guard let tabID = questions.removeValue(forKey: requestID), accepted else { return }
    end(tabID)
  }

  func end(_ tabID: String) {
    DispatchQueue.main.async { [self] in
      guard let window = tabWindows.removeValue(forKey: tabID), let id = UUID(uuidString: tabID)
      else { return }
      tabProfiles[tabID] = nil
      ended.append(id)
      onTabClosed?(tabID, window)
    }
  }
}
