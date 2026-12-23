// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  @MainActor @Suite struct AgentLongTextsTests {
    private static func ask(_ more: JSONValue?) -> AgentRequest {
      AgentRequest(.more, more?.objectValue ?? [:])
    }

    @Test func aShortTextComesAsItIs() {
      #expect(AgentLongTexts(partLength: 3).shorten("a👍b") == "a👍b")
    }

    @Test func aLongTextIsReadPartByPart() throws {
      let texts = AgentLongTexts(partLength: 4)
      var part = texts.shorten("abc👍defgh")
      #expect(part["isCut"] == true)
      #expect(part["length"] == 9)
      var whole = part["text"]?.stringValue ?? ""
      while let more = part["more"] {
        part = try texts.answer(Self.ask(more))
        whole += part["text"]?.stringValue ?? ""
      }
      #expect(whole == "abc👍defgh")
      #expect(part["isCut"] == nil)
    }

    @Test func onlyTheLastTextsAreKept() throws {
      let texts = AgentLongTexts(partLength: 1, maximumCount: 2, maximumLength: 6)
      let first = texts.shorten("aa")
      let second = texts.shorten("bb")
      let third = texts.shorten("cc")
      #expect(throws: AgentError.self) { try texts.answer(Self.ask(first["more"])) }
      #expect(try texts.answer(Self.ask(second["more"]))["text"] == "b")
      let huge = texts.shorten("dddddddd")
      #expect(throws: AgentError.self) { try texts.answer(Self.ask(third["more"])) }
      #expect(try texts.answer(Self.ask(huge["more"]))["text"] == "d")
    }

    @Test func aPlaceBehindTheEndIsEmpty() throws {
      let texts = AgentLongTexts(partLength: 2)
      let id = texts.shorten("abc")["more"]?["id"]
      let part = try texts.answer(AgentRequest(.more, ["id": id ?? .null, "from": 99]))
      #expect(part["text"] == "")
    }
  }
#endif
