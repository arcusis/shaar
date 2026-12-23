// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserTestSupport
  import Foundation
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  @MainActor
  @Suite struct AgentTabUseTests {
    private let tab = UUID()

    private func dialog(_ kind: String, text: String = "") throws -> JavaScriptDialogRequest {
      try #require(
        JavaScriptDialogRequest(payload: [
          "id": "d1", "profileID": UUID().uuidString, "tabID": tab.uuidString,
          "pageURL": "https://example.com", "origin": "https://example.com", "dialogType": kind,
          "message": "Hello", "defaultPrompt": text,
        ]))
    }

    @Test func theSignEndsSomeTimeAfterTheLastCommand() async throws {
      let use = AgentTabUse(lasting: .milliseconds(100))
      try await use.run(in: tab, by: "Helper") {
        try await Task.sleep(for: .milliseconds(300))
        #expect(use.names[tab] == "Helper")
      }
      #expect(await eventually { use.names[tab] == nil })
    }

    @Test func theSignStaysAsLongAsAnAgentWatches() async throws {
      let use = AgentTabUse(lasting: .milliseconds(100))
      try await use.watch(in: tab, by: "Helper") {
        try await Task.sleep(for: .milliseconds(300))
        #expect(use.names[tab] == "Helper")
      }
      #expect(await eventually { use.names[tab] == nil })
    }

    @Test func stopInTheMomentAWatchBeginsLeavesNoSign() async throws {
      let use = AgentTabUse()
      let watch = Task { try await use.watch(in: tab, by: "Helper") {} }
      Task { use.stop(tab) }
      await #expect(throws: AgentError.self) { try await watch.value }
      #expect(use.names.isEmpty)
    }

    @Test func aDialogThatNobodySeesGetsANoWhenTheAgentIsGone() async throws {
      let use = AgentTabUse(lasting: .milliseconds(100))
      use.mark(tab, by: nil)
      var answers: [Bool] = []
      #expect(
        try use.keep(dialog("confirm"), isShown: false) { isAccepted, _ in
          answers.append(isAccepted)
        })
      #expect(await eventually { answers == [false] })
      try use.check(tab)
    }

    @Test func aDialogOnTheScreenStaysForTheUser() async throws {
      let use = AgentTabUse(lasting: .milliseconds(50))
      use.mark(tab, by: nil)
      var answers = 0
      #expect(try use.keep(dialog("confirm"), isShown: true) { _, _ in answers += 1 })
      #expect(await eventually { use.names[tab] == nil })
      #expect(answers == 0)
      use.forgetDialog("d1")
      try use.check(tab)
    }

    @Test func aPromptWithoutTextKeepsWhatThePageSuggests() throws {
      let use = AgentTabUse()
      var inputs: [String?] = []
      for text in [nil, "mine"] {
        _ = try use.keep(dialog("prompt", text: "suggested"), isShown: true) { _, input in
          inputs.append(input)
        }
        #expect(use.answerDialog(in: tab, accepting: true, text: text) != nil)
      }
      #expect(inputs == ["suggested", "mine"])
      #expect(use.answerDialog(in: tab, accepting: true, text: nil) == nil)
    }

    @Test func whatWaitsForATabThatIsTakenBackNeverHappens() async throws {
      let use = AgentTabUse()
      var log: [String] = []
      func work(_ name: String) -> Task<Void, any Error> {
        Task {
          try await use.run(in: tab, by: nil) {
            log.append(name)
            try await Task.sleep(for: .seconds(60))
          }
        }
      }
      let first = work("first")
      #expect(await eventually { log == ["first"] })
      let second = work("second")
      // The second one has to be in the queue when the user stops the tab.
      try await Task.sleep(for: .milliseconds(100))
      use.stop(tab)
      use.allow(tab)
      for work in [first, second] {
        let result = await work.result
        #expect(throws: AgentError.self) { try result.get() }
      }
      #expect(log == ["first"])
    }

    @Test func switchingOffEndsAllWork() async throws {
      let use = AgentTabUse()
      let work = Task {
        try await use.run(in: tab, by: nil) { try await Task.sleep(for: .seconds(60)) }
      }
      #expect(await eventually { use.names[tab] != nil })
      use.stop(UUID())
      use.endAll()
      let result = await work.result
      #expect(throws: (any Error).self) { try result.get() }
      #expect(use.names.isEmpty && use.stopped.isEmpty)
    }

    @Test(arguments: [AgentErrorCode.stoppedByUser, .switchedOff])
    func whatIsDoneInTheSameMomentAsTheEndSaysWhyItEnded(_ code: AgentErrorCode) async {
      let use = AgentTabUse()
      let watch = Task {
        try await use.watch(in: tab, by: nil) {
          if code == .stoppedByUser { use.stop(tab) } else { use.endAll() }
          return "nothing was found"
        }
      }
      let result = await watch.result
      let error = #expect(throws: AgentError.self) { try result.get() }
      #expect(error?.code == code)
    }

    @Test func namesTheAgentOnTheSign() {
      #expect(AgentTabSign.text(name: "Helper").contains("Helper"))
      #expect(AgentTabSign.text(name: "") == ShellL10n.string("An AI agent is using this tab"))
    }
  }
#endif
