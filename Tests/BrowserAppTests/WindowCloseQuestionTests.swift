// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Testing
import WebKit

@testable import ArcusisBrowser

#if !SHAAR_APPSTORE
  import ShaarAgentProtocol
#endif

/// Pages ask whether to leave them before their window closes. The windows are never on screen.
@Suite(.serialized) @MainActor
struct WindowCloseQuestionTests {
  enum Way: CaseIterable { case command, redButton }

  private static var isSanitizerRun: Bool {
    let environment = ProcessInfo.processInfo.environment
    return ["CI_SANITIZER", "ASAN_OPTIONS", "TSAN_OPTIONS"].contains {
      environment[$0].map { !$0.isEmpty } ?? false
    }
  }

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
    let late = Set(fixture.tabs.dropLast())
    await fixture.closeWithSlowPagesBehind(late)
    for page in late { fixture.runtime.ask(page.uuidString) }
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
    let (late, asks) = (fixture.tabs[0], fixture.tabs[1])
    await fixture.closeWithSlowPagesBehind([late, asks])
    fixture.runtime.ask(asks.uuidString)
    #expect(await fixture.reaches { fixture.question == asks })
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

  @Test(arguments: [false, true])
  func theRedButtonOfAMiniWindowAsksItsPage(changesWindow: Bool) async throws {
    let fixture = try await Fixture(pages: 1)
    defer { fixture.cleanUp() }
    fixture.host.perform(.newMiniWindow)
    let mini = try #require(fixture.host.miniWindows.values.first)
    mini.engine.windowClosePatience = .seconds(3600)
    mini.store.perform(.open(URL(string: "https://mini.example/")!))
    let page = try #require(mini.store.session.selectedPage?.tab.id)
    #expect(await fixture.reaches { fixture.runtime.tabWindows[page.uuidString] != nil })
    let window = try #require(mini.window as? UnseenWindow)
    window.isShown = true
    window.takeKeyboard()
    mini.engine.mayTakeKeyboard = { false }
    fixture.runtime.asking = [page]
    for leave in [false, true] {
      mini.window.pressRedButton()
      if changesWindow { window.loseKeyboard() }
      #expect(await fixture.reaches { mini.store.leaveQuestions.count == 1 })
      if changesWindow {
        #expect(mini.store.sheet == nil)
        #expect(mini.engine.offScreen.waits == page)
        window.takeKeyboard()
      }
      #expect(fixture.runtime.closedWindows.isEmpty)
      #expect(window.isShown && !mini.engine.hasLeftScreen)
      guard case .javascriptDialog(let question) = mini.store.sheet else {
        Issue.record("The Mini window queued the question without presenting it")
        return
      }
      #expect(question.tabID == page)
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

  @Test func aTabThatIsClosedWhileThePageInFrontAsksDoesNotComeBack() async throws {
    let fixture = try await Fixture(pages: 3)
    defer { fixture.cleanUp() }
    let (front, slow) = (fixture.front, fixture.tabs[0])
    fixture.runtime.asking = [front]
    fixture.runtime.silent = [slow]
    fixture.close(.redButton)
    #expect(await fixture.reaches { fixture.question == front })
    fixture.context.store.closeTab(slow)
    fixture.answer(leave: true)
    let engine = fixture.context.engine
    #expect(await fixture.reaches { engine.windowClose.told.contains(slow) })
    fixture.runtime.endNow(slow)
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
    var confirm: ((NSApplication.ModalResponse) -> Void)?
    fixture.context.engine.windowClose.ask = { _, _, answer in confirm = answer }
    fixture.runtime.silent = [hangs]
    fixture.runtime.asking = [asks]
    fixture.close(.redButton)
    #expect(await fixture.reaches { fixture.question == asks })
    // The user can take any time to answer.
    try await Task.sleep(for: .milliseconds(100))
    #expect(!fixture.windowIsGone)
    #expect(confirm == nil)
    fixture.answer(leave: true)
    #expect(await fixture.reaches { confirm != nil })
    #expect(!fixture.windowIsGone)
    confirm?(.alertFirstButtonReturn)
    #expect(await fixture.reaches { fixture.windowIsGone })
    #expect(fixture.runtime.ended.contains(asks))
    #expect(fixture.front == hangs)
    #expect(fixture.sessionTabs == fixture.tabs)
  }

  @Test func aSilentPageWaitsForTheKeyboardBeforeShowingTheWarning() async throws {
    let fixture = try await Fixture(pages: 1)
    defer { fixture.cleanUp() }
    let engine = fixture.context.engine
    engine.windowClosePatience = .milliseconds(20)
    engine.mayTakeKeyboard = { false }
    var confirm: ((NSApplication.ModalResponse) -> Void)?
    engine.windowClose.ask = { _, _, answer in confirm = answer }
    fixture.runtime.silent = [fixture.front]
    fixture.window.isShown = true
    let before = fixture.window.timesGivenKeyboard
    fixture.close(.command)
    #expect(!fixture.window.isShown)
    #expect(await fixture.reaches { fixture.window.isShown })
    #expect(confirm == nil && fixture.window.timesGivenKeyboard == before)
    fixture.window.takeKeyboard()
    #expect(await fixture.reaches { confirm != nil })
    confirm?(.alertSecondButtonReturn)
    #expect(engine.windowClose.close == nil && fixture.window.isShown)
    #expect(engine.liveTabs == [fixture.front])
  }

  @Test func aLateQuestionTakesPrecedenceOverClosingAnUnresponsivePage() async throws {
    let fixture = try await Fixture(pages: 1)
    defer { fixture.cleanUp() }
    let engine = fixture.context.engine
    engine.windowClosePatience = .milliseconds(20)
    var confirm: ((NSApplication.ModalResponse) -> Void)?
    engine.windowClose.ask = { _, _, answer in confirm = answer }
    let page = fixture.front
    fixture.runtime.silent = [page]
    fixture.close(.command)
    #expect(await fixture.reaches { confirm != nil })
    #expect(!fixture.windowIsGone)
    fixture.runtime.ask(page.uuidString)
    #expect(await fixture.reaches { fixture.question == page })
    // The completion of the withdrawn sheet may be delivered after the real question.
    confirm?(.alertFirstButtonReturn)
    #expect(!fixture.windowIsGone)
    fixture.answer(leave: false)
    await fixture.settle()
    #expect(engine.windowClose.close == nil)
    #expect(engine.liveTabs == [page])
    #expect(fixture.runtime.replies == [false])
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

  /// Each change of these builds the sidebar again, so with 100 pages it must not come 100 times.
  @Test func pagesThatEndWithTheirWindowAreForgottenTogether() async throws {
    let fixture = try await Fixture(pages: 4)
    defer { fixture.cleanUp() }
    let (engine, store) = (fixture.context.engine, fixture.context.store)
    let asks = fixture.tabs[0]
    fixture.runtime.silent = [asks]
    let changes = Changes()
    withObservationTracking {
      _ = (engine.pages, engine.favicons, engine.mediaAccess, engine.inspectors)
      _ = (engine.developmentPages, store.media, store.sleepingTabIDs)
    } onChange: {
      changes.haveCome = true
    }
    fixture.close(.command)
    #expect(await fixture.reaches { fixture.waitsOnly(for: asks) })
    #expect(!changes.haveCome)
    #expect(engine.pages.count == 4)
    // The tabs stay, so nothing old may be left when their pages open again.
    fixture.runtime.ask(asks.uuidString)
    #expect(await fixture.reaches { fixture.question == asks })
    fixture.answer(leave: false)
    #expect(Array(engine.pages.keys) == [asks])
  }

  /// The answer can take any time, and a page that is gone must not look as if it still played.
  @Test func pagesThatEndedAreForgottenWhileAQuestionWaits() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let asks = fixture.tabs[0]
    fixture.context.engine.windowClosePatience = .milliseconds(20)
    fixture.runtime.asking = [asks]
    fixture.close(.command)
    #expect(await fixture.reaches { Array(fixture.context.engine.pages.keys) == [asks] })
    #expect(fixture.question == asks)
  }

  @Test func theWindowIsGoneBeforeThePagesBehindEnd() async throws {
    let fixture = try await Fixture(pages: 3)
    defer { fixture.cleanUp() }
    let slow = fixture.tabs[0]
    await fixture.closeWithSlowPagesBehind([slow])
    fixture.runtime.endNow(slow)
    #expect(await fixture.reaches { !fixture.runtime.closedWindows.isEmpty })
    #expect(fixture.runtime.pagesAtClose == 0)
    #expect(!fixture.window.isShown && !fixture.context.engine.canComeBack)
    fixture.runtime.onWindowClosed?(fixture.context.nativeID, false)
    let saved = try #require(fixture.host.lastClosedWindowSnapshot)
    #expect(saved.session.selectedSpace.tabs.map(\.id) == fixture.tabs)
  }

  /// Each call to the engine takes some milliseconds, and 300 of them in one go hold the window and
  /// every other one for seconds.
  @Test(arguments: [100, 300])
  func thePagesBehindAreToldOneByOneWhenTheWindowIsGone(pages: Int) async throws {
    let fixture = try await Fixture(pages: pages)
    defer { fixture.cleanUp() }
    let runtime = fixture.runtime
    fixture.window.isShown = true
    let front = fixture.front
    let start = ContinuousClock.now
    fixture.close(.command)
    // Instrumented ASan/TSan runs add overhead; keep the 500 ms limit in normal runs only.
    if !Self.isSanitizerRun {
      #expect(start.duration(to: .now) < .milliseconds(500))
    }
    #expect(fixture.window.alphaValue == 0 && !fixture.window.isShown)
    #expect(runtime.told.isEmpty)
    #expect(await fixture.reaches { !runtime.closedWindows.isEmpty })
    #expect(runtime.told.first == front && Set(runtime.told).count == pages)
    #expect(runtime.toldBeforeOut == 0)
    #expect(runtime.mostToldInOneTurn == 1)
  }

  /// After Stay these pages are as before, and need not load again.
  @Test func whileAPageAsksNoOtherOneIsToldToEnd() async throws {
    let fixture = try await Fixture(pages: 60)
    defer { fixture.cleanUp() }
    fixture.runtime.asking = Set(fixture.tabs).subtracting([fixture.front])
    fixture.close(.command)
    #expect(await fixture.reaches { fixture.question != nil })
    let told = fixture.runtime.told.count
    await fixture.settle()
    #expect(told < 10 && fixture.runtime.told.count == told)
    fixture.answer(leave: false)
    await fixture.settle()
    #expect(fixture.runtime.told.count == told)
    #expect(fixture.runtime.ended.count == 1 && fixture.sessionTabs == fixture.tabs)
  }

  /// Questions of another window count too.
  @Test func aPageThatTheEngineKeptWithoutAWordIsToldAgain() async throws {
    let fixture = try await Fixture(pages: 3)
    defer { fixture.cleanUp() }
    let pages = Set(fixture.tabs).subtracting([fixture.front])
    await fixture.closeWithSlowPagesBehind(pages)
    let asks = try #require(pages.first)
    fixture.runtime.silent = []
    fixture.runtime.ask(asks.uuidString)
    #expect(await fixture.reaches { fixture.question == asks })
    fixture.answer(leave: true)
    #expect(await fixture.reaches { !fixture.runtime.closedWindows.isEmpty })
    #expect(fixture.runtime.pagesAtClose == 0)
    #expect(fixture.sessionTabs == fixture.tabs)
  }

  /// Developer tools can hold a page for ever.
  @Test func aPageInFrontThatHangsDoesNotHoldThePagesBehind() async throws {
    let fixture = try await Fixture(pages: 5)
    defer { fixture.cleanUp() }
    let front = fixture.front
    fixture.context.engine.windowClosePatience = .milliseconds(100)
    fixture.runtime.silent = [front]
    fixture.close(.command)
    #expect(await fixture.reaches { fixture.runtime.ended.count == 4 })
    #expect(fixture.waitsOnly(for: front))
  }

  @Test(arguments: [false, true])
  func rendererTeardownWaitsForWindowServer(cancel: Bool) async throws {
    let fixture = try await Fixture(pages: 3)
    defer { fixture.cleanUp() }
    let engine = fixture.context.engine
    fixture.window.isShown = true
    var samples = 0
    var pending: CheckedContinuation<Bool, Never>?
    engine.windowClose.stillOnScreen = { _ in
      samples += 1
      if samples == 1 { return true }
      return await withCheckedContinuation { pending = $0 }
    }
    fixture.close(.command)
    var deliveries = 0
    engine.windowClose.notifyRemoval = { [weak fixture] in
      deliveries += 1
      #expect(fixture?.runtime.told.isEmpty == true)
    }
    fixture.close(.command)
    #expect(await fixture.reaches { pending != nil })
    #expect(deliveries == 0)
    #expect(fixture.runtime.told.isEmpty)
    if cancel { engine.bringWindowBack() }
    pending?.resume(returning: false)
    if cancel {
      await fixture.settle()
      #expect(fixture.window.isShown && fixture.runtime.told.isEmpty)
    } else {
      #expect(await fixture.reaches { !fixture.runtime.closedWindows.isEmpty })
      #expect(fixture.runtime.told.count == 3)
    }
    #expect(deliveries == (cancel ? 0 : 1))
  }

  @Test func cancellationInsideOrderOutLeavesNoContinuation() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let engine = fixture.context.engine
    fixture.window.isShown = true
    fixture.window.onOut = { [weak engine] in engine?.keepWindow() }
    fixture.close(.command)
    fixture.window.onOut = nil
    await fixture.settle()
    #expect(fixture.window.isShown && !engine.hasLeftScreen)
    #expect(engine.windowClose.close == nil && engine.windowClose.continuationID == nil)
    #expect(engine.windowClose.front == nil && engine.windowClose.notifyRemoval == nil)
    #expect(fixture.runtime.told.isEmpty)
  }

  @Test func restoringForAQuestionStopsWaitingForRemoval() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let engine = fixture.context.engine
    fixture.window.isShown = true
    let front = fixture.front
    fixture.runtime.asking = [front]
    var samples = 0
    engine.windowClose.stillOnScreen = { [weak engine] _ in
      samples += 1
      if samples == 1 {
        _ = engine?.returnToAsk(front)
        return true
      }
      return false
    }
    fixture.close(.command)
    engine.windowClose.notifyRemoval = { Issue.record("Notified Chromium after restoration") }
    #expect(await fixture.reaches { fixture.question == front })
    #expect(fixture.runtime.told == [front])
    #expect(samples == 1 && fixture.window.isShown && !engine.hasLeftScreen)
    #expect(engine.windowClose.notifyRemoval == nil)
    fixture.answer(leave: false)
    #expect(await fixture.reaches { engine.windowClose.close == nil })
  }

