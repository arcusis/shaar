// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserTestSupport
  import Foundation
  import JavaScriptCore
  import Observation
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  @MainActor
  struct AgentPageLoadTests {
    @Observable fileprivate final class State {
      var step = 0
    }

    @Test func observationsStayArmedAcrossTimerWakes() async throws {
      let state = State()
      var checks: [Int] = []
      let wait = Task {
        try await AgentPatience.wait(.seconds(10), beginning: .now + .seconds(10)) {
          if checks.last != state.step { checks.append(state.step) }
          return state.step == 2
        }
      }
      defer { wait.cancel() }
      try #require(await eventually { !checks.isEmpty })
      try await Task.sleep(for: .milliseconds(125))
      state.step = 1
      try #require(await eventually { checks.last == 1 })
      state.step = 2
      #expect(try await wait.value)
      #expect(checks == [0, 1, 2])
    }

    @Test func unobservedOwnershipChangesAfterTheGracePeriodStillWake() async throws {
      let beginning = ContinuousClock.now + .milliseconds(30)
      var held = true
      var finished = false
      let task = Task {
        finished = try await AgentPatience.wait(.seconds(30), beginning: beginning) { !held }
      }
      defer { task.cancel() }
      try await Task.sleep(until: beginning + .milliseconds(60))
      held = false
      try #require(await eventually(within: .seconds(1)) { finished })
      try await task.value
    }

    @Test func cancelsWhileWaitingForAChange() async throws {
      let state = State()
      var started = false
      let wait = Task {
        try await AgentPatience.wait(.seconds(30), beginning: .now + .seconds(1)) {
          started = true
          return state.step != 0
        }
      }
      try #require(await eventually { started })
      wait.cancel()
      await #expect(throws: CancellationError.self) { try await wait.value }
      state.step = 1
    }

    @Test func fallsBackForUnobservedStateAndHonorsTheDeadline() async throws {
      var checks = 0
      let found = try await AgentPatience.wait(.seconds(10)) {
        checks += 1
        return checks == 3
      }
      #expect(found)
      #expect(try await !AgentPatience.wait(.milliseconds(5)) { false })
      #expect(try await AgentPatience.wait(.zero) { true })
    }

    @Test func loadOptionsKeepExistingDefaultsAndTimeoutLimits() {
      #expect(AgentRequest(.goto).patience.until == .load)
      #expect(AgentRequest(.goto).patience.timeout == .seconds(30))
      #expect(AgentRequest(.goto, ["timeout": -1]).patience.timeout == .zero)
      #expect(AgentRequest(.goto, ["timeout": 600_001]).patience.timeout == .seconds(600))
    }
  }

  // AgentTabsFixture shares tab ownership with the other tests in this serialized suite.
  extension AgentTabsTests {
    @Test func fiftyConcurrentEngineWaitersShareOneObservationRegistration() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      try #require(await fixture.titlesArrived())
      let engine = try #require(fixture.store.engine)
      var release = false
      let tasks = (0..<50).map { _ in
        Task {
          try await AgentPatience.wait(.seconds(5), on: engine) { release }
        }
      }
      try #require(await eventually { AgentEngineWaiters.activeObservationCount(for: engine) == 1 })
      #expect(AgentEngineWaiters.activeObservationCount(for: engine) == 1)
      release = true
      AgentEngineWaiters.poke(engine)
      for task in tasks {
        #expect(try await task.value)
      }
      #expect(AgentEngineWaiters.activeObservationCount(for: engine) == 0)
    }

    @Test func mutatingFailedTabsAloneEndsWaitImmediately() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      try #require(await fixture.titlesArrived())
      let engine = try #require(fixture.store.engine)
      // Use a real tab in wantedTabs: reconcile() prunes unknown UUIDs from failedTabs.
      let tab = fixture.front
      var checks = 0
      let task = Task {
        try await AgentPatience.wait(.seconds(30), on: engine, pollInterval: .seconds(60)) {
          checks += 1
          return engine.failedTabs.contains(tab)
        }
      }
      defer { task.cancel() }
      // Wait until the initial check ran and the waiter is registered. Because pollInterval (60s)
      // exceeds the 30s deadline, the fallback timer cannot end this wait; only failedTabs.didSet can.
      try #require(
        await eventually {
          checks == 1 && AgentEngineWaiters.activeObservationCount(for: engine) == 1
        })
      engine.failedTabs.insert(tab)
      engine.reconcile()
      #expect(try await task.value)
      #expect(AgentEngineWaiters.activeObservationCount(for: engine) == 0)
    }
    @Test func closingTheWindowDuringASlowLoadEndsTheWait() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      try #require(await fixture.titlesArrived())
      let engine = try #require(fixture.store.engine)
      let load = AgentPageLoad(of: fixture.front, in: engine)
      fixture.runtime.finishesLoading = false
      _ = try await fixture.ask(
        .goto, ["tab": fixture.id(fixture.front), "url": "slow.example", "waitUntil": "none"])
      try #require(await eventually { engine.pages[fixture.front]?.loading == true })
      var finished = false
      let task = Task {
        try await load.wait(AgentRequest(.goto).patience)
        finished = true
      }
      defer { task.cancel() }
      try await Task.sleep(for: .milliseconds(1_100))
      #expect(!finished)
      fixture.runtime.onWindowClosed?(engine.windowID, false)
      try #require(await eventually(within: .seconds(1)) { finished })
      try await task.value
    }

    @Test func earlyCommitRetriesBeforeLoadWithoutAnotherCommit() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      try #require(await fixture.titlesArrived())
      let runtime = fixture.runtime
      runtime.capturesScripts = true
      defer { runtime.scripts.removeAll() }
      runtime.finishesLoading = false
      let tab = fixture.front.uuidString
      let wait = Task {
        try await fixture.ask(
          .goto, ["tab": .string(tab), "url": "slow.example", "waitUntil": "domcontentloaded"])
      }
      defer { wait.cancel() }
      try #require(await eventually { fixture.store.engine?.pages[fixture.front]?.loading == true })
      runtime.onDocumentCommitted?(tab, fixture.profile.id.uuidString, false)
      try #require(await eventually { runtime.scripts.count == 1 })
      runtime.scripts[0].1(nil, NSError(domain: "org.arcusis.shaar.engine.devtools", code: 13))
      try #require(await eventually(within: .seconds(2)) { runtime.scripts.count == 2 })
      runtime.scripts[1].1(["result": ["value": false]], nil)
      try #require(await eventually(within: .seconds(2)) { runtime.scripts.count == 3 })
      let start = ContinuousClock.now
      runtime.scripts[2].1(["result": ["value": true]], nil)
      #expect(try await wait.value["isLoading"] == true)
      #expect(ContinuousClock.now - start < .seconds(10))
    }

    @Test func fragmentJumpsFinishWhenTheAddressChanges() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      try #require(await fixture.titlesArrived())
      let engine = try #require(fixture.store.engine)
      let tab = fixture.front
      for suffix in ["#first", "#second", ""] {
        let load = AgentPageLoad(of: tab, in: engine)
        let url = try #require(URL(string: "https://front.example" + suffix))
        let grace = Duration.seconds(60)
        let deadline = ContinuousClock.now + grace
        let change = Task {
          fixture.store.nativeTabChanged(tab, url: url, title: "Page")
        }
        try await load.wait(
          AgentLoadOptions(timeout: grace, until: .load), beginningGrace: grace)
        await change.value
        #expect(ContinuousClock.now < deadline)
      }
    }

    @Test func aDifferentQueryStillWaitsForNavigation() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      try #require(await fixture.titlesArrived())
      let engine = try #require(fixture.store.engine)
      let load = AgentPageLoad(of: fixture.front, in: engine)
      let url = try #require(URL(string: "https://front.example?next#fragment"))
      fixture.store.nativeTabChanged(fixture.front, url: url, title: "Page")
      let start = ContinuousClock.now
      try await load.wait(AgentRequest(.goto).patience)
      #expect(ContinuousClock.now - start >= .seconds(1))
    }

    @Test func gotoCanReturnBeforeTheFirstLoadCallback() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      try #require(await fixture.titlesArrived())
      // The runtime queues the first callback on the main queue and never sends a finish.
      fixture.runtime.finishesLoading = false
      let answer = try await fixture.ask(
        .goto, ["tab": fixture.id(fixture.front), "url": "slow.example", "waitUntil": "none"])
      #expect(answer["isLoading"] == false)
      #expect(await eventually { fixture.store.engine?.pages[fixture.front]?.loading == true })
    }

    @Test func gotoWaitsForTheDOMOfTheLatestCommit() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      try #require(await fixture.titlesArrived())
      let runtime = fixture.runtime
      runtime.capturesScripts = true
      defer { runtime.scripts.removeAll() }
      let tab = fixture.front.uuidString
      let profile = fixture.profile.id.uuidString
      runtime.finishesLoading = false
      runtime.onDocumentCommitted?(tab, profile, false)
      let wait = Task {
        try await fixture.ask(
          .goto, ["tab": .string(tab), "url": "slow.example", "waitUntil": "domcontentloaded"])
      }
      defer { wait.cancel() }
      try #require(await eventually { fixture.store.engine?.pages[fixture.front]?.loading == true })
      #expect(runtime.scripts.isEmpty)
      runtime.onDocumentCommitted?(tab, profile, false)
      try #require(await eventually { runtime.scripts.count == 1 })
      runtime.onDocumentCommitted?(tab, profile, false)
      try #require(await eventually { runtime.scripts.count == 2 })
      let (script, complete) = runtime.scripts[1]
      let context = try #require(JSContext())
      context.evaluateScript(
        """
        const setTimeout = () => 1, clearTimeout = () => {};
        let fired = false, notify, timing = {domContentLoadedEventStart: 0};
        const performance = {getEntriesByType: () => [timing]};
        const document = {readyState: 'interactive', addEventListener(name, f) {
          if (name === 'DOMContentLoaded') notify = f;
        }};
        """)
      context.evaluateScript("(\(script)).then(() => fired = true)")
      #expect(!context.evaluateScript("fired").toBool())
      context.evaluateScript("notify()")
      #expect(context.evaluateScript("fired").toBool())
      context.evaluateScript("timing.domContentLoadedEventStart = 1")
      #expect(context.evaluateScript(script).isBoolean)
      #expect(context.exception == nil)
      runtime.scripts[0].1(["result": ["value": true]], nil)
      let start = ContinuousClock.now
      complete(["result": ["value": true]], nil)
      let answer = try await wait.value
      #expect(ContinuousClock.now - start < .seconds(10))
      #expect(answer["isLoading"] == true)
      #expect(answer["url"] == "https://slow.example")
    }
  }
#endif
