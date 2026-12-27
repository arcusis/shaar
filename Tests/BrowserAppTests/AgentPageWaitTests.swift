// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import JavaScriptCore
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  @MainActor
  struct AgentPageWaitTests {
    @Test func eachWaitStartsFastAndCapsItsDelay() {
      var backoff = AgentPageWait.Backoff()
      let delays = (0..<7).map { _ in backoff.next() }
      #expect(delays == [20, 40, 80, 150, 150, 150, 150].map { Duration.milliseconds($0) })
      var another = AgentPageWait.Backoff()
      #expect(another.next() == .milliseconds(20))
    }

    @Test func retriesAfterThePreviousCallFinishes() async throws {
      let engine = FakeAgentEngine()
      let target = AgentEngineTarget(tabID: "tab", profileID: "profile", windowID: "window")
      let page = AgentPageInput(engine: engine, target: target)
      var finished: ContinuousClock.Instant?
      var delays: [Duration] = []
      engine.onCall = { [unowned engine] _ in
        if let finished { delays.append(.now - finished) }
        try await Task.sleep(for: .milliseconds(5))
        engine.scriptResult = delays.count == 3
        finished = .now
      }
      try await page.wait(for: AgentPageWait(AgentRequest(.wait, ["url": "ready"])))
      #expect(engine.calls.count == 4)
      #expect(delays[0] >= .milliseconds(20))
      #expect(delays[1] >= .milliseconds(40))
      #expect(delays[2] >= .milliseconds(80))
    }

    @Test func checksRenderedTextOnlyOnCandidates() throws {
      let context = try #require(JSContext())
      context.evaluateScript(
        """
        let reads = 0, visible = '';
        const document = {querySelectorAll: () => []};
        const body = {textContent: 'Other', get innerText() { ++reads; return visible; }};
        """)
      let script = AgentPageWait(AgentRequest(.wait, ["text": "Ready"])).isThere
      func matches() throws -> Bool {
        let value = try #require(context.evaluateScript(script))
        try #require(context.exception == nil && value.isBoolean)
        return value.toBool()
      }

      #expect(try !matches())
      context.evaluateScript("document.body = body")
      #expect(try !matches())
      #expect(context.evaluateScript("reads").toInt32() == 0)
      context.evaluateScript("body.textContent = 'Ready but hidden'")
      #expect(try !matches())
      #expect(context.evaluateScript("reads").toInt32() == 1)
      context.evaluateScript("visible = 'Ready now'")
      #expect(try matches())
      #expect(context.evaluateScript("reads").toInt32() == 2)
    }

    @Test func searchesAccessibleFramesAndQuotesTheQuery() throws {
      let context = try #require(JSContext())
      context.evaluateScript(
        #"""
        const text = 'Bob\'s "book"\n2';
        const child = {body: {textContent: text, innerText: text}, querySelectorAll: () => []};
        const document = {
          body: {textContent: '', get innerText() { throw Error('layout'); }},
          querySelectorAll: () => [{contentDocument: null}, {contentDocument: child}]
        };
        """#)
      let script = AgentPageWait(AgentRequest(.wait, ["text": "Bob's \"book\"\n2"])).isThere
      #expect(context.evaluateScript(script).toBool())
      #expect(context.exception == nil)
    }
  }
#endif