  @Test func aRepeatedCloseDuringOrderOutCannotStartTearingDownPages() async throws {
    let fixture = try await Fixture(pages: 3)
    defer { fixture.cleanUp() }
    fixture.window.isShown = true
    // Only reenter on the initial orderOut. AppKit orders out again at final close.
    let window = fixture.window
    window.onOut = { [weak fixture] in
      guard let fixture else { return }
      fixture.window.onOut = nil
      #expect(fixture.window.alphaValue == 0)
      fixture.context.engine.closeWindow {
        Issue.record("Replaced the first close")
        return false
      }
      #expect(fixture.runtime.told.isEmpty)
    }
    fixture.close(.command)
    #expect(window.onOut == nil)
    #expect(fixture.runtime.told.isEmpty)
    #expect(await fixture.reaches { !fixture.runtime.closedWindows.isEmpty })
    #expect(fixture.runtime.told.count == 3)
  }

  @Test func evenASlowFrontPageEndsOffScreen() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    fixture.window.isShown = true
    fixture.runtime.silent = [fixture.front]
    fixture.close(.command)
    #expect(!fixture.window.isShown)
    #expect(fixture.runtime.told.isEmpty)
    await fixture.settle()
    #expect(fixture.runtime.ended.isEmpty)
    fixture.runtime.endNow(fixture.front)
    #expect(await fixture.reaches { !fixture.runtime.closedWindows.isEmpty })
  }

  @Test func offScreenCloseDefersHostingLayoutAndRestoresOnReturn() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let asks = fixture.tabs[0]
    let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    let hosting = BrowserWindowHostingView(rootView: nil)
    hosting.frame = content.bounds
    content.addSubview(hosting)
    fixture.window.contentView = content

    await fixture.closeWithSlowPagesBehind([asks])
    #expect(hosting.defersLayoutWhileOffScreen)
    let completedBefore = hosting.completedLayoutCount
    let skippedBefore = hosting.skippedLayoutCount
    hosting.needsLayout = true
    hosting.layoutSubtreeIfNeeded()
    #expect(hosting.skippedLayoutCount > skippedBefore)
    #expect(hosting.completedLayoutCount == completedBefore)

    fixture.runtime.ask(asks.uuidString)
    #expect(await fixture.reaches { fixture.question == asks })
    #expect(!hosting.defersLayoutWhileOffScreen)
    #expect(hosting.completedLayoutCount > completedBefore)
    #expect(hosting.lastLayoutAlpha == 0)
    #expect(fixture.window.alphaValue == 1)
    #expect(fixture.window.isShown && fixture.front == asks)
  }

  @Test(arguments: [false, true])
  func theWindowComesBackWhenAPageBehindAsks(leave: Bool) async throws {
    let fixture = try await Fixture(pages: 3)
    defer { fixture.cleanUp() }
    let asks = fixture.tabs[0]
    fixture.window.alphaValue = 0.75
    await fixture.closeWithSlowPagesBehind([asks])
    #expect(fixture.window.alphaValue == 0)
    fixture.runtime.ask(asks.uuidString)
    #expect(await fixture.reaches { fixture.question == asks })
    #expect(fixture.window.isShown && fixture.front == asks)
    #expect(fixture.window.alphaValue == 0.75)
    fixture.answer(leave: leave)
    if leave {
      #expect(await fixture.reaches { !fixture.runtime.closedWindows.isEmpty })
      #expect(!fixture.window.isShown)
    } else {
      await fixture.settle()
      #expect(fixture.window.isShown && fixture.runtime.closedWindows.isEmpty)
      #expect(fixture.sessionTabs == fixture.tabs)
    }
  }

  /// Return would answer the question with Leave while the user types in the other window.
  @Test(arguments: [false, true])
  func theQuestionWaitsWhileAnotherWindowHasTheKeyboard(isFree: Bool) async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let asks = fixture.tabs[0]
    fixture.context.engine.mayTakeKeyboard = { isFree }
    await fixture.closeWithSlowPagesBehind([asks])
    let before = fixture.window.timesGivenKeyboard
    fixture.runtime.ask(asks.uuidString)
    #expect(await fixture.reaches { fixture.window.isShown })
    await fixture.settle()
    #expect(fixture.window.timesGivenKeyboard == before + (isFree ? 1 : 0))
    #expect(fixture.front == asks && fixture.context.store.leaveQuestions.count == 1)
    #expect(fixture.question == (isFree ? asks : nil))
    #expect((fixture.context.engine.notice == nil) == isFree)
    guard !isFree else { return }

    // The user goes to the window.
    fixture.window.takeKeyboard()
    #expect(fixture.question == asks && fixture.context.engine.notice == nil)
    fixture.answer(leave: true)
    #expect(await fixture.reaches { !fixture.runtime.closedWindows.isEmpty })
  }

  @Test func returningWithoutTheKeyboardNeverPublishesTheSheetDuringLayout() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let asks = fixture.tabs[0]
    fixture.context.engine.mayTakeKeyboard = { false }
    await fixture.closeWithSlowPagesBehind([asks])
    let store = fixture.context.store
    var returns = 0
    fixture.window.onOrderFront = {
      returns += 1
      #expect(store.sheet == nil)
      store.presentNextConsent()
      #expect(store.sheet == nil)
    }
    defer { fixture.window.onOrderFront = nil }
    fixture.runtime.ask(asks.uuidString)
    #expect(await fixture.reaches { fixture.context.engine.notice != nil })
    #expect(returns == 1)
    #expect(fixture.question == nil)
    fixture.window.takeKeyboard()
    #expect(fixture.question == asks)
    #expect(store.leaveQuestions.count == 1)
    fixture.answer(leave: false)
    await fixture.settle()
    #expect(fixture.question == nil && store.leaveQuestions.isEmpty)
  }

  @Test func takingTheKeyboardDuringTheReturnShowsTheQuestionOnce() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let asks = fixture.tabs[0]
    fixture.context.engine.mayTakeKeyboard = { false }
    await fixture.closeWithSlowPagesBehind([asks])
    let window = fixture.window
    window.onOrderFront = { [weak window] in window?.takeKeyboard() }
    fixture.runtime.ask(asks.uuidString)
    #expect(await fixture.reaches { window.isShown })
    #expect(fixture.question == asks)
    #expect(fixture.context.store.leaveQuestions.count == 1)
    #expect(fixture.context.engine.notice == nil)
  }

  @Test func closingAWindowAgainShowsTheQuestionThatWaits() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let asks = fixture.tabs[0]
    fixture.context.engine.mayTakeKeyboard = { false }
    await fixture.closeWithSlowPagesBehind([asks])
    fixture.runtime.ask(asks.uuidString)
    #expect(await fixture.reaches { fixture.context.engine.notice != nil })
    #expect(fixture.question == nil)
    fixture.close(.command)
    #expect(fixture.question == asks && fixture.context.engine.notice == nil)
  }

  /// An agent can answer Leave meanwhile. A question that only goes away means Stay.
  @Test(arguments: [false, true])
  func aQuestionThatWaitsAndIsGoneLeavesNoNotice(leaves: Bool) async throws {
    let fixture = try await Fixture(pages: 3)
    defer { fixture.cleanUp() }
    let (first, second) = (fixture.tabs[0], fixture.tabs[1])
    let engine = fixture.context.engine
    engine.mayTakeKeyboard = { false }
    await fixture.closeWithSlowPagesBehind([first, second])
    fixture.runtime.ask(first.uuidString)
    #expect(await fixture.reaches { engine.notice != nil })
    let question = try #require(fixture.context.store.leaveQuestions.first)
    fixture.context.store.dismissJavaScriptDialog(question.id, leavesPage: leaves)
    if leaves { fixture.runtime.endNow(first) }
    #expect(await fixture.reaches { fixture.window.isShown == !leaves && engine.notice == nil })
    guard leaves else { return }

    // The next one that asks brings the window back all the same.
    fixture.runtime.ask(second.uuidString)
    #expect(await fixture.reaches { fixture.window.isShown && engine.notice != nil })
  }

  @Test func reopeningGivesTheWindowTheKeyboard() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    fixture.context.engine.mayTakeKeyboard = { false }
    await fixture.closeWithSlowPagesBehind([fixture.tabs[0]])
    let before = fixture.window.timesGivenKeyboard
    fixture.host.perform(.reopenClosedWindow)
    #expect(fixture.window.timesGivenKeyboard == before + 1)
  }

  /// The first window has a page that takes long, so it ends after the second one.
  @Test(arguments: [false, true])
  func reopeningBringsTheWindowThatWasClosedLast(whenBothEnded: Bool) async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let second = try await fixture.openWindow(["second"])
    let slow = fixture.tabs[0]
    await fixture.closeWithSlowPagesBehind([slow])
    second.store.launcherActions?.run(BrowserMenuCommand.closeWindow.rawValue)
    #expect(await fixture.reaches { fixture.host.contexts[second.id] == nil })
    if whenBothEnded {
      fixture.runtime.endNow(slow)
      #expect(await fixture.reaches { fixture.host.contexts.isEmpty })
    }
    fixture.host.perform(.reopenClosedWindow)
    #expect(!fixture.window.isShown)
    let back = fixture.host.contexts.values.filter { !$0.engine.hasLeftScreen }
    #expect(back.map(\.store.session.selectedPage?.tab.url.host) == ["second.example"])
    guard !whenBothEnded else { return }
    // The first one is still there, and is the next to come back.
    fixture.host.perform(.reopenClosedWindow)
    #expect(fixture.window.isShown)
  }

  @Test func reopeningBringsBothClosingWindowsTheLastOneFirst() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let second = try await fixture.openWindow(["behind", "second"])
    let window = try #require(second.window as? UnseenWindow)
    let slow = try #require(second.store.session.selectedSpace.tabs.first?.id)
    await fixture.closeWithSlowPagesBehind([fixture.tabs[0], slow])
    second.store.launcherActions?.run(BrowserMenuCommand.closeWindow.rawValue)
    #expect(await fixture.reaches { !window.isShown })
    fixture.host.perform(.reopenClosedWindow)
    #expect(window.isShown && !fixture.window.isShown)
    fixture.host.perform(.reopenClosedWindow)
    #expect(fixture.window.isShown)
  }

  /// Both windows have a page with the title of the floating one.
  @Test func aFloatingWindowDoesNotBelongToAWindowThatCloses() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let other = try await fixture.openWindow(["other"])
    await fixture.closeWithSlowPagesBehind([fixture.tabs[0]])
    let floating = NativeWidgetMacTestWindow()
    floating.title = "Page"
    fixture.keyboard.window = floating
    #expect(fixture.host.activeContext === other)
  }

  @Test func aFullscreenWindowStaysUntilAllPagesEnded() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let slow = fixture.tabs[0]
    (fixture.window.isShown, fixture.window.fillsScreen) = (true, true)
    fixture.runtime.silent = [slow]
    fixture.close(.command)
    #expect(await fixture.reaches { fixture.waitsOnly(for: slow) })
    await fixture.settle()
    #expect(fixture.window.isShown)
  }

  /// Clicking the Dock while the last regular window is closing off-screen brings it back with all
  /// its tabs instead of opening an empty window (#4638).
  @Test func theDockBringsBackTheLastWindowWhileItCloses() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    await fixture.closeWithSlowPagesBehind([fixture.tabs[0]])
    #expect(!fixture.host.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
    #expect(fixture.host.contexts.count == 1)
    #expect(fixture.window.isShown)
    #expect(Set(fixture.tabs).isSubset(of: fixture.sessionTabs))
    #expect(!fixture.runtime.closedWindows.contains(fixture.context.nativeID))
  }

  @Test func aMiniWindowBringsBackTheWindowItsPageMovesTo() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    fixture.host.perform(.newMiniWindow)
    let mini = try #require(fixture.host.miniWindows.values.first)
    mini.store.perform(.open(URL(string: "https://mini.example/")!))
    let slow = fixture.tabs[0]
    await fixture.closeWithSlowPagesBehind([slow])
    mini.openInSpace()
    fixture.runtime.endNow(slow)
    await fixture.settle()
    #expect(fixture.window.isShown)
    #expect(fixture.sessionTabs.count == 3 && Set(fixture.tabs).isSubset(of: fixture.sessionTabs))
    #expect(!fixture.runtime.closedWindows.contains(fixture.context.nativeID))
  }

  #if !SHAAR_APPSTORE
    /// The agent gets the questions, so it has to find the pages.
    @Test func aWindowThatAnAgentClosesStaysUntilAllPagesEnded() async throws {
      let fixture = try await Fixture(pages: 2)
      defer { fixture.cleanUp() }
      let slow = fixture.tabs[0]
      fixture.window.isShown = true
      fixture.runtime.silent = [slow]
      await AgentTabUse.shared.whileClosing(fixture.tabs) {
        fixture.close(.command)
        #expect(await fixture.reaches { fixture.waitsOnly(for: slow) })
        await fixture.settle()
        #expect(fixture.window.isShown)
      }
    }

    @Test func anAgentFindsNoWindowThatCloses() async throws {
      let fixture = try await Fixture(pages: 2)
      defer { fixture.cleanUp() }
      let (inUse, slow) = (AgentTabUse(), fixture.tabs[0])
      let agent = AgentTabs(browser: fixture.host, engine: RecordingAgentEngine(), inUse: inUse)
      #expect(try agent.openWindows().map(\.id) == [fixture.context.id])
      inUse.stop(slow)
      await fixture.closeWithSlowPagesBehind([slow])
      #expect(try agent.openWindows().isEmpty && agent.frontWindow() == nil)
      #expect(throws: AgentError.self) { try agent.place(of: slow) }
      // The window can come back, and then the tab is still taken from the agent.
      try agent.forgetClosedTabs()
      #expect(inUse.stopped == [slow])
    }
  #endif

  @Test func reopeningBringsBackAWindowThatStillCloses() async throws {
    let fixture = try await Fixture(pages: 3)
    defer { fixture.cleanUp() }
    let slow = fixture.tabs[0]
    await fixture.closeWithSlowPagesBehind([slow])
    #expect(fixture.host.canPerform(.reopenClosedWindow))
    fixture.host.perform(.reopenClosedWindow)
    #expect(fixture.window.isShown)
    // It was told to end before, and does so now. Its tab stays all the same.
    fixture.runtime.endNow(slow)
    #expect(await fixture.reaches { fixture.context.engine.liveTabs == [fixture.front] })
    #expect(fixture.sessionTabs == fixture.tabs && fixture.runtime.closedWindows.isEmpty)
  }

  @Test func aCancelledQuitBringsTheWindowBack() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let slow = fixture.tabs[0]
    await fixture.closeWithSlowPagesBehind([slow])
    fixture.runtime.isQuittingNow = true
    fixture.runtime.endNow(slow)
    await fixture.settle()
    #expect(!fixture.window.isShown && fixture.runtime.closedWindows.isEmpty)
    fixture.runtime.isQuittingNow = false
    fixture.runtime.onQuitCancelled?()
    #expect(fixture.window.isShown)
    #expect(await fixture.reaches { fixture.context.engine.liveTabs == [fixture.front] })
  }

  /// A quit waits for every answer, so nothing may ask unseen.
  @Test(arguments: [false, true])
  func aQuitShowsAQuestionAtOnce(waitedBefore: Bool) async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let asks = fixture.tabs[0]
    fixture.context.engine.mayTakeKeyboard = { false }
    await fixture.closeWithSlowPagesBehind([asks])
    if waitedBefore {
      fixture.runtime.ask(asks.uuidString)
      #expect(await fixture.reaches { fixture.context.engine.notice != nil })
      #expect(fixture.question == nil)
    }
    fixture.runtime.isQuittingNow = true
    fixture.runtime.onQuitRequested?()
    if !waitedBefore { fixture.runtime.ask(asks.uuidString) }
    #expect(await fixture.reaches { fixture.question == asks })
    #expect(fixture.window.isShown && fixture.context.engine.notice == nil)
  }

  @Test func aWindowThatLeftTheScreenIsStillClosedAfterAQuit() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let other = try await fixture.openWindow(["other"])
    await fixture.closeWithSlowPagesBehind([fixture.tabs[0]])
    fixture.runtime.isQuittingNow = true
    fixture.runtime.onQuitRequested?()
    for window in [fixture.context, other] {
      fixture.runtime.onWindowClosed?(window.nativeID, true)
    }
    let workspace = fixture.host.workspace
    #expect(workspace.workspace.windows.map(\.id) == [other.id])
    #expect(workspace.lastClosedWindow?.id == fixture.context.id)
    #expect(
      workspace.lastClosedWindow?.session.selectedSpace.tabs.map(\.id) == fixture.tabs)
  }

  /// With many pages the last one can end long after the user chose Stay.
  @Test func pagesThatEndLateAfterStayKeepTheirTabs() async throws {
    let fixture = try await Fixture(pages: 4)
    defer { fixture.cleanUp() }
    let (asks, late) = (fixture.tabs[0], [fixture.tabs[1], fixture.tabs[2]])
    await fixture.closeWithSlowPagesBehind(Set([asks] + late))
    fixture.runtime.ask(asks.uuidString)
    #expect(await fixture.reaches { fixture.question == asks })
    fixture.answer(leave: false)
    let engine = fixture.context.engine
    // The time for the last page starts again with the end of the one before.
    let waiting = try #require(engine.windowClose.silence)
    fixture.runtime.endNow(late[0])
    #expect(await fixture.reaches { waiting.isCancelled })
    #expect(engine.windowClose.leaving == [late[1]] && engine.windowClose.silence != waiting)
    fixture.runtime.endNow(late[1])
    #expect(await fixture.reaches { engine.liveTabs == [asks] })
    #expect(fixture.sessionTabs == fixture.tabs)
  }

  /// The engine refused a page while others asked. Later its own question must reach the user.
  @Test func aRefusedPageCanAskSomeTimeAfterTheStay() async throws {
    let fixture = try await Fixture(pages: 3)
    defer { fixture.cleanUp() }
    let (refused, asks) = (fixture.tabs[0], fixture.tabs[1])
    await fixture.closeWithSlowPagesBehind([refused, asks])
    fixture.runtime.ask(asks.uuidString)
    #expect(await fixture.reaches { fixture.question == asks })
    fixture.context.engine.windowClosePatience = .milliseconds(20)
    fixture.answer(leave: false)
    #expect(fixture.context.engine.windowClose.leaving == [refused])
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

  /// The window is off the screen, and only a page of the deleted profile has not ended yet.
  @Test func aWindowThatLeftTheScreenEndsWithTheProfile() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let slow = fixture.tabs[0]
    let profile = fixture.profile
    await fixture.closeWithSlowPagesBehind([slow])
    let deletion = try fixture.deleteProfile()
    #expect(await fixture.reaches { !fixture.context.engine.liveTabs.contains(slow) })
    // A second close schedules the same continuation as the pending background page batch.
    fixture.host.requestCloseWindow(fixture.context)
    #expect(await fixture.reaches { fixture.context.engine.windowClose.continuationID == nil })
    #expect(fixture.runtime.closedWindows.isEmpty)
    fixture.runtime.endNow(slow)
    try await deletion.value
    #expect(await fixture.reaches { fixture.host.contexts.isEmpty })
    #expect(fixture.runtime.deletedProfiles == [profile])
    #expect(!fixture.window.isShown)
    #expect(fixture.host.workspace.lastClosedWindow == nil)
    #expect(fixture.host.workspace.lastClosedAt == nil)
  }

  /// The question would wait for ever behind a window that nobody sees.
  @Test func aHiddenWindowDoesNotComeBackToAskAboutADeletedProfile() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let asks = fixture.tabs[0]
    await fixture.closeWithSlowPagesBehind([asks])
    let deletion = try fixture.deleteProfile()
    #expect(await fixture.reaches { !fixture.context.engine.liveTabs.contains(asks) })
    // A second close schedules the same continuation as the pending background page batch.
    fixture.host.requestCloseWindow(fixture.context)
    #expect(await fixture.reaches { fixture.context.engine.windowClose.continuationID == nil })
    #expect(fixture.runtime.closedWindows.isEmpty)
    fixture.runtime.ask(asks.uuidString)
    try await deletion.value
    #expect(await fixture.reaches { fixture.host.contexts.isEmpty })
    #expect(fixture.runtime.replies == [true])
    #expect(!fixture.window.isShown)
  }

  /// The window that was closed last had only pages of the deleted profile, so the one before it
  /// is the last one now.
  @Test func reopeningSkipsAWindowOfADeletedProfile() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let second = try await fixture.openWindow([])
    second.store.cycleSpace(by: 1)
    try await fixture.open(["second"], in: second)
    let deleted = second.store.session.selectedSpace.profileID
    #expect(deleted.uuidString != fixture.profile)
    await fixture.closeWithSlowPagesBehind([fixture.tabs[0]])
    second.store.launcherActions?.run(BrowserMenuCommand.closeWindow.rawValue)
    #expect(await fixture.reaches { fixture.host.contexts[second.id] == nil })
    #expect(fixture.host.workspace.lastClosedWindow?.id == second.id)
    try await fixture.deleteProfile(deleted).value
    #expect(fixture.host.workspace.lastClosedWindow == nil)
    fixture.host.perform(.reopenClosedWindow)
    #expect(fixture.window.isShown)
  }

  /// The engine deletes no profile that still has a page or a window.
  @Test func aMiniWindowThatClosesAlreadyIsClosedOnce() async throws {
    let fixture = try await Fixture(pages: 1)
    defer { fixture.cleanUp() }
    fixture.host.perform(.newMiniWindow)
    let mini = try #require(fixture.host.miniWindows.values.first)
    mini.engine.windowClosePatience = .seconds(3600)
    mini.store.perform(.open(URL(string: "https://mini.example/")!))
    let page = try #require(mini.store.session.selectedPage?.tab.id)
    #expect(await fixture.reaches { fixture.runtime.tabWindows[page.uuidString] != nil })
    fixture.runtime.asking = [page]
    mini.window.pressRedButton()
    #expect(await fixture.reaches { mini.store.leaveQuestions.count == 1 })
    let deletion = try fixture.deleteProfile(mini.profileID)
    #expect(await fixture.reaches { !fixture.runtime.closedWindows.isEmpty })
    fixture.runtime.onWindowClosed?(mini.engine.windowID, false)
    try await deletion.value
    #expect(fixture.runtime.closedWindows == [mini.engine.windowID])
    #expect(fixture.host.miniWindows.isEmpty)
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

/// A page whose tab moves to another window, or whose Space changes, can ask first as well.
@Suite(.serialized) @MainActor struct PageLeaveTests {
  @Test(arguments: [true, false])
  func aTabMovesAfterItsPageWasLeft(inFront: Bool) async throws {
    let fixture = try await Fixture(pages: 3)
    defer { fixture.cleanUp() }
    let (front, target) = (fixture.front, try fixture.openWindow())
    let tab = inFront ? front : fixture.tabs[0]
    fixture.runtime.asking = [tab]
    #expect(fixture.drag(tab, to: target))
    #expect(await fixture.reaches { fixture.question == tab })
    #expect(fixture.front == tab, "The question names only the site, so its page is in front")
    #expect(fixture.sessionTabs == fixture.tabs)
    #expect(target.store.session.page(forTabID: tab) == nil)

    fixture.answer(leave: true)
    #expect(await fixture.reaches { fixture.window(of: tab) == target.nativeID })
    await fixture.settle()
    #expect(fixture.sessionTabs == fixture.tabs.filter { $0 != tab })
    #expect(fixture.runtime.tabWindows.count == 3)
    if !inFront { #expect(fixture.front == front) }
    #expect(fixture.question == nil && target.store.sidebarNotice == nil)
  }

  @Test(arguments: [true, false])
  func aPageThatStaysKeepsItsTab(inFront: Bool) async throws {
    let fixture = try await Fixture(pages: 3)
    defer { fixture.cleanUp() }
    let target = try fixture.openWindow()
    let tab = inFront ? fixture.front : fixture.tabs[0]
    fixture.runtime.asking = [tab]
    for _ in 0..<2 {
      #expect(fixture.drag(tab, to: target))
      #expect(await fixture.reaches { fixture.question == tab })
      fixture.answer(leave: false)
      await fixture.settle()
      #expect(fixture.runtime.ended.isEmpty)
      #expect(fixture.sessionTabs == fixture.tabs && fixture.front == tab)
      #expect(target.store.session.page(forTabID: tab) == nil)
    }
    // Every page can still be asked, so the app can quit.
    fixture.runtime.isQuittingNow = true
    fixture.runtime.onQuitRequested?()
    fixture.runtime.ask(tab.uuidString)
    #expect(await fixture.reaches { fixture.question == tab })
  }

  @Test func aPageWithoutAQuestionMovesAtOnce() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let (tab, target) = (fixture.tabs[0], try fixture.openWindow())
    #expect(fixture.drag(tab, to: target))
    #expect(await fixture.reaches { fixture.window(of: tab) == target.nativeID })
    #expect(fixture.runtime.told == [tab] && fixture.runtime.replies.isEmpty)
    #expect(fixture.sessionTabs == [fixture.tabs[1]] && fixture.front == fixture.tabs[1])
  }

  @Test func theLastOfTwoMovesCounts() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let (tab, first, last) = (fixture.front, try fixture.openWindow(), try fixture.openWindow())
    fixture.runtime.asking = [tab]
    #expect(fixture.drag(tab, to: first))
    #expect(await fixture.reaches { fixture.question == tab })
    #expect(fixture.drag(tab, to: last))
    await fixture.settle()
    fixture.answer(leave: true)
    #expect(await fixture.reaches { fixture.window(of: tab) == last.nativeID })
    await fixture.settle()
    #expect(first.store.session.page(forTabID: tab) == nil)
    #expect(fixture.sessionTabs == [fixture.tabs[0]])
  }

  @Test func aTabStaysWhenItsNewWindowIsGone() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let (tab, target) = (fixture.front, try fixture.openWindow())
    fixture.runtime.asking = [tab]
    #expect(fixture.drag(tab, to: target))
    #expect(await fixture.reaches { fixture.question == tab })
    fixture.runtime.onWindowClosed?(target.nativeID, false)
    #expect(fixture.host.contexts[target.id] == nil)
    fixture.answer(leave: true)
    #expect(await fixture.reaches { fixture.runtime.ended == [tab] })
    #expect(await fixture.reaches { fixture.window(of: tab) == fixture.context.nativeID })
    #expect(fixture.sessionTabs == fixture.tabs && fixture.front == tab)
  }

  @Test(arguments: [true, false])
  func theOldWindowClosesWhileThePageAsks(leave: Bool) async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let (tab, target) = (fixture.front, try fixture.openWindow())
    fixture.runtime.asking = [tab]
    #expect(fixture.drag(tab, to: target))
    #expect(await fixture.reaches { fixture.question == tab })
    fixture.close(.redButton)
    fixture.answer(leave: leave)
    await fixture.settle()
    guard leave else {
      #expect(fixture.runtime.closedWindows.isEmpty && fixture.runtime.ended.isEmpty)
      #expect(fixture.sessionTabs == fixture.tabs)
      return
    }
    #expect(await fixture.reaches { fixture.runtime.closedWindows == [fixture.context.nativeID] })
    #expect(fixture.runtime.pagesAtClose == 0)
    let isMoved = target.store.session.page(forTabID: tab) != nil
    #expect(isMoved != fixture.sessionTabs.contains(tab), "The tab is in one window")
  }

  @Test func aTabThatIsClosedMeanwhileDoesNotMove() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let (tab, target) = (fixture.tabs[0], try fixture.openWindow())
    fixture.runtime.silent = [tab]
    #expect(fixture.drag(tab, to: target))
    #expect(await fixture.reaches { fixture.context.engine.isLeaving(tab) })
    fixture.context.store.closeTab(tab)
    fixture.runtime.end(tab.uuidString)
    #expect(await fixture.reaches { fixture.sessionTabs == [fixture.tabs[1]] })
    await fixture.settle()
    #expect(target.store.session.page(forTabID: tab) == nil)
    #expect(fixture.window(of: tab) == nil)
  }

  /// With developer tools open, the engine waits without end for a page that hangs.
  @Test func aPageThatHangsStaysAndANoticeSaysSo() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let (tab, target) = (fixture.tabs[0], try fixture.openWindow())
    fixture.context.engine.windowClosePatience = .milliseconds(200)
    fixture.runtime.silent = [tab]
    #expect(fixture.drag(tab, to: target))
    #expect(await fixture.reaches { target.store.sidebarNotice != nil })
    #expect(target.store.session.page(forTabID: tab) == nil)
    // It ends after all, long after the notice. Its tab is not lost.
    try await Task.sleep(for: .milliseconds(400))
    fixture.runtime.end(tab.uuidString)
    #expect(await fixture.reaches { fixture.runtime.ended == [tab] })
    await fixture.settle()
    #expect(fixture.sessionTabs == fixture.tabs)
  }

  @Test func theUserCanTakeAnyTimeToAnswer() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let (tab, target) = (fixture.front, try fixture.openWindow())
    fixture.context.engine.windowClosePatience = .milliseconds(20)
    fixture.runtime.asking = [tab]
    #expect(fixture.drag(tab, to: target))
    #expect(await fixture.reaches { fixture.question == tab })
    try await Task.sleep(for: .milliseconds(200))
    #expect(fixture.question == tab && target.store.sidebarNotice == nil)
    fixture.answer(leave: true)
    #expect(await fixture.reaches { fixture.window(of: tab) == target.nativeID })
  }

  @Test func aPageThatCrashesMoves() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let (tab, target) = (fixture.tabs[0], try fixture.openWindow())
    fixture.runtime.silent = [tab]
    #expect(fixture.drag(tab, to: target))
    #expect(await fixture.reaches { fixture.context.engine.isLeaving(tab) })
    fixture.runtime.silent = []
    fixture.runtime.onRendererGone?(tab.uuidString, fixture.profile, "crashed", 5)
    #expect(await fixture.reaches { fixture.window(of: tab) == target.nativeID })
    #expect(target.store.rendererFailures.isEmpty)
  }

  /// The user has confirmed that the Space goes with its tabs.
  @Test func thePagesOfADeletedSpaceLeaveWithoutAQuestion() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    fixture.runtime.asking = Set(fixture.tabs)
    #expect(fixture.context.store.removeSpace(fixture.context.store.session.selectedSpaceID))
    #expect(await fixture.reaches { Set(fixture.runtime.ended) == Set(fixture.tabs) })
    #expect(fixture.runtime.replies == [true, true] && fixture.question == nil)
  }

  @Test(arguments: [true, false])
  func aSpaceGetsAnotherProfileWhenAllItsPagesWereLeft(leave: Bool) async throws {
    let fixture = try await Fixture(pages: 3)
    defer { fixture.cleanUp() }
    let store = fixture.context.store
    let (space, before, front) = (store.session.selectedSpaceID, fixture.profile, fixture.front)
    let other = try #require(store.session.profiles.first { $0.id.uuidString != before }).id
    fixture.runtime.asking = [fixture.tabs[1]]
    var comesForward = 0
    fixture.context.engine.onQuitPromptPresented = { comesForward += 1 }
    #expect(store.setSpaceProfile(space, to: other))
    #expect(await fixture.reaches { fixture.question == fixture.tabs[1] })
    #expect(comesForward == 1)
    #expect(fixture.profile == before)
    fixture.answer(leave: leave)
    let profile = leave ? other.uuidString : before
    #expect(await fixture.reaches { fixture.context.engine.pageLeaves.ended.isEmpty })
    #expect(fixture.profile == profile && fixture.sessionTabs == fixture.tabs)
    #expect(fixture.front == (leave ? front : fixture.tabs[1]))
    let shown = fixture.front.uuidString
    #expect(await fixture.reaches { fixture.runtime.tabProfiles[shown] == profile })
  }

  /// A tab that is kept awake opens by itself, and so does the page in front of another window.
  @Test(arguments: [true, false])
  func aPageThatOpensWhileAnotherAsksLeavesToo(inAnotherWindow: Bool) async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let store = fixture.context.store
    let (space, before, asking) = (store.session.selectedSpaceID, fixture.profile, fixture.front)
    let other = try #require(store.session.profiles.first { $0.id.uuidString != before }).id
    let window = inAnotherWindow ? try fixture.openWindow() : fixture.context
    if inAnotherWindow {
      window.store.session.selectSpace(space)
      window.store.save()
    }
    _ = store.session.setKeepAlive(true, for: fixture.tabs[0])
    store.save()
    fixture.runtime.asking = [asking]
    #expect(store.setSpaceProfile(space, to: other))
    #expect(await fixture.reaches { fixture.question == asking })

    window.store.perform(.open(try #require(URL(string: "https://new.example/"))))
    let new = try #require(window.store.session.selectedPage?.tab.id)
    #expect(await fixture.reaches { fixture.window(of: new) != nil })
    if fixture.question == nil { store.selectPage(asking) }
    #expect(await fixture.reaches { fixture.question == asking })
    fixture.answer(leave: true)
    fixture.runtime.asking = []
    #expect(await fixture.reaches { fixture.profile == other.uuidString })
    let profile = other.uuidString
    #expect(await fixture.reaches { fixture.runtime.tabProfiles[new.uuidString] == profile })
    await fixture.settle()
    #expect(fixture.runtime.told.count == Set(fixture.runtime.told).count, "Each page ends once")
  }

  @Test func aNewProfileTakesASpaceWhosePageAsks() async throws {
    let fixture = try await Fixture(pages: 1)
    defer { fixture.cleanUp() }
    let (tab, space) = (fixture.front, fixture.context.store.session.selectedSpaceID)
    fixture.runtime.asking = [tab]
    let created = try fixture.host.workspace.createProfile(
      BrowserProfile(name: "New"), assigningSpace: space)
    #expect(await fixture.reaches { fixture.question == tab })
    #expect(fixture.profile != created.uuidString)
    fixture.answer(leave: true)
    #expect(await fixture.reaches { fixture.profile == created.uuidString })
  }

  /// A local file has no site name. It can hold text like any other page.
  @Test func aLocalFileIsAskedAndMoves() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let (tab, target) = (fixture.front, try fixture.openWindow())
    fixture.runtime.asking = [tab]
    (fixture.runtime.address, fixture.runtime.origin) = ("file:///draft.html", "file:///")
    #expect(fixture.drag(tab, to: target))
    #expect(await fixture.reaches { fixture.question == tab })
    fixture.answer(leave: true)
    #expect(await fixture.reaches { fixture.window(of: tab) == target.nativeID })
  }

  /// If the page stayed, nobody could close it.
  @Test(arguments: [true, false])
  func aQuestionThatCannotBeShownGetsLeave(windowIsKnown: Bool) async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let (tab, runtime) = (fixture.tabs[0], fixture.runtime)
    if windowIsKnown {
      runtime.origin = nil
    } else {
      runtime.tabWindows[tab.uuidString] = "unknown"
    }
    runtime.ask(tab.uuidString)
    #expect(await fixture.reaches { runtime.replies == [true] })
    #expect(fixture.question == nil)
  }

  /// Unasked, the page would get Leave, and its text would be gone.
  @Test func thePageIsAskedWhenManyOtherQuestionsWait() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let (tab, store, runtime) = (fixture.front, fixture.context.store, fixture.runtime)
    let address = try #require(store.session.selectedPage?.tab.url.absoluteString)
    for number in 0..<10 {
      let alert = try #require(
        JavaScriptDialogRequest(payload: [
          "id": "alert-\(number)", "profileID": fixture.profile, "tabID": tab.uuidString,
          "pageURL": address, "origin": address, "dialogType": "alert", "message": "",
          "defaultPrompt": "",
        ]))
      #expect(store.requestJavaScriptDialog(alert))
    }
    runtime.isQuittingNow = true
    runtime.onQuitRequested?()
    runtime.ask(tab.uuidString)
    #expect(await fixture.reaches { store.leaveQuestions.map(\.tabID) == [tab] })
    #expect(runtime.replies.isEmpty)
  }

  /// Such a page cannot be shown. If it stayed, Shaar could never quit.
  @Test func aPageInNoListDoesNotStopAQuit() async throws {
    let fixture = try await Fixture(pages: 2)
    defer { fixture.cleanUp() }
    let (tab, runtime) = (fixture.tabs[0], fixture.runtime)
    runtime.silent = [tab]
    #expect(fixture.context.store.removeSpace(fixture.context.store.session.selectedSpaceID))
    #expect(fixture.window(of: tab) != nil && !fixture.sessionTabs.contains(tab))
    runtime.isQuittingNow = true
    runtime.onQuitRequested?()
    runtime.ask(tab.uuidString)
    #expect(await fixture.reaches { runtime.replies == [true] && runtime.ended.contains(tab) })

    // Nor one whose window Shaar does not know.
    runtime.tabWindows[tab.uuidString] = "unknown"
    runtime.ask(tab.uuidString)
    #expect(await fixture.reaches { runtime.replies == [true, true] })
    #expect(fixture.question == nil)
  }
}

