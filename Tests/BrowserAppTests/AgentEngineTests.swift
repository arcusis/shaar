// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import ChromiumBridge
  import Foundation
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  @MainActor
  @Suite struct AgentEngineTests {
    private static let target = AgentEngineTarget(tabID: "T", profileID: "P", windowID: "W")

    @Test func aCommandReachesTheTabAndItsAnswerComesBack() async throws {
      let runtime = RuntimeThatAnswers { $0(["ok": true], nil) }
      let engine = ChromiumAgentEngine(runtime: runtime)
      #expect(try await engine.call(.key, ["key": "a"], in: Self.target)["ok"] as? Bool == true)
      #expect(try await engine.call(.script, [:], in: Self.target)["ok"] as? Bool == true)
      _ = try await engine.call(.accessibilityNode, ["backendNodeId": 6], in: Self.target)
      #expect(
        runtime.calls == [
          ["automation", "Input.dispatchKeyEvent", "a", "T", "P", "W"],
          ["developer", "Runtime.evaluate", "", "T", "P", "W"],
          ["inspector", "Accessibility.getPartialAXTree", "", "T", "P", "W"],
        ])
    }

    @Test func anErrorOfTheEngineIsNotAnAnswer() async throws {
      let failure = NSError(domain: "org.arcusis.shaar.engine.devtools", code: 5)
      let failing = ChromiumAgentEngine(runtime: RuntimeThatAnswers { $0(["ok": true], failure) })
      #expect(await code(of: failing) == .tabNotFound)
      let silent = ChromiumAgentEngine(runtime: RuntimeThatAnswers { $0(nil, nil) })
      #expect(await code(of: silent) == .pageError)
    }

    /// A tab can close or change its window before Shaar asks again and while the engine works.
    @Test(arguments: [nil, "other"]) func whoAsksATabThatIsGoneIsToldSo(window: String?) async {
      let vague = NSError(domain: "com.arcusis.browser.chromium", code: 1)
      let runtime = RuntimeThatAnswers { $0(nil, vague) }
      let engine = ChromiumAgentEngine(runtime: runtime)
      #expect(await code(of: engine) == .internalError)
      runtime.home = window
      #expect(await code(of: engine) == .tabNotFound)
      // What the engine says clearly stays.
      let closing = RuntimeThatAnswers {
        $0(nil, NSError(domain: "org.arcusis.shaar.engine.devtools", code: 14))
      }
      closing.home = window
      #expect(await code(of: ChromiumAgentEngine(runtime: closing)) == .notRunning)
    }

    private func code(of engine: ChromiumAgentEngine) async -> AgentErrorCode? {
      do {
        _ = try await engine.call(.pageTree, [:], in: Self.target)
        return nil
      } catch {
        return AgentError(error).code
      }
    }

    @Test(.timeLimit(.minutes(1)))
    func theEndDoesNotWaitForTheEngine() async throws {
      let (asked, wasAsked) = AsyncStream.makeStream(of: Void.self)
      var late: RuntimeThatAnswers.Completion?
      let runtime = RuntimeThatAnswers {
        late = $0
        wasAsked.yield()
      }
      let engine = ChromiumAgentEngine(runtime: runtime)
      let task = Task { _ = try await engine.call(.pageTree, [:], in: Self.target) }
      for await _ in asked { break }
      task.cancel()
      await #expect(throws: CancellationError.self) { try await task.value }
      late?(["ok": true], nil)
    }

    @Test func nothingIsSentAfterTheEnd() async throws {
      let runtime = RuntimeThatAnswers { $0([:], nil) }
      let engine = ChromiumAgentEngine(runtime: runtime)
      let task = Task { _ = try await engine.call(.mouse, [:], in: Self.target) }
      task.cancel()
      await #expect(throws: CancellationError.self) { try await task.value }
      #expect(runtime.calls.isEmpty)
    }

    @Test(arguments: [
      (5, AgentErrorCode.tabNotFound), (6, .tabNotFound), (7, .unsupported), (8, .unsupported),
      (9, .unsupported), (13, .pageError), (14, .notRunning), (15, .unsupported),
    ])
    func anErrorOfTheEngineKeepsItsMeaning(number: Int, code: AgentErrorCode) {
      let error = NSError(domain: "org.arcusis.shaar.engine.devtools", code: number)
      #expect(AgentError(error).code == code)
    }

    @Test func otherErrorsStayWhatTheyAre() {
      let own = AgentError(.notVisible, "This element is gone.")
      #expect(AgentError(own as any Error).message == own.message)
      #expect(AgentError(CancellationError()).code == .timeout)
      #expect(AgentError(NSError(domain: "other", code: 5)).code == .internalError)
    }
  }

  private final class RuntimeThatAnswers: ARCChromiumRuntime {
    typealias Completion = @MainActor ([String: Any]?, (any Error)?) -> Void

    private let answer: (@escaping Completion) -> Void
    private(set) var calls: [[String]] = []
    var home: String? = "W"

    init(answer: @escaping (@escaping Completion) -> Void) {
      self.answer = answer
      super.init()
    }

    override func windowID(forTabID tabID: String) -> String? { home }

    override func automationCall(
      _ method: String, params: [AnyHashable: Any], tabID: String, profileID: String,
      windowID: String, completion: @escaping Completion
    ) {
      calls.append([
        "automation", method, params["key"] as? String ?? "", tabID, profileID, windowID,
      ])
      answer(completion)
    }

    override func inspectorCall(
      _ method: String, params: [AnyHashable: Any], tabID: String, profileID: String,
      windowID: String, completion: @escaping Completion
    ) {
      calls.append(["inspector", method, "", tabID, profileID, windowID])
      answer(completion)
    }

    override func developerCall(
      _ method: String, params: [AnyHashable: Any], tabID: String, profileID: String,
      windowID: String, completion: @escaping Completion
    ) {
      calls.append(["developer", method, "", tabID, profileID, windowID])
      answer(completion)
    }
  }
#endif
