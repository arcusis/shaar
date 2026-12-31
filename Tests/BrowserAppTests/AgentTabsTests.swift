// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import BrowserTestSupport
  import Foundation
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  @MainActor
  @Suite(.serialized, .keyboardTurn) struct AgentTabsTests {
    @Test func listsProfilesWindowsAndTabs() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let profiles = try await fixture.ask(.profiles)
      #expect(profiles[0]?["name"]?.stringValue == fixture.profile.name)
      #expect(profiles[0]?["spaces"]?[0]?["id"]?.stringValue == fixture.space.id.uuidString)

      let windows = try await fixture.ask(.windowList)
      #expect(windows[0]?["isFront"] == true)

      let tabs = try await fixture.ask(.tabList, ["window": windows[0]?["id"] ?? .null])
      #expect(
        tabs.arrayValue?.compactMap { $0["url"]?.stringValue } == [
          "https://front.example", "https://behind.example",
        ])
      #expect(tabs[0]?["isSelected"] == true)
      #expect(tabs[1]?["isSelected"] == false)
    }

    @Test func aPrivateWindowIsAsUnknownAsAnyWrongID() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      fixture.host.perform(.newPrivateWindow)
      let owner = try #require(fixture.host.privateWindowOwners.first)
      let tab = owner.store.session.selectedSpace.tabs[0].id

      #expect(try await fixture.ask(.windowList).arrayValue?.count == 1)
      let listed = try await fixture.ask(.tabList).arrayValue?.compactMap { $0["id"]?.stringValue }
      #expect(listed?.count == 2 && listed?.contains(tab.uuidString) == false)
      for id in [tab, UUID()] {
        let request = Task { try await fixture.ask(.tabSelect, ["tab": fixture.id(id)]) }
        #expect(await code(of: request) == .tabNotFound)
        let use = Task { try await fixture.use(id) }
        #expect(await code(of: use) == .tabNotFound)
      }
      let window = Task { try await fixture.ask(.windowFocus, ["window": .string(owner.windowID)]) }
      #expect(await code(of: window) == .windowNotFound)
    }

    /// Nothing changes for an agent when the user works in a private window: no list, no number, no
    /// title, and no other reason why a command ends.
    @Test func noAnswerChangesWithAPrivateWindow() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let lists = [AgentMethod.profiles, .windowList, .tabList, .downloads]
      func answers() async throws -> [JSONValue] {
        var answers: [JSONValue] = []
        for list in lists { answers.append(try await fixture.ask(list)) }
        return answers
      }
      #expect(await fixture.titlesArrived())
      let before = try await answers()

      fixture.host.perform(.newPrivateWindow)
      let owner = try #require(fixture.host.privateWindowOwners.first)
      fixture.runtime.keyWindow = owner.window
      let store = owner.store
      for number in 0..<3 { store.perform(.open(URL(string: "https://hidden.example/\(number)")!)) }
      let tab = try #require(store.session.selectedPage).tab.id
      store.nativeTabChanged(tab, url: URL(string: "https://hidden.example/")!, title: "Hidden")
      #expect(try await answers() == before)

      // Also after somebody took the tab back, and once the window is gone.
      fixture.inUse.stop(tab)
      #expect(try await answers() == before)
      for isOpen in [true, false] {
        if !isOpen { fixture.runtime.onPrivateWindowClosed?(owner.contextID, owner.windowID) }
        var reasons: [String] = []
        for id in [tab, UUID()] {
          for wait in [false, true] {
            do {
              _ =
                try await wait
                ? fixture.tabs.watch(id.uuidString, by: "one") { _ in .null } : fixture.use(id)
              Issue.record("An agent got an answer")
            } catch {
              // The answer repeats the id that the agent sent. Nothing else may differ.
              reasons.append("\(error)".replacing(id.uuidString, with: "id"))
            }
          }
        }
        #expect(Set(reasons).count == 1)
      }
      #expect(try await answers() == before)
      #expect(fixture.engine.commands.isEmpty)
    }

    @Test func findsAProfileByItsName() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let name = JSONValue.string(fixture.profile.name.uppercased())
      #expect(try await fixture.ask(.tabList, ["profile": name]).arrayValue?.count == 2)
      await #expect(throws: AgentError.self) {
        try await fixture.ask(.tabList, ["profile": "Nobody"])
      }
    }

    @Test func opensTheTabsBehindAndLeavesTheUserWhereTheyAre() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let answer = try await fixture.ask(.tabOpen, ["url": "localhost:3000/a"])
      #expect(answer["url"] == "http://localhost:3000/a")
      let tab = try #require(answer["id"]?.stringValue)
      #expect(
        fixture.runtime.navigation[tab] == [
          .open(""), .refuse(true), .allow("http://localhost:3000/a"),
        ])
      #expect(answer["isSelected"] == false)
      #expect(answer["isLoading"] == false)
      #expect(fixture.selected == fixture.front)
      #expect(fixture.runtime.activated.last == fixture.front.uuidString)
    }

    @Test func whatAPageBehindOpensStaysBehind() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      _ = try await fixture.use(fixture.behind, by: "Helper")
      let activated = fixture.runtime.activated.count
      let new = try fixture.runtime.openFromPage(fixture.behind)
      #expect(fixture.selected == fixture.front)
      // The engine is told to show the page of the user again.
      #expect(await eventually { fixture.runtime.activated.count > activated })
      #expect(fixture.runtime.activated.last == fixture.front.uuidString)
      let listed = try await fixture.ask(.tabList).arrayValue?.compactMap {
        $0["id"]?.stringValue
      }
      #expect(listed?.contains(new.uuidString) == true)

      fixture.store.selectPage(new)
      #expect(await eventually { fixture.runtime.activated.last == new.uuidString })
      #expect(fixture.selected == new)
    }

    @Test func theAnswerToAStepNamesTheTabsThatThePageOpened() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      var new: UUID?
      let answer = try await fixture.use(fixture.behind, by: "Helper") { _ in
        new = try fixture.runtime.openFromPage(fixture.behind)
        return ["done": true]
      }
      #expect(answer == ["done": true, "openedTabs": [.string(try #require(new).uuidString)]])
      #expect(
        try await fixture.use(fixture.behind, by: "Helper") { _ in ["done": true] }
          == ["done": true])
      #expect(try await fixture.use(fixture.behind) { _ in "text" } == "text")
    }

    @Test func theAnswerToAStepSaysThatThePageLoads() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let answer = try await fixture.use(fixture.behind) { _ in
        fixture.runtime.onTabChanged?(
          fixture.behind.uuidString, "https://next.example", "Next", true, false, false)
        return ["done": true]
      }
      #expect(answer == ["done": true, "isLoading": true])
    }

    @Test func whatThePageInFrontOpensComesToTheFront() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      _ = try await fixture.use(fixture.front, by: "Helper")
      let new = try fixture.runtime.openFromPage(fixture.front)
      #expect(fixture.selected == new)
    }

    @Test func givesATabThatWasNeverShownItsPageWithoutShowingIt() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      #expect(!fixture.runtime.opened.contains(fixture.behind.uuidString))
      let tab = try await fixture.use(fixture.behind) { .string($0.tabID) }
      #expect(tab.stringValue == fixture.behind.uuidString)
      #expect(fixture.runtime.opened.contains(fixture.behind.uuidString))
      #expect(fixture.selected == fixture.front)
      #expect(fixture.engine.commands == [.actAsInFront])
      // Without a size nothing on the page has a place to click.
      let page = fixture.runtime.views[fixture.behind.uuidString]
      let window = fixture.runtime.windows.values.first?.contentView
      #expect(page?.frame.width == window?.frame.width)
    }

    @Test func wakesATabThatIsNotInFront() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      _ = try await fixture.use(fixture.behind)
      #expect(fixture.runtime.woken == [fixture.behind.uuidString])
      _ = try await fixture.use(fixture.front)
      #expect(fixture.runtime.woken == [fixture.behind.uuidString])
    }

    @Test func firstWakeAndWatchShareTheNewDocument() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let id = fixture.behind
      let engine = try #require(fixture.store.engine)
      #expect(!engine.hasPage(id))
      var watched: AgentPageSession?
      _ = try await fixture.tabs.watch(id.uuidString, by: nil) { target in
        let session = try #require(AgentPageSession.current)
        #expect(session.target == target)
        #expect(session.document == engine.pages[id]?.documentID)
        #expect(session.lastWake != nil)
        watched = session
        return .null
      }
      #expect(AgentPageSession.current == nil)
      _ = try await fixture.use(id) { _ in
        #expect(AgentPageSession.current === watched)
        return .null
      }
      #expect(fixture.runtime.woken == [id.uuidString])
      #expect(fixture.selected == fixture.front)
    }

    @Test func renewsBackgroundWorkOnlyWhenNeeded() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      var time = ContinuousClock.now
      fixture.tabs.now = { time }
      let id = fixture.behind
      _ = try await fixture.use(id)
      time += .seconds(14)
      _ = try await fixture.use(id)
      #expect(fixture.engine.commands == [.actAsInFront])
      #expect(fixture.runtime.woken == [id.uuidString])
      time += .seconds(1)
      _ = try await fixture.use(id)
      #expect(fixture.engine.commands.count == 2)
      #expect(fixture.runtime.woken.count == 2)
      _ = try await fixture.use(fixture.front)
      _ = try await fixture.use(id)
      #expect(fixture.engine.commands.count == 3)
      #expect(fixture.runtime.woken.count == 2)
      fixture.runtime.onDocumentCommitted?(id.uuidString, fixture.profile.id.uuidString, false)
      _ = try await fixture.use(id)
      #expect(fixture.engine.commands.count == 4)
      #expect(fixture.runtime.woken.count == 3)
      fixture.inUse.stop(id)
      fixture.inUse.allow(id)
      _ = try await fixture.use(id)
      #expect(fixture.engine.commands.count == 5)
      #expect(fixture.runtime.woken.count == 4)
      #expect(fixture.selected == fixture.front)
    }

    @Test func sharesAccessibilitySetupOnlyWithinOneNativeDocument() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let engine = FakeAgentEngine()
      let pages = AgentPages(engine: engine, texts: AgentLongTexts())
      func snapshot(_ tab: UUID) async throws {
        _ = try await fixture.use(tab) { target in
          try await pages.answer(AgentRequest(.snapshot), in: target)
        }
      }
      try await snapshot(fixture.front)
      try await snapshot(fixture.behind)
      try await snapshot(fixture.front)
      #expect(engine.params(of: .enableAccessibilityTree).count == 2)
      fixture.runtime.onDocumentCommitted?(
        fixture.front.uuidString, fixture.profile.id.uuidString, false)
      try await snapshot(fixture.front)
      #expect(engine.params(of: .enableAccessibilityTree).count == 3)
      #expect(AgentPageSession.current == nil)
    }

    @Test func retriesRejectedWakesAndFailedFocus() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let id = fixture.behind
      fixture.runtime.acceptsWake = false
      fixture.engine.fails = true
      await #expect(throws: AgentError.self) { try await fixture.use(id) }
      fixture.engine.fails = false
      fixture.runtime.acceptsWake = true
      _ = try await fixture.use(id)
      _ = try await fixture.use(id)
      #expect(fixture.runtime.woken.count == 2)
      #expect(fixture.engine.commands.count == 2)
      fixture.store.noteTabSleeping(id)
      _ = try await fixture.use(id)
      #expect(fixture.runtime.woken.count == 3)
      #expect(fixture.engine.commands.count == 3)
    }

    @Test func doesOneThingAfterTheOtherInATabAndTwoTabsAtOnce() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      var log: [String] = []
      var firstMayEnd = false
      func work(_ name: String, in tab: UUID) async throws {
        _ = try await fixture.use(tab) { _ in
          log.append("\(name) begins")
          while name == "first" && !firstMayEnd { try await Task.sleep(for: .milliseconds(5)) }
          log.append("\(name) ends")
          return .null
        }
      }
      let first = Task { try await work("first", in: fixture.front) }
      #expect(await eventually { log == ["first begins"] })
      let second = Task { try await work("second", in: fixture.front) }
      try await work("other", in: fixture.behind)
      #expect(log == ["first begins", "other begins", "other ends"])
      firstMayEnd = true
      try await first.value
      try await second.value
      #expect(log.suffix(3) == ["first ends", "second begins", "second ends"])
    }

    @Test func marksTheTabAndKeepsItAwake() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      _ = try await fixture.use(fixture.behind, by: "Helper")
      #expect(fixture.inUse.names[fixture.behind] == "Helper")
      #expect(fixture.inUse.names[fixture.front] == nil)
      let tabs = try await fixture.ask(.tabList)
      #expect(tabs[1]?["agent"] == "Helper")
      let context = try #require(fixture.host.contexts.values.first)
      let candidates = context.engine.sleepingCandidates(in: fixture.store)
      #expect(candidates.first { $0.id == fixture.behind }?.hasAgentConnection == true)
      #expect(candidates.first { $0.id == fixture.front }?.hasAgentConnection == false)
    }

    @Test func theUserTakesATabBack() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let work = Task { try await fixture.use(fixture.front) { _ in try await forEver() } }
      #expect(await eventually { fixture.inUse.names[fixture.front] != nil })
      fixture.inUse.stop(fixture.front)
      #expect(await code(of: work) == .stoppedByUser)
      #expect(fixture.inUse.names[fixture.front] == nil)
      for method in [AgentMethod.reload, .tabClose, .tabSelect] {
        let request = Task { try await fixture.ask(method, ["tab": fixture.id(fixture.front)]) }
        #expect(await code(of: request) == .stoppedByUser)
      }
      fixture.inUse.allow(fixture.front)
      _ = try await fixture.use(fixture.front)
    }

    @Test func stopEndsAlsoWhatOnlyWatches() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      var isWatching = false
      let watch = Task {
        try await fixture.tabs.watch(fixture.behind.uuidString, by: nil) { _ in
          isWatching = true
          return try await forEver()
        }
      }
      #expect(await eventually { isWatching })
      _ = try await fixture.use(fixture.behind)
      fixture.inUse.stop(fixture.behind)
      #expect(await code(of: watch) == .stoppedByUser)
    }

    @Test func aTabTheUserTookBackGetsNoAnswerFromAnAgent() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      _ = try await fixture.use(fixture.front, by: "Helper")
      fixture.showDialog("confirm", "Really?", in: fixture.front)
      #expect(fixture.store.sheet != nil)
      fixture.inUse.stop(fixture.front)
      let answer = Task {
        try await fixture.ask(.dialog, ["tab": fixture.id(fixture.front), "answer": "accept"])
      }
      #expect(await code(of: answer) == .stoppedByUser)
      #expect(fixture.runtime.answers.isEmpty)
      #expect(fixture.inUse.names[fixture.front] == nil)
    }

    @Test func stopEndsTheWorkWhileTheEngineDoesNotWakeThePage() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      fixture.runtime.answersWake = false
      var isOver = false
      let work = Task {
        defer { isOver = true }
        return try await fixture.use(fixture.behind)
      }
      #expect(await eventually { !fixture.runtime.woken.isEmpty })
      fixture.inUse.stop(fixture.behind)
      #expect(await eventually { isOver })
      if isOver { #expect(await code(of: work) == .stoppedByUser) }
    }

    @Test func aPageActsAsInFrontForAsLongAsAnAgentWatches() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      fixture.tabs.reminder = .milliseconds(10)
      _ = try await fixture.tabs.watch(fixture.behind.uuidString, by: nil) { _ in
        #expect(await eventually { fixture.engine.commands.count > 3 })
        return .null
      }
      let count = fixture.engine.commands.count
      try await Task.sleep(for: .milliseconds(200))
      #expect(fixture.engine.commands.count == count)
    }

    @Test(arguments: [true, false])
    func nobodyWaitsForATabThatIsNoLongerInItsWindow(isGoing: Bool) async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      fixture.runtime.finishesLoading = false
      let tab = fixture.id(fixture.behind)
      let work = Task {
        guard isGoing else { return try await fixture.use(fixture.behind) }
        return try await fixture.ask(
          .goto, ["tab": tab, "url": "slow.example", "timeout": 20_000])
      }
      let context = try #require(fixture.host.contexts.values.first)
      #expect(await eventually { context.engine.pages[fixture.behind]?.loading == true })
      fixture.store.closeTab(fixture.behind)
      let start = ContinuousClock.now
      #expect(await code(of: work) == .tabNotFound)
      #expect(ContinuousClock.now - start < .seconds(10))
    }

    @Test func aPageThatNeverEndsLoadingIsWaitedForOnce() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      fixture.runtime.finishesLoading = false
      fixture.tabs.loadPatience = .milliseconds(50)
      _ = try await fixture.use(fixture.behind)
      fixture.tabs.loadPatience = .seconds(20)
      let start = ContinuousClock.now
      _ = try await fixture.use(fixture.behind)
      #expect(ContinuousClock.now - start < .seconds(10))

      fixture.runtime.onDocumentCommitted?(
        fixture.behind.uuidString, fixture.profile.id.uuidString, false)
      let commands = fixture.engine.commands.count
      let next = Task { try await fixture.use(fixture.behind) }
      try await Task.sleep(for: .milliseconds(200))
      #expect(fixture.engine.commands.count == commands)
      fixture.runtime.onTabChanged?(
        fixture.behind.uuidString, "https://next.example", "Page", false, false, false)
      _ = try await next.value
    }

    @Test func aTabThatMovesIsWaitedForInItsNewWindow() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let window = try await fixture.ask(.windowOpen, ["url": "https://new.example"])
      fixture.runtime.finishesLoading = false
      let old = try #require(fixture.host.contexts.values.first { $0.store === fixture.store })
      let use = Task { try await fixture.use(fixture.behind) { .string($0.windowID) } }
      #expect(await eventually { old.engine.pages[fixture.behind]?.loading == true })
      fixture.runtime.finishesLoading = true
      _ = try await fixture.ask(
        .tabMove, ["tab": fixture.id(fixture.behind), "window": window["id"] ?? .null])
      #expect(try await use.value != .string(old.nativeID))
    }

    @Test func aQuestionTheUserLooksAtStaysThere() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      _ = try await fixture.use(fixture.front)
      fixture.showDialog("confirm", "Really?", in: fixture.front)
      #expect(fixture.store.sheet != nil)
      let requests: [(AgentMethod, [String: JSONValue])] = [
        (.tabSelect, ["tab": fixture.id(fixture.behind)]),
        (.tabOpen, ["url": "https://new.example", "focus": true]),
      ]
      for (method, params) in requests {
        let request = Task { try await fixture.ask(method, params) }
        #expect(await code(of: request) == .unsupported)
      }
      #expect(fixture.store.sheet != nil && fixture.selected == fixture.front)
      #expect(fixture.store.session.selectedSpace.tabs.count == 2)
    }

    @Test func aWindowWithATabTheUserTookBackStaysOpen() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let id = try #require(fixture.host.contexts.keys.first).uuidString
      fixture.inUse.stop(fixture.behind)
      let refused = Task { try await fixture.ask(.windowClose, ["window": .string(id)]) }
      #expect(await code(of: refused) == .stoppedByUser)
      #expect(fixture.runtime.closing.isEmpty)
      fixture.inUse.allow(fixture.behind)
      let close = Task { try await fixture.ask(.windowClose, ["window": .string(id)]) }
      #expect(await eventually { fixture.runtime.closing.count == 1 })
      close.cancel()
      _ = await close.result
    }

    @Test func aClosedTabIsNoLongerTakenBack() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      fixture.inUse.stop(fixture.front)
      fixture.inUse.stop(fixture.behind)
      fixture.store.closeTab(fixture.behind)
      #expect(await eventually { fixture.store.session.page(forTabID: fixture.behind) == nil })
      _ = try await fixture.ask(.tabList)
      #expect(fixture.inUse.stopped == [fixture.front])
    }

    @Test func aDialogEndsTheWorkAndAnAgentAnswersIt() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let work = Task { try await fixture.use(fixture.behind) { _ in try await forEver() } }
      #expect(await eventually { fixture.engine.commands == [.actAsInFront] })
      fixture.showDialog("confirm", "Really?", in: fixture.behind)
      #expect(await code(of: work) == .dialogOpen)
      let next = Task { try await fixture.use(fixture.behind) }
      #expect(await code(of: next) == .dialogOpen)

      let tab = fixture.id(fixture.behind)
      let answer = try await fixture.ask(.dialog, ["tab": tab, "answer": "accept"])
      #expect(answer == ["kind": "confirm", "message": "Really?"])
      #expect(fixture.runtime.answers == [.init(id: "d1", isAccepted: true, input: nil)])
      _ = try await fixture.use(fixture.behind)
    }

    @Test func theQuestionWhetherToLeaveAPageBehindIsForTheAgent() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      fixture.runtime.closesTabs = false
      let tab = fixture.id(fixture.behind)
      _ = try await fixture.use(fixture.behind, by: "Helper")
      for answer in ["dismiss", "accept"] {
        let close = Task { try await fixture.ask(.tabClose, ["tab": tab]) }
        #expect(
          await eventually { fixture.store.requestedTabCloses.contains(fixture.behind) })
        fixture.showDialog("beforeUnload", "Leave?", in: fixture.behind)
        #expect(fixture.store.sheet == nil)
        #expect(await code(of: close) == .dialogOpen)
        _ = try await fixture.ask(.dialog, ["tab": tab, "answer": .string(answer)])
        // A tab that stays can be closed again.
        #expect(fixture.store.requestedTabCloses.isEmpty == (answer == "dismiss"))
      }
      #expect(fixture.runtime.answers.map(\.isAccepted) == [false, true])
      // The page is on its way out, and a pinned tab is closed for good only if this is known.
      #expect(fixture.store.requestedTabCloses == [fixture.behind])
    }

    @Test func theQuestionOfAPageThatAnAgentMovesIsForTheAgent() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let window = try await fixture.ask(.windowOpen, ["url": "https://new.example"])
      let tab = fixture.id(fixture.behind)
      let engine = try #require(fixture.store.engine)
      _ = try await fixture.use(fixture.behind, by: "Helper")
      fixture.runtime.asking = [fixture.behind]
      for answer in ["dismiss", "accept"] {
        let move = Task {
          try await fixture.ask(.tabMove, ["tab": tab, "window": window["id"] ?? .null])
        }
        #expect(await eventually { engine.isLeaving(fixture.behind) })
        fixture.showDialog("beforeUnload", "Leave?", in: fixture.behind)
        #expect(fixture.store.sheet == nil && fixture.selected == fixture.front)
        #expect(await code(of: move) == .dialogOpen)
        _ = try await fixture.ask(.dialog, ["tab": tab, "answer": .string(answer)])
        #expect(engine.isLeaving(fixture.behind) == (answer == "accept"))
        #expect(fixture.store.session.page(forTabID: fixture.behind) != nil)
      }
      fixture.runtime.asking = []
      fixture.runtime.closeTabID(fixture.behind.uuidString)
      #expect(await eventually { fixture.store.session.page(forTabID: fixture.behind) == nil })
      let list = try await fixture.ask(.tabList, [:])
      #expect("\(list)".components(separatedBy: fixture.behind.uuidString).count == 2)
    }

    @Test func theUserWhoMovesAPageBehindIsAsked() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let engine = try #require(fixture.store.engine)
      _ = try await fixture.use(fixture.behind, by: "Helper")
      fixture.showDialog("beforeUnload", "Leave?", in: fixture.behind)
      #expect(fixture.store.sheet == nil)
      fixture.runtime.asking = [fixture.behind]
      let leave = Task { await engine.leavePages([fixture.behind]) }
      #expect(await eventually { fixture.store.sheet != nil })
      #expect(fixture.selected == fixture.behind)
      fixture.store.resolveJavaScriptDialog("d1", accepted: false, input: nil)
      #expect(await leave.value == .stays)
    }

    enum Ending: CaseIterable { case tab, app }

    /// The page asks before or after the user closes it.
    @Test(arguments: Ending.allCases, [true, false])
    func theUserWhoClosesAPageBehindIsAsked(_ ending: Ending, asksBefore: Bool) async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      fixture.runtime.closesTabs = false
      _ = try await fixture.use(fixture.behind, by: "Helper")
      if asksBefore {
        fixture.showDialog("beforeUnload", "Leave?", in: fixture.behind)
        #expect(fixture.store.sheet == nil)
      }
      switch ending {
      case .tab: fixture.store.closeTab(fixture.behind)
      case .app:
        fixture.runtime.quits = true
        fixture.runtime.onQuitRequested?()
      }
      if !asksBefore { fixture.showDialog("beforeUnload", "Leave?", in: fixture.behind) }
      #expect(fixture.store.sheet != nil)
      #expect(fixture.runtime.answers.isEmpty)
      fixture.runtime.quits = false
    }

    @Test func aWindowClosesOnlyAfterTheUserAnsweredForAPageBehind() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      _ = try await fixture.use(fixture.behind, by: "Helper")
      fixture.showDialog("beforeUnload", "Leave?", in: fixture.behind)
      fixture.runtime.asking = [fixture.behind]
      fixture.host.perform(.closeWindow)
      #expect(await eventually { fixture.store.sheet != nil })
      #expect(fixture.runtime.closing.isEmpty)
      fixture.store.resolveJavaScriptDialog("d1", accepted: true, input: nil)
      #expect(fixture.runtime.answers.map(\.isAccepted) == [true])
      fixture.runtime.asking = []
      fixture.runtime.closeTabID(fixture.behind.uuidString)
      #expect(await eventually { fixture.runtime.closing.count == 1 })
    }

    @Test func theUserWhoClosesTheWindowIsAskedForAPageBehind() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let engine = try #require(fixture.host.contexts.values.first).engine
      _ = try await fixture.use(fixture.behind, by: "Helper")
      fixture.runtime.asking = [fixture.behind]
      fixture.host.perform(.closeWindow)
      #expect(await eventually { engine.windowClose.leaving == [fixture.behind] })
      fixture.showDialog("beforeUnload", "Leave?", in: fixture.behind)
      #expect(fixture.store.sheet != nil)
      #expect(fixture.store.session.selectedPage?.tab.id == fixture.behind)
    }

    @Test func aWindowStaysWhenTheAgentKeepsAPageOfIt() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let context = try #require(fixture.host.contexts.values.first)
      // Longer than a busy Mac keeps the test waiting, and shorter than the wait below.
      context.engine.windowClosePatience = .seconds(2)
      _ = try await fixture.use(fixture.behind, by: "Helper")
      fixture.runtime.asking = [fixture.behind]
      let window = JSONValue.string(context.id.uuidString)
      let close = Task { try await fixture.ask(.windowClose, ["window": window]) }
      #expect(await eventually { context.engine.windowClose.leaving == [fixture.behind] })
      fixture.showDialog("beforeUnload", "Leave?", in: fixture.behind)
      #expect(await code(of: close) == .dialogOpen)
      #expect(fixture.store.sheet == nil)
      try await Task.sleep(for: .milliseconds(2500))
      #expect(context.engine.windowClose.leaving == [fixture.behind])
      #expect(fixture.runtime.closing.isEmpty)
      _ = try await fixture.ask(.dialog, ["tab": fixture.id(fixture.behind), "answer": "dismiss"])
      #expect(context.engine.windowClose.close == nil)
      #expect(fixture.runtime.closing.isEmpty)
      #expect(await eventually { context.engine.liveTabs.contains(fixture.front) })
    }

    @Test func anAnswerThatIsTooLongLeavesTheDialogOpen() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      _ = try await fixture.use(fixture.behind, by: "Helper")
      fixture.showDialog("prompt", "Name?", in: fixture.behind)
      func answer(_ count: Int) async throws -> JSONValue {
        let text = JSONValue.string(String(repeating: "a", count: count))
        return try await fixture.ask(
          .dialog, ["tab": fixture.id(fixture.behind), "answer": "accept", "text": text])
      }
      let refused = Task { try await answer(4097) }
      #expect(await code(of: refused) == .invalidArgument)
      #expect(fixture.runtime.answers.isEmpty)
      _ = try await answer(4096)
      #expect(fixture.runtime.answers.map(\.isAccepted) == [true])
    }

    @Test func aWindowStaysWhenTheEngineTakesTheQuestionOfAnAgentBack() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let context = try #require(fixture.host.contexts.values.first)
      context.engine.windowClosePatience = .seconds(3600)
      _ = try await fixture.use(fixture.behind, by: "Helper")
      fixture.runtime.asking = [fixture.behind]
      let window = JSONValue.string(context.id.uuidString)
      let close = Task { try await fixture.ask(.windowClose, ["window": window]) }
      #expect(await eventually { context.engine.windowClose.leaving == [fixture.behind] })
      fixture.showDialog("beforeUnload", "Leave?", in: fixture.behind)
      #expect(await code(of: close) == .dialogOpen)
      fixture.runtime.onJavaScriptDialogDismissed?("d1")
      #expect(context.engine.windowClose.close == nil)
      #expect(await eventually { context.engine.liveTabs.contains(fixture.front) })
      #expect(fixture.runtime.closing.isEmpty)
    }

    @Test func noAgentIsAskedAboutThePagesOfADeletedProfile() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let engine = try #require(fixture.host.contexts.values.first).engine
      _ = try await fixture.use(fixture.behind, by: "Helper")
      fixture.showDialog("beforeUnload", "Leave?", in: fixture.behind)
      #expect(fixture.runtime.answers.isEmpty)
      fixture.runtime.asking = [fixture.behind]
      await engine.prepareForProfileDeletion(fixture.profile.id)
      #expect(fixture.runtime.answers.map(\.isAccepted) == [true])
      fixture.showDialog("beforeUnload", "Leave?", in: fixture.behind)
      #expect(fixture.runtime.answers.map(\.isAccepted) == [true, true])
      #expect(fixture.store.sheet == nil)
    }

    @Test func aPageBehindThatNoAgentUsesGetsANoAtOnce() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let context = try #require(fixture.host.contexts.values.first)
      context.engine.openBehind(fixture.behind)
      #expect(
        await eventually { fixture.runtime.opened.contains(fixture.behind.uuidString) })
      fixture.showDialog("confirm", "Really?", in: fixture.behind)
      #expect(fixture.runtime.answers.map(\.isAccepted) == [false])
    }

    @Test func goesToAnAddressAndSaysWhenItIsLoaded() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let tab = fixture.id(fixture.behind)
      let answer = try await fixture.ask(.goto, ["tab": tab, "url": "example.org"])
      #expect(answer["url"] == "https://example.org")
      #expect(answer["isLoading"] == false)
      fixture.runtime.finishesLoading = false
      let slow = try await fixture.ask(
        .goto, ["tab": tab, "url": "slow.example", "timeout": 200])
      #expect(slow["isLoading"] == true)
      let back = Task { try await fixture.ask(.back, ["tab": tab]) }
      #expect(await code(of: back) == .pageError)
    }

    /// The site is chosen for the macOS web engine, where AI control has no way into the page.
    @Test func aPageInTheMacOSWebEngineIsOpenedButNotUsed() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let tab = try await openInWebKit(fixture)
      let start = ContinuousClock.now
      let use = Task { try await fixture.use(tab) }
      #expect(await code(of: use) == .unsupported)
      #expect(.now - start < .seconds(10))
      #expect(!fixture.runtime.opened.contains(tab.uuidString))

      let listed = try await fixture.ask(.tabList).arrayValue ?? []
      #expect(listed.filter { $0["engine"] == "webkit" }.map { $0["id"] } == [fixture.id(tab)])
      #expect(fixture.selected == fixture.front)
    }

    @Test func movesATabOfTheMacOSWebEngine() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let tab = try await openInWebKit(fixture)
      let page = try #require(fixture.store.engine?.webKitTabs.page(tab))
      let moved = try await fixture.ask(.tabMove, ["tab": fixture.id(tab), "index": 0])
      #expect(moved["engine"] == "webkit")
      #expect(
        fixture.store.session.selectedSpace.tabs.map(\.id) == [tab, fixture.front, fixture.behind])
      #expect(fixture.store.engine?.webKitTabs.page(tab) === page, "The page does not load again")

      let window = try await fixture.ask(.windowOpen, ["url": "https://new.example"])
      let away = try await fixture.ask(
        .tabMove, ["tab": fixture.id(tab), "window": window["id"] ?? .null])
      #expect(away["window"] == window["id"])
      #expect(fixture.store.session.page(forTabID: tab) == nil)
      #expect(fixture.store.engine?.webKitTabs.page(tab) == nil)
      let other = try #require(
        fixture.host.contexts.values.first { $0.store.session.page(forTabID: tab) != nil })
      try await waitUntil("The page opens there") { other.engine.webKitTabs.page(tab) != nil }
      #expect(!fixture.runtime.opened.contains(tab.uuidString))
      #expect(fixture.selected == fixture.front)
    }

    @Test func closesATabOfTheMacOSWebEngine() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let tab = try await openInWebKit(fixture)
      let closed = try await fixture.ask(.tabClose, ["tab": fixture.id(tab)])
      #expect(closed["closed"] == fixture.id(tab))
      #expect(
        fixture.store.session.selectedSpace.tabs.map(\.id) == [fixture.front, fixture.behind])
      #expect(fixture.store.engine?.webKitTabs.page(tab) == nil)
      #expect(fixture.selected == fixture.front)
      let gone = Task { try await fixture.ask(.tabClose, ["tab": fixture.id(tab)]) }
      #expect(await code(of: gone) == .tabNotFound)
    }

    private func openInWebKit(_ fixture: AgentTabsFixture) async throws -> UUID {
      fixture.store.preferences.choosePageEngine(
        .webKit, forSite: "player.example", profileID: fixture.profile.id)
      let url = try #require(URL(string: "https://player.example/watch"))
      let tab = try #require(fixture.store.openTab(url, in: fixture.space.id, isSelected: false))
      fixture.store.engine?.openBehind(tab)
      try await waitUntil("The user's page opens in WebKit") {
        fixture.store.engine?.webKitTabs.page(tab) != nil
      }
      return tab
    }

    @Test func gotoCanStayInWebKitAndThenLeaveForAnIsolatedLocalPage() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let tab = try await openInWebKit(fixture)
      let id = fixture.id(tab)
      let next = try await fixture.ask(
        .goto, ["tab": id, "url": "https://player.example/next", "waitUntil": "none"])
      #expect(next["engine"] == "webkit")
      #expect(next["url"] == "https://player.example/next")
      #expect(await code(of: Task { try await fixture.use(tab) }) == .unsupported)
      #expect(fixture.runtime.navigation[tab.uuidString] == nil)
      let local = try await fixture.ask(.goto, ["tab": id, "url": "http://localhost:8080/app"])
      #expect(local["engine"] == nil)
      #expect(local["url"] == "http://localhost:8080/app")
      #expect(
        fixture.runtime.navigation[tab.uuidString] == [
          .open(""), .refuse(true), .allow("http://localhost:8080/app"),
        ])
      _ = try await fixture.use(tab)
      #expect(fixture.selected == fixture.front)
    }

    @Test func gotoFromWebKitMarksChromiumBeforeLoadingAPublicPage() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let tab = try await openInWebKit(fixture)
      let result = try await fixture.ask(
        .goto, ["tab": fixture.id(tab), "url": "https://next.example"])
      #expect(result["engine"] == nil)
      #expect(
        fixture.runtime.navigation[tab.uuidString] == [
          .open(""), .refuse(true), .navigate("https://next.example"),
        ])
    }

    @Test func agentNavigationStaysInIsolatedChromiumEvenForAWebKitSite() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      fixture.store.preferences.choosePageEngine(
        .webKit, forSite: "player.example", profileID: fixture.profile.id)
      let opened = try await fixture.ask(.tabOpen, ["url": "https://player.example/watch"])
      let tab = try #require(opened["id"]?.stringValue)
      #expect(opened["engine"] == nil)
      #expect(
        fixture.runtime.navigation[tab] == [
          .open(""), .refuse(true), .navigate("https://player.example/watch"),
        ])
      let there = try await fixture.ask(
        .goto, ["tab": fixture.id(fixture.front), "url": "https://player.example/watch"])
      #expect(there["engine"] == nil)
      #expect(there["url"] == "https://player.example/watch")
      #expect(
        fixture.runtime.navigation[fixture.front.uuidString] == [
          .open("https://front.example"), .refuse(true), .navigate("https://player.example/watch"),
        ])
    }

    @Test func onlyExplicitLoopbackGetsAnAllowanceAndNeverASecondLoad() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let tab = fixture.id(fixture.front)
      let id = fixture.front.uuidString
      try #require(await fixture.titlesArrived())
      fixture.runtime.navigation[id] = []
      for url in ["http://[::1]:8000/", "http://127.0.0.2:9000/", "http://dev.localhost/"] {
        _ = try await fixture.ask(.goto, ["tab": tab, "url": .string(url), "timeout": 0])
        #expect(fixture.runtime.navigation[id] == [.refuse(true), .allow(url)])
        fixture.runtime.navigation[id] = []
      }
      for url in ["https://127.example.org/", "https://localhost.example/", "http://192.168.0.1/"] {
        _ = try await fixture.ask(.goto, ["tab": tab, "url": .string(url), "timeout": 0])
        #expect(fixture.runtime.navigation[id] == [.refuse(true), .navigate(url)])
        fixture.runtime.navigation[id] = []
      }
      let local = try #require(URL(string: "http://localhost:8888/"))
      #expect(fixture.store.engine?.navigateCurrentPage(to: local) == true)
      #expect(fixture.runtime.navigation[id] == [.allow(local.absoluteString)])
    }

    @Test func missingNetworkControlsNeverFallBackToUnrestrictedNavigation() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      try #require(await fixture.titlesArrived())
      fixture.runtime.supportsRefusal = false
      let tab = fixture.id(fixture.front)
      let denied = Task { try await fixture.ask(.goto, ["tab": tab, "url": "example.org"]) }
      #expect(await code(of: denied) == .pageError)
      #expect(
        fixture.runtime.navigation[fixture.front.uuidString] == [
          .open("https://front.example"), .refuse(true),
        ])
      let hidden = Task { try await fixture.use(fixture.behind) }
      #expect(await code(of: hidden) == .pageError)
      #expect(fixture.runtime.navigation[fixture.behind.uuidString] == [.open(""), .refuse(true)])
      #expect(
        fixture.store.session.page(forTabID: fixture.behind)?.tab.url.absoluteString
          == "https://behind.example")
      let engine = try #require(fixture.store.engine)
      #expect(engine.tabEngines[fixture.behind]?.refusesLocalNetwork != true)
      engine.tabEngines[fixture.behind, default: .init()].refusesLocalNetwork = true
      let retry = Task { try await fixture.use(fixture.behind) }
      #expect(await code(of: retry) == .pageError)
      #expect(engine.tabEngines[fixture.behind]?.refusesLocalNetwork == true)
      let deniedNew = Task { try await fixture.ask(.tabOpen, ["url": "https://new.example/"]) }
      #expect(await code(of: deniedNew) == .pageError)
      let newID = try #require(fixture.runtime.opened.last)
      #expect(fixture.runtime.navigation[newID] == [.open(""), .refuse(true)])
      fixture.runtime.supportsRefusal = true
      fixture.runtime.supportsAllowance = false
      let local = Task { try await fixture.ask(.goto, ["tab": tab, "url": "localhost:3000"]) }
      #expect(await code(of: local) == .pageError)
      #expect(
        fixture.runtime.navigation[fixture.front.uuidString]?.last
          == .allow("http://localhost:3000"))
    }

    @Test func firstUseOfASavedLocalTabLoadsOnlyItsAddressUnderIsolation() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let url = try #require(URL(string: "http://127.0.0.1:8080/saved"))
      fixture.store.nativeTabChanged(fixture.behind, url: url, title: "Saved")
      _ = try await fixture.use(fixture.behind)
      #expect(
        fixture.runtime.navigation[fixture.behind.uuidString] == [
          .open(""), .refuse(true), .allow(url.absoluteString),
        ])
      #expect(fixture.selected == fixture.front)
    }

    @Test func recordingBeforeReloadDoesNotLoseTheLocalPage() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      try #require(await fixture.titlesArrived())
      let tab = fixture.front.uuidString
      let url = "http://127.0.0.1:8080/agent.html"
      fixture.runtime.onTabChanged?(tab, url, "Page", false, false, false)
      fixture.runtime.navigation[tab] = []
      _ = try await fixture.tabs.watch(tab, by: "Recorder") { _ in .null }
      #expect(fixture.runtime.navigation[tab] == [.refuse(true)])
      let result = try await fixture.ask(.reload, ["tab": .string(tab)])
      #expect(result["url"] == .string(url))
      #expect(fixture.runtime.navigation[tab] == [.refuse(true), .refuse(true), .allow(url)])
      #expect(
        fixture.store.engine?.tabEngines[fixture.front]?.localPage == .allowed(URL(string: url)!))
    }

    @Test func aDeniedLocalReloadNeverFallsBackToOrdinaryNavigation() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      try #require(await fixture.titlesArrived())
      let tab = fixture.front.uuidString
      let url = "http://127.0.0.1:8080/busy.html"
      fixture.runtime.onTabChanged?(tab, url, "Page", false, false, false)
      fixture.runtime.navigation[tab] = []
      fixture.runtime.supportsAllowance = false
      let reload = Task { try await fixture.ask(.reload, ["tab": .string(tab)]) }
      #expect(await code(of: reload) == .pageError)
      #expect(fixture.runtime.navigation[tab] == [.refuse(true), .allow(url)])
    }

    @Test func movingAUserLocalPageReinstallsOnlyItsOwnAllowance() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      try #require(await fixture.titlesArrived())
      let id = fixture.front.uuidString
      let url = "http://localhost:4000/move"
      fixture.runtime.onTabChanged?(id, url, "Page", false, false, false)
      _ = try await fixture.tabs.watch(id, by: "Recorder") { _ in .null }
      let window = try await fixture.ask(.windowOpen, ["url": "https://new.example"])
      fixture.runtime.navigation[id] = []
      _ = try await fixture.ask(.tabMove, ["tab": .string(id), "window": window["id"] ?? .null])
      _ = try await fixture.use(fixture.front)
      #expect(fixture.runtime.navigation[id]?.prefix(3) == [.open(""), .refuse(true), .allow(url)])
    }

    @Test func allowedLocalhostPageOpensSameOriginChildButRefusesOtherPortHostPublicAndLeave()
      async throws
    {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      try #require(await fixture.titlesArrived())
      let engine = try #require(fixture.store.engine)
      let openerID = fixture.front

      func openChild(from opener: UUID, url: String) throws -> UUID {
        try fixture.runtime.openFromPage(opener, url: url)
      }

      // 1. Localhost page explicitly allowed via goto opens its own same-origin popup/child -> works.
      _ = try await fixture.ask(
        .goto, ["tab": fixture.id(openerID), "url": "http://127.0.0.1:49168/opener", "timeout": 0])
      let sameOriginChild = try openChild(from: openerID, url: "http://127.0.0.1:49168/popup")
      #expect(
        fixture.runtime.navigation[sameOriginChild.uuidString]
          == [.allow("http://127.0.0.1:49168/popup")])
      #expect(engine.tabEngines[sameOriginChild]?.refusesLocalNetwork == true)

      // 2. Localhost page opens another port, another host, or a private address -> refused.
      for deniedURL in [
        "http://127.0.0.1:49169/other-port",
        "http://localhost:49168/other-host",
        "http://192.168.1.5:49168/private",
      ] {
        let deniedChild = try openChild(from: openerID, url: deniedURL)
        #expect(fixture.runtime.navigation[deniedChild.uuidString] == nil)
        #expect(engine.tabEngines[deniedChild]?.refusesLocalNetwork == true)
        #expect(engine.tabEngines[deniedChild]?.localPage == nil)
      }

      // 3. Public page opens localhost -> refused.
      _ = try await fixture.ask(
        .goto, ["tab": fixture.id(openerID), "url": "https://public.example/page", "timeout": 0])
      let publicToLocal = try openChild(from: openerID, url: "http://127.0.0.1:49168/secret")
      #expect(fixture.runtime.navigation[publicToLocal.uuidString] == nil)
      #expect(engine.tabEngines[publicToLocal]?.refusesLocalNetwork == true)
      #expect(engine.tabEngines[publicToLocal]?.localPage == nil)

      // 4. Public page opens a tab that redirects to localhost -> refused.
      let redirectChild = try openChild(from: openerID, url: "https://public.example/bounce")
      fixture.runtime.onTabChanged?(
        redirectChild.uuidString, "http://127.0.0.1:49168/secret", "Blocked", false, false, false)
      #expect(fixture.runtime.navigation[redirectChild.uuidString] == nil)
      #expect(engine.tabEngines[redirectChild]?.localPage == nil)

      // 5. Same-origin navigation (/ -> /login via pushState AND real navigation) keeps allowance.
      _ = try await fixture.ask(
        .goto, ["tab": fixture.id(openerID), "url": "http://127.0.0.1:49168/", "timeout": 0])
      // pushState (no loading transition):
      fixture.runtime.onTabChanged?(
        openerID.uuidString, "http://127.0.0.1:49168/login", "Login", false, true, false)
      #expect(
        engine.tabEngines[openerID]?.localPage
          == .allowed(try #require(URL(string: "http://127.0.0.1:49168/login"))))
      let afterPushState = try openChild(
        from: openerID, url: "http://127.0.0.1:49168/oauth-popup")
      #expect(
        fixture.runtime.navigation[afterPushState.uuidString]
          == [.allow("http://127.0.0.1:49168/oauth-popup")])

      // Real same-origin navigation (loading: true -> false):
      fixture.runtime.onTabChanged?(
        openerID.uuidString, "http://127.0.0.1:49168/dashboard", "Dashboard", true, true, false)
      fixture.runtime.onTabChanged?(
        openerID.uuidString, "http://127.0.0.1:49168/dashboard", "Dashboard", false, true, false)
      #expect(
        engine.tabEngines[openerID]?.localPage
          == .allowed(try #require(URL(string: "http://127.0.0.1:49168/dashboard"))))
      let afterRealNav = try openChild(
        from: openerID, url: "http://127.0.0.1:49168/settings-popup")
      #expect(
        fixture.runtime.navigation[afterRealNav.uuidString]
          == [.allow("http://127.0.0.1:49168/settings-popup")])

      // 6. Leaving to a public page clears the allowance; returning to localhost by the page stays refused.
      fixture.runtime.onTabChanged?(
        openerID.uuidString, "https://elsewhere.example/done", "Done", false, true, false)
      #expect(engine.tabEngines[openerID]?.localPage == nil)
      fixture.runtime.onTabChanged?(
        openerID.uuidString, "http://127.0.0.1:49168/", "Back", false, true, false)
      #expect(engine.tabEngines[openerID]?.localPage == nil)
      let afterReturn = try openChild(from: openerID, url: "http://127.0.0.1:49168/again")
      #expect(fixture.runtime.navigation[afterReturn.uuidString] == nil)
      #expect(engine.tabEngines[afterReturn]?.localPage == nil)

      // Child leaving its allowed localhost page also loses its allowance.
      fixture.runtime.onTabChanged?(
        sameOriginChild.uuidString, "https://elsewhere.example/done", "Done", false, false, false)
      #expect(engine.tabEngines[sameOriginChild]?.localPage == nil)
      let afterLeave = try openChild(from: sameOriginChild, url: "http://127.0.0.1:49168/again")
      #expect(fixture.runtime.navigation[afterLeave.uuidString] == nil)
      #expect(engine.tabEngines[afterLeave]?.localPage == nil)
    }

    @Test func redirectCannotGrantANewLocalAllowance() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      try #require(await fixture.titlesArrived())
      let tab = fixture.front.uuidString
      fixture.runtime.onTabChanged?(tab, "http://localhost:8000/", "Page", false, false, false)
      _ = try await fixture.use(fixture.front)
      fixture.runtime.onTabChanged?(tab, "http://localhost:8001/", "Page", false, false, false)
      _ = try await fixture.use(fixture.front)
      #expect(fixture.store.engine?.tabEngines[fixture.front]?.localPage == nil)
      #expect(
        fixture.runtime.navigation[tab] == [
          .open("https://front.example"), .refuse(true), .refuse(true),
        ])
    }

    @Test func refusesWhatIsNoAddressOfTheWeb() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      for address in ["file:///etc/hosts", "javascript:1", "two words"] {
        let request = Task { try await fixture.ask(.tabOpen, ["url": .string(address)]) }
        #expect(await code(of: request) == .invalidArgument)
      }
    }

    @Test func selectsMovesAndClosesTabs() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let tab = fixture.id(fixture.behind)
      _ = try await fixture.ask(.tabMove, ["tab": tab, "index": 0])
      #expect(
        fixture.store.session.selectedSpace.tabs.map(\.id) == [fixture.behind, fixture.front])
      _ = try await fixture.ask(.tabSelect, ["tab": tab])
      #expect(fixture.selected == fixture.behind)
      _ = try await fixture.ask(.tabClose, ["tab": tab])
      #expect(fixture.store.session.selectedSpace.tabs.map(\.id) == [fixture.front])
      let gone = Task { try await fixture.ask(.tabClose, ["tab": tab]) }
      #expect(await code(of: gone) == .tabNotFound)
    }

    @Test func onlyAPageOnTheScreenGetsAPointer() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let request = AgentRequest(.click, [:], agent: "Helper")
      for (tab, name) in [(fixture.front, "Helper"), (fixture.behind, nil)] {
        _ = try await fixture.use(tab) { target in
          #expect(fixture.tabs.pointer(for: request, in: target)?.agent == name)
          return .null
        }
      }
    }

    @Test func movingAnIsolatedTabMarksTheNewHandleBeforeItsFirstLoad() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let window = try await fixture.ask(.windowOpen, ["url": "https://new.example"])
      let id = fixture.behind.uuidString
      _ = try await fixture.use(fixture.behind)
      fixture.runtime.navigation[id] = []
      let tab = fixture.id(fixture.behind)
      _ = try await fixture.ask(.tabMove, ["tab": tab, "window": window["id"] ?? .null])
      let destination = try fixture.tabs.place(of: fixture.behind).context
      #expect(destination.engine.tabEngines[fixture.behind]?.refusesLocalNetwork == true)
      // User selection, with no further agent page command to reapply a missing mark.
      destination.store.perform(.tab(space: fixture.space.id, tab: fixture.behind))
      try await waitUntil("The moved tab opens") { destination.engine.hasPage(fixture.behind) }
      #expect(
        fixture.runtime.navigation[id] == [
          .open(""), .refuse(true), .navigate("https://behind.example"),
        ])
    }

    @Test func changingSpaceProfileKeepsIsolationOnTheNewHandle() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let studio = try fixture.host.workspace.createProfile(name: "Studio")
      let id = fixture.front.uuidString
      try #require(await fixture.titlesArrived())
      _ = try await fixture.use(fixture.front)
      fixture.runtime.navigation[id] = []
      _ = try await fixture.ask(
        .spaceChange, ["space": .string(fixture.space.id.uuidString), "profile": "Studio"])
      try await waitUntil("The tab opens under the new profile") {
        fixture.runtime.profileID(forTabID: id) == studio.uuidString
      }
      #expect(
        fixture.runtime.navigation[id] == [
          .open(""), .refuse(true), .navigate("https://front.example"),
        ])
    }

    @Test func opensAWindowBehindAndMovesATabThere() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let front = fixture.host.workspace.workspace.focusedWindowID
      let window = try await fixture.ask(.windowOpen, ["url": "https://new.example"])
      #expect(window["isFront"] == false)
      #expect(window["title"] != nil)
      #expect(fixture.host.workspace.workspace.focusedWindowID == front)
      let moved = try await fixture.ask(
        .tabMove, ["tab": fixture.id(fixture.behind), "window": window["id"] ?? .null])
      #expect(moved["window"] == window["id"])
      #expect(fixture.store.session.page(forTabID: fixture.behind) == nil)
    }
  }

  private func forEver() async throws -> JSONValue {
    try await Task.sleep(for: .seconds(60))
    return .null
  }

  private func code(of request: Task<JSONValue, any Error>) async -> AgentErrorCode? {
    do {
      _ = try await request.value
      return nil
    } catch {
      return AgentError(error).code
    }
  }
#endif
