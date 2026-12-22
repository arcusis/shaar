// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import ChromiumBridge
  import Foundation
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  @MainActor @Suite struct AgentEngineTests {
    private static let target = AgentEngineTarget(tabID: "T", profileID: "P", windowID: "W")

    /// All of them read the page or do what a user could do with it. A new one needs a decision.
    @Test func onlyTheseCommandsReachTheEngine() {
      #expect(
        Set(AgentEngineCommand.allCases.map(\.rawValue)) == [
          "DOM.enable", "DOM.getDocument", "DOM.getBoxModel", "DOM.describeNode", "DOM.focus",
          "DOM.scrollIntoViewIfNeeded", "DOM.setFileInputFiles", "Accessibility.enable",
          "Accessibility.getFullAXTree", "Page.captureScreenshot", "Page.getLayoutMetrics",
          "Input.dispatchMouseEvent",
          "Input.dispatchKeyEvent", "Input.insertText",
        ])
    }

    @Test func aCommandReachesTheTabAndItsAnswerComesBack() async throws {
      let runtime = AgentEngineRuntime { $0(["ok": true], nil) }
      let engine = ChromiumAgentEngine(runtime: runtime)
      #expect(engine.supportsAgents)
      let reply = try await engine.call(.key, ["key": "a"], in: Self.target)
      #expect(reply["ok"] as? Bool == true)
      #expect(runtime.calls == [["Input.dispatchKeyEvent", "a", "T", "P", "W"]])
    }

    @Test func anOlderEngineIsNotAsked() async throws {
      let runtime = AgentEngineRuntime(supported: false) { $0([:], nil) }
      let engine = ChromiumAgentEngine(runtime: runtime)
      #expect(!engine.supportsAgents)
      let error = await #expect(throws: AgentControlError.self) {
        _ = try await engine.call(.pageTree, in: Self.target)
      }
      #expect(error?.code == .unsupportedEngineCapability)
      #expect(runtime.calls.isEmpty)
    }

    @Test func anErrorOfTheEngineIsNotAnAnswer() async throws {
      let failure = NSError(domain: AgentEngineFailure.errorDomain, code: 10)
      let engine = AgentEngineRuntime { $0(["ok": true], failure) }
      let error = await #expect(throws: NSError.self) {
        _ = try await ChromiumAgentEngine(runtime: engine).call(.pageTree, in: Self.target)
      }
      #expect(error == failure)
      let silent = AgentEngineRuntime { $0(nil, nil) }
      let none = await #expect(throws: AgentControlError.self) {
        _ = try await ChromiumAgentEngine(runtime: silent).call(.pageTree, in: Self.target)
      }
      #expect(none?.code == .engineError)
    }

    @Test(.timeLimit(.minutes(1)))
    func aStopDoesNotWaitForTheEngine() async throws {
      let (asked, wasAsked) = AsyncStream.makeStream(of: Void.self)
      var late: AgentEngineRuntime.Completion?
      let runtime = AgentEngineRuntime {
        late = $0
        wasAsked.yield()
      }
      let engine = ChromiumAgentEngine(runtime: runtime)
      let task = Task { _ = try await engine.call(.pageTree, in: Self.target) }
      for await _ in asked { break }
      task.cancel()
      await #expect(throws: CancellationError.self) { try await task.value }
      late?(["ok": true], nil)
    }

    @Test func nothingIsSentAfterAStop() async throws {
      let runtime = AgentEngineRuntime { $0([:], nil) }
      let engine = ChromiumAgentEngine(runtime: runtime)
      let task = Task { _ = try await engine.call(.mouse, in: Self.target) }
      task.cancel()
      await #expect(throws: CancellationError.self) { try await task.value }
      #expect(runtime.calls.isEmpty)
    }

    // MARK: - What the agent is told

    private static func engineError(_ code: Int, domain: String = AgentEngineFailure.errorDomain)
      -> NSError
    {
      NSError(
        domain: domain, code: code, userInfo: [NSLocalizedDescriptionKey: "Text from a page"])
    }

    @Test(arguments: [
      (5, AgentErrorCode.wrongProfile), (6, .windowNotFound), (7, .privateWindowRefused),
      (8, .restrictedURLRefused), (9, .permissionDenied), (10, .busy), (11, .timeout),
      (12, .engineError), (13, .engineError), (14, .appNotRunning),
      (15, .unsupportedEngineCapability),
    ])
    func anErrorOfTheEngineKeepsItsMeaning(number: Int, code: AgentErrorCode) throws {
      let failure = try #require(AgentEngineFailure(Self.engineError(number)))
      #expect(failure.controlError.code == code)
      #expect(
        AgentEngineFailure.controlError(for: Self.engineError(number)) == failure.controlError)
      #expect(!failure.controlError.message.contains("Text from a page"))
    }

    @Test func otherErrorsSayNothingAboutThePage() {
      let own = AgentControlError(.staleRef, "Take a new snapshot.")
      #expect(AgentEngineFailure.controlError(for: own) == own)
      for error in [
        Self.engineError(8, domain: "other"), Self.engineError(1), Self.engineError(-32000),
        Self.engineError(99),
      ] {
        #expect(AgentEngineFailure(error) == nil)
        let told = AgentEngineFailure.controlError(for: error)
        #expect(told.code == .engineError)
        #expect(!told.message.contains("Text from a page"))
      }
    }

    @Test func onlyTheUserKeepsAnAgentOut() {
      #expect(AgentStopReason.userStopped.isUserStop)
      #expect(AgentStopReason.userTookOver.isUserStop)
      #expect(!AgentStopReason.windowClosed.isUserStop)
      #expect(!AgentStopReason.approvalRevoked.isUserStop)
    }
  }

  private final class AgentEngineRuntime: ARCChromiumRuntime {
    typealias Completion = @MainActor ([String: Any]?, (any Error)?) -> Void

    private let supported: Bool
    private let answer: (@escaping Completion) -> Void
    private(set) var calls: [[String]] = []

    init(supported: Bool = true, answer: @escaping (@escaping Completion) -> Void) {
      self.supported = supported
      self.answer = answer
      super.init()
    }

    override var automationSupported: Bool { supported }

    override func automationCall(
      _ method: String, params: [AnyHashable: Any], tabID: String, profileID: String,
      windowID: String, completion: @escaping Completion
    ) {
      calls.append([method, params["key"] as? String ?? "", tabID, profileID, windowID])
      answer(completion)
    }
  }
#endif
