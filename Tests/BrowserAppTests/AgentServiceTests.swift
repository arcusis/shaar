// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  @MainActor
  final class FakeAgentTabs: AgentTabAccess {
    static let target = AgentEngineTarget(tabID: "t", profileID: "p", windowID: "w")

    func answer(_ request: AgentRequest) async throws -> JSONValue { "tabs" }

    func use(
      _ tab: String, by agent: String?,
      _ work: @escaping @MainActor (AgentEngineTarget) async throws -> JSONValue
    ) async throws -> JSONValue {
      ["turn": try await watch(tab, by: agent, work)]
    }

    func watch(
      _ tab: String, by agent: String?,
      _ work: @escaping @MainActor (AgentEngineTarget) async throws -> JSONValue
    ) async throws -> JSONValue {
      guard tab == "t" else { throw AgentError(.tabNotFound, "There is no such tab.") }
      return try await work(Self.target)
    }
  }

  @MainActor
  @Suite struct AgentServiceTests {
    private final class Part: AgentPagePart {
      let name: String

      init(_ name: String) { self.name = name }

      func answer(
        _ request: AgentRequest, in target: AgentEngineTarget
      ) async throws -> JSONValue { .string(name) }
    }

    static func service() -> AgentService {
      AgentService(
        tabs: FakeAgentTabs(), page: Part("page"), tools: Part("tools"), texts: AgentLongTexts())
    }

    @Test func givesEveryCommandToItsPart() async {
      let service = Self.service()
      let click = AgentRequest(.click, ["tab": "t", "ref": "e1"])
      #expect(await service.answer(click).result == ["turn": "page"])
      let script = AgentRequest(.eval, ["tab": "t", "script": "1"])
      #expect(await service.answer(script).result == ["turn": "tools"])
      #expect(await service.answer(AgentRequest(.tabList)).result == "tabs")
      #expect(await service.answer(AgentRequest(.status)).result?["app"] == "Shaar")
    }

    @Test func whoOnlyWaitsTakesNoTurn() async {
      let service = Self.service()
      let wait = AgentRequest(.wait, ["tab": "t", "load": true])
      #expect(await service.answer(wait).result == "page")
      #expect(await service.answer(AgentRequest(.console, ["tab": "t"])).result == "tools")
    }

    @Test func saysWhatIsWrong() async {
      let service = Self.service()
      #expect(await service.answer(AgentRequest(.back)).error?.code == .invalidArgument)
      let text = AgentRequest(.text, ["tab": "x"])
      #expect(await service.answer(text).error?.code == .tabNotFound)
    }

    @Test(arguments: [
      (5, AgentErrorCode.tabNotFound), (8, .unsupported), (11, .timeout), (13, .pageError),
      (14, .notRunning), (15, .unsupported),
    ])
    func explainsErrorsOfTheEngine(number: Int, code: AgentErrorCode) {
      let error = NSError(domain: "org.arcusis.shaar.engine.devtools", code: number)
      #expect(AgentError(error).code == code)
    }

    @Test func explainsOtherErrors() {
      #expect(AgentError(CancellationError()).code == .timeout)
      #expect(AgentError(CocoaError(.fileNoSuchFile)).code == .internalError)
    }
  }
#endif
