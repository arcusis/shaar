// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserTestSupport
  import Foundation
  import ShaarAgentProtocol
  import Testing
  import WebKit

  @testable import ArcusisBrowser

  @MainActor
  struct AgentPageWaitTests {
    private let engine = FakeAgentEngine()
    private var page: AgentPageInput {
      AgentPageInput(
        engine: engine,
        target: AgentEngineTarget(tabID: "tab", profileID: "profile", windowID: "window"))
    }

    @Test func eachWaitStartsFastAndCapsItsDelay() {
      var backoff = AgentPageWait.Backoff()
      let delays = (0..<7).map { _ in backoff.next() }
      #expect(delays == [20, 40, 80, 150, 150, 150, 150].map { Duration.milliseconds($0) })
      var another = AgentPageWait.Backoff()
      #expect(another.next() == .milliseconds(20))
    }

    @Test func oneAwaitedEvaluationForTheWholeMutation() async throws {
      engine.onCall = { _ in try await Task.sleep(for: .milliseconds(80)) }
      engine.scriptResult = true
      try await page.wait(for: AgentPageWait(AgentRequest(.wait, ["text": "Ready"])))
      let calls = engine.params(of: .script)
      try #require(calls.count == 1)
      #expect(calls[0]["awaitPromise"] as? Bool == true)
      #expect(calls[0]["returnByValue"] as? Bool == true)
      let script = try #require(calls[0]["expression"] as? String)
      #expect(script.contains("new MutationObserver"))
      #expect(script.contains("finish(false), 1000)"))
    }

    @Test func rearmsAfterAChunkAndAcrossNavigation() async throws {
      engine.onCall = { [unowned engine] _ in
        switch engine.calls.count {
        case 1: engine.scriptResult = false
        case 2: throw AgentError(.pageError, "No execution context")
        case 3: throw AgentError(.invalidArgument, "Execution context was destroyed.")
        case 4: throw AgentError(.invalidArgument, "Cannot find context with specified id")
        default: engine.scriptResult = true
        }
      }
      try await page.wait(for: AgentPageWait(AgentRequest(.wait, ["url": "ready"])))
      #expect(engine.calls.count == 5)
    }

    @Test(arguments: [AgentError.tabIsGone, AgentError(.invalidArgument, "Bad selector")])
    func permanentErrorsStopImmediately(_ error: AgentError) async {
      engine.onCall = { _ in throw error }
      await #expect(throws: error) {
        try await page.wait(for: AgentPageWait(AgentRequest(.wait, ["selector": "["])))
      }
      #expect(engine.calls.count == 1)
    }

    @Test func cancellingAnOutstandingPromiseDoesNotRetryOrBecomeATimeout() async throws {
      engine.onCall = { _ in try await Task.sleep(for: .seconds(600)) }
      let task = Task {
        try await page.wait(for: AgentPageWait(AgentRequest(.wait, ["load": true])))
      }
      defer { task.cancel() }
      try #require(await eventually { !engine.calls.isEmpty })
      task.cancel()
      await #expect(throws: CancellationError.self) { try await task.value }
      #expect(engine.calls.count == 1)
    }

    @Test func anUnownedTargetEndsTheWaitAtTheBridge() async {
      let runtime = AgentTabsRuntime()
      let input = AgentPageInput(
        engine: ChromiumAgentEngine(runtime: runtime), target: page.target)
      await #expect(throws: AgentError.tabIsGone) {
        try await input.wait(for: AgentPageWait(AgentRequest(.wait, ["text": "Ready"])))
      }
      #expect(runtime.scripts.isEmpty)
    }

    @Test func shortTimeoutBoundsTheRendererAndTheCaller() async throws {
      let wait = AgentPageWait(AgentRequest(.wait, ["load": true, "timeout": 1]))
      #expect(wait.patience == .milliseconds(200))
      #expect(AgentPageWait(AgentRequest(.wait, ["timeout": 600_001])).patience == .seconds(600))
      // A busy main actor can exhaust a short deadline before the work task even starts.
      // Check the renderer budget directly, independently of that scheduling delay.
      engine.scriptResult = true
      var budget = 0
      try await page.waitForScript(until: .now + wait.patience) { timeout in
        budget = timeout
        return wait.script(timeout: timeout)
      }
      #expect((1...200).contains(budget))
      engine.onCall = { _ in try await Task.sleep(for: .seconds(600)) }
      await #expect(throws: AgentError(.timeout, "The page did not get there in time.")) {
        try await page.wait(for: wait)
      }
    }

    // Run the actual promise against a rendered DOM without attaching the view to a window.
    private func check(
      _ params: [String: JSONValue], setup: String = "", after: String = "",
      result: String = "return await pending", timeout: Int = 2_000
    ) async throws -> Bool {
      let config = WKWebViewConfiguration()
      config.websiteDataStore = .nonPersistent()
      let view = WKWebView(
        frame: CGRect(x: 0, y: 0, width: 600, height: 400), configuration: config)
      view.loadHTMLString("<!doctype html><body></body>", baseURL: nil)
      defer { view.stopLoading() }
      try #require(await eventually { !view.isLoading })
      let script = AgentPageWait(AgentRequest(.wait, params)).script(timeout: timeout)
      let answer = try await view.callAsyncJavaScript(
        """
        const body = document.body;
        \(setup)
        const pending = \(script);
        \(after)
        \(result)
        """, contentWorld: .page)
      return try #require(answer as? Bool)
    }

    @Test func usesRenderedTextEvenWhenItDoesNotOccurInSource() async throws {
      let setup = """
        body.innerHTML = `<div style="text-transform:uppercase">hello
            world</div><div>Bob's <span hidden>old</span>"book"</div>`;
        """
      #expect(try await check(["text": "HELLO WORLD\nBob's \"book\""], setup: setup))
      #expect(try await check(["noText": "old"], setup: setup))
    }

    // Only allow microtasks to run, so the fallback timer cannot mask a missed mutation.
    private static let beforeTimer = """
      let matched = false;
      pending.then(value => matched = value);
      await Promise.resolve();
      await Promise.resolve();
      return matched;
      """

    @Test func observesCharacterDataInSameOriginFrames() async throws {
      let setup = """
        const frame = document.createElement('iframe');
        await new Promise(resolve => { frame.onload = resolve; body.append(frame); });
        const child = frame.contentDocument.body;
        child.textContent = 'Waiting';
        const setInterval = () => 0;
        """
      #expect(
        try await check(
          ["text": "Ready"], setup: setup, after: "child.firstChild.data = 'Ready'"))
    }

    @Test func absenceWaitsForRemovalAndForEveryMatchToBeHidden() async throws {
      let setup = "body.innerHTML = '<i>Loading</i><i hidden>Loading</i>'"
      let after = """
        let early = false;
        pending.then(value => early = value);
        await Promise.resolve();
        if (early) return false;
        """
      #expect(
        try await check(
          ["noText": "Loading"], setup: setup, after: after + "body.firstChild.remove()",
          result: Self.beforeTimer))
      #expect(
        try await check(
          ["hidden": "i"], setup: setup, after: after + "body.firstChild.hidden = true",
          result: Self.beforeTimer))
      #expect(try await check(["hidden": ".missing"]))
    }

    @Test func checksCSSOnlyChangesWithoutAMutation() async throws {
      #expect(
        try await check(
          ["selector": "#box"],
          setup: "body.innerHTML = '<style>#box{display:none}</style><div id=box>Ready</div>'",
          after: "document.styleSheets[0].deleteRule(0)"))
    }

    @Test func resolvesLoadAndSameDocumentURL() async throws {
      #expect(try await check(["load": true]))
      #expect(try await check(["url": "#ready"], after: "location.hash = 'ready'"))
    }

    @Test func expiryAndSelectorErrorsReleaseObserverAndTimers() async throws {
      let setup = """
        let disconnected = false, cleared = false, stopped = false;
        const MutationObserver = class extends window.MutationObserver {
          observe(...args) { disconnected = false; super.observe(...args); }
          disconnect() { disconnected = true; super.disconnect(); }
        };
        const clearInterval = id => { cleared = true; window.clearInterval(id); };
        const clearTimeout = id => { stopped = true; window.clearTimeout(id); };
        """
      let clean = "disconnected && cleared && stopped"
      #expect(
        try await check(
          ["text": "missing"], setup: setup, result: "return !(await pending) && \(clean)",
          timeout: 5))
      #expect(
        try await check(
          ["hidden": "["], setup: setup,
          result: """
            try { await pending; return false; }
            catch (error) { return error.name === 'SyntaxError' && \(clean); }
            """))
    }
  }
#endif
