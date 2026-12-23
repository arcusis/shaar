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
  @Suite(.serialized) struct AgentTabsTests {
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

    @Test func findsAProfileByItsName() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let name = JSONValue.string(fixture.profile.name.uppercased())
      #expect(try await fixture.ask(.tabList, ["profile": name]).arrayValue?.count == 2)
      await #expect(throws: AgentError.self) {
        try await fixture.ask(.tabList, ["profile": "Nobody"])
      }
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