extension NSWindow {
  /// The red button without its flash. `performClose` shows the flash in an event loop of its own, and
  /// the end of that one can end the loop of the whole test run too.
  func pressRedButton() {
    guard let button = standardWindowButton(.closeButton) else { return close() }
    button.sendAction(button.action, to: button.target)
  }
}

@MainActor
private final class Fixture {
  let root = FileManager.default.temporaryDirectory.appending(path: "window-close-\(UUID())")
  let runtime = AskingRuntime()
  let keyboard = Keyboard()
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
      presentation: .visible, usesPrimaryWindow: false,
      keyWindow: { [keyboard] in keyboard.window },
      screens: { [NSRect(x: 0, y: 0, width: 1600, height: 1000)] },
      revealWindows: { _ in })
    try host.restore()
    context = try #require(host.contexts.values.first)
    // Only the tests about this time may reach it, however slow the Mac is.
    context.engine.windowClosePatience = .seconds(3600)
    context.engine.mayTakeKeyboard = { true }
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

  func openWindow() throws -> NativeBrowserContext {
    let id = try host.newWindow(from: context.id)
    return try #require(host.contexts[id])
  }

  /// Drops the tab in the sidebar of another window.
  func drag(_ tab: UUID, to target: NativeBrowserContext) -> Bool {
    let transfer = SidebarTransfer.tab(
      sessionID: context.store.dragSessionID, sourceSpaceID: context.store.session.selectedSpaceID,
      tabID: tab)
    return target.store.acceptSidebarDrop(transfer, into: target.store.session.selectedSpaceID)
  }

  /// The window in which the engine has the page.
  func window(of tab: UUID) -> String? { runtime.tabWindows[tab.uuidString] }

  func close(_ way: WindowCloseQuestionTests.Way) {
    switch way {
    case .command:
      context.store.launcherActions?.run(BrowserMenuCommand.closeWindow.rawValue)
    case .redButton: context.window.pressRedButton()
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

  /// The pages behind are told one after the other in any order, so this is so only after the last.
  func waitsOnly(for page: UUID) -> Bool {
    let (engine, closing) = (context.engine, context.engine.windowClose)
    return closing.leaving == [page] && (!closing.isPastFront || engine.liveTabs == [page])
  }

  var window: UnseenWindow { context.window as! UnseenWindow }

  /// Another window, with a page for each of these names.
  func openWindow(_ names: [String]) async throws -> NativeBrowserContext {
    let id = try host.newWindow(from: context.id)
    let other = try #require(host.contexts[id])
    other.engine.windowClosePatience = .seconds(3600)
    try await open(names, in: other)
    return other
  }

  func open(_ names: [String], in other: NativeBrowserContext) async throws {
    for name in names {
      other.store.perform(.open(URL(string: "https://\(name).example/")!))
      let page = try #require(other.store.session.selectedPage?.tab.id)
      #expect(await reaches { runtime.tabWindows[page.uuidString] != nil })
    }
  }

  /// The page in front ends and the window leaves the screen. These pages behind were told to end and
  /// take their time. They can also be those of another window that closes next.
  func closeWithSlowPagesBehind(_ slow: Set<UUID>) async {
    window.isShown = true
    runtime.silent = slow
    close(.command)
    let behind = slow.intersection(tabs)
    let engine = context.engine
    #expect(await reaches { engine.windowClose.leaving == behind && engine.liveTabs == behind })
    #expect(!window.isShown)
    #expect(runtime.closedWindows.isEmpty)
  }

  /// Deletes this profile with its Spaces, or the one of the page in front.
  func deleteProfile(_ id: UUID? = nil) throws -> Task<Void, Error> {
    let settings = try #require(host.settingsController?.state)
    let profile = id ?? context.store.session.selectedSpace.profileID
    return Task { try await settings.deleteProfile(profile, movingSpacesTo: nil) }
  }

  var windowIsGone: Bool { (context.window as? UnseenWindow)?.isGone == true }

  func cleanUp() {
    host.detach()
    for window in runtime.windows.values { window.close() }
    try? FileManager.default.removeItem(at: root)
  }
}

@MainActor
private final class Keyboard {
  var window: NSWindow?
}

private final class Changes: @unchecked Sendable {
  var haveCome = false
}

/// Notes whether it would be on the screen. The host shows its windows only after its start.
private final class UnseenWindow: FieldTestWindow {
  var isShown = false
  var fillsScreen = false
  override var isVisible: Bool { isShown }
  override var styleMask: NSWindow.StyleMask {
    get { fillsScreen ? super.styleMask.union(.fullScreen) : super.styleMask }
    set { super.styleMask = newValue }
  }
  private var hasKeyboard = false
  override var claimsKeyboard: Bool { hasKeyboard }
  /// The user goes to the window.
  func takeKeyboard() {
    hasKeyboard = true
    NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: self)
  }
  func loseKeyboard() {
    hasKeyboard = false
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: self)
  }
  var timesGivenKeyboard = 0
  override func makeKeyAndOrderFront(_ sender: Any?) {
    isShown = true
    timesGivenKeyboard += 1
  }
  var onOrderFront: (() -> Void)?
  override func orderFront(_ sender: Any?) {
    onOrderFront?()
    isShown = true
  }
  var onOut: (() -> Void)?
  override func orderOut(_ sender: Any?) {
    isShown = false
    onOut?()
  }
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
  var toldBeforeOut: Int?
  private(set) var mostToldInOneTurn = 0
  private var toldInThisTurn = 0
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
      window.onOut = { [self] in
        toldBeforeOut = toldBeforeOut ?? told.count
      }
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
    toldInThisTurn += 1
    mostToldInOneTurn = max(mostToldInOneTurn, toldInThisTurn)
    DispatchQueue.main.async { self.toldInThisTurn = 0 }
    guard asking.contains(id) else {
      let profile = tabProfiles[tabID] ?? ""
      if reportsProcessEnd {
        MainActor.assumeIsolated { onRendererGone?(tabID, profile, "killed", 0) }
      }
      return end(tabID)
    }
    if questions.count < Self.openQuestions { ask(tabID) }
  }

  /// What the engine says about the page that asks.
  var address = "https://page.example/"
  var origin: String? = "https://page.example"

  func ask(_ tabID: String) {
    let question = UUID().uuidString
    questions[question] = tabID
    DispatchQueue.main.async { [self] in
      guard tabWindows[tabID] != nil else { return }
      onJavaScriptDialogRequest?([
        "schemaVersion": 1, "id": question, "windowID": tabWindows[tabID] ?? "",
        "profileID": tabProfiles[tabID] ?? "", "tabID": tabID, "pageURL": address,
        "origin": origin as Any, "dialogType": "beforeUnload", "message": "",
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

  /// The page ends now, however slow or silent it was.
  func endNow(_ page: UUID) {
    silent.remove(page)
    end(page.uuidString)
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
