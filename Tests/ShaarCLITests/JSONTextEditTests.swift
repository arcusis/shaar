// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import ShaarAgentProtocol

@Suite struct JSONTextEditTests {
  private let settings = """
    {
      // The user's own words
      "zeta": [1, 2],
      "permissions": {
        "allow": [
          "Read(~/x)", /* keep */
          "WebSearch"
        ]
      },
      "text": "a \\"quoted\\" { [ , \\\\"
    }

    """

  private func edited(
    _ text: String?, _ change: (inout JSONTextEdit) throws -> Void
  ) throws -> String {
    var edit = try JSONTextEdit(text.map { Data($0.utf8) })
    try change(&edit)
    _ = try JSONTextEdit(edit.data)
    return String(decoding: edit.data, as: UTF8.self)
  }

  @Test func anEntryIsAddedAndTheRestStays() throws {
    let after = try edited(settings) { try $0.add("shaar", toListAt: ["permissions", "allow"]) }
    #expect(
      after
        == settings.replacing(
          #"      "Read(~/x)""#, with: #"      "shaar","# + "\n" + #"      "Read(~/x)""#))
    let again = try edited(after) { try $0.add("shaar", toListAt: ["permissions", "allow"]) }
    #expect(again == after)
    let back = try edited(after) { try $0.remove("shaar", fromListAt: ["permissions", "allow"]) }
    #expect(back == settings)
  }

  @Test(arguments: ["\r", "\r\n", "\n"])
  func aLineCommentCannotHideTheFollowingKey(ending: String) throws {
    let comment = #"// "s": { ' ] /* } "# + ending
    let before = "{" + comment + #""s": "old", "keep": 1,}"#
    let after = try edited(before) { try $0.set("new", at: ["s"]) }
    #expect(after == "{" + comment + #""s": "new", "keep": 1,}"#)
  }

  @Test func escapedJSON5StringsAndCommentsAreNeverScannedAsStructure() throws {
    let before = #"""
      {
        /* ' }], " */ 'per\u006dissions': {
          "allow": ['don\'t, } // /*', '\x73haar', "a\\\"b",], // " [
          'keep': 'a\\', /* } " */
        },
        "servers": {"shaar": '/* " } \' ,', "other": [1,2,],},
      }
      """#
    let added = try edited(before) { try $0.add("shaar", toListAt: ["permissions", "allow"]) }
    #expect(added == before)
    let after = try edited(before) {
      try $0.remove("shaar", fromListAt: ["permissions", "allow"])
      try $0.set("new", at: ["servers", "shaar"])
    }
    #expect(
      after
        == before.replacing(#"'\x73haar', "#, with: "")
        .replacing(#"'/* " } \' ,'"#, with: #""new""#))
  }

  @Test func removingTrailingEntriesKeepsCommentsAndValidCommas() throws {
    let before = #"{"s": {"a": 0, "shaar": 1 /* ], " { */ ,}, "list": ["x", /* ' } */ ],}"#
    let after = try edited(before) {
      try $0.remove(at: ["s", "shaar"])
      try $0.remove("x", fromListAt: ["list"])
    }
    #expect(after == #"{"s": {"a": 0 /* ], " { */ ,}, "list": [/* ' } */ ],}"#)
  }

  @Test func whatIsMissingOnTheWayIsMade() throws {
    let after = try edited(nil) { try $0.set(.object(["a": .int(1)]), at: ["servers", "shaar"]) }
    #expect(after == #"{"servers":{"shaar":{"a":1}}}"# + "\n")
    let list = try edited("{}") { try $0.add("x", toListAt: ["permissions", "allow"]) }
    #expect(list == #"{"permissions":{"allow":["x"]}}"#)
    let empty = try edited(#"{"list": []}"#) { try $0.add("x", toListAt: ["list"]) }
    #expect(empty == #"{"list": ["x"]}"#)
  }

  @Test func anOldValueIsReplacedInItsPlace() throws {
    let after = try edited(#"{"a": 1, "s": {"shaar": {"command": "/old"}, "other": {}}, "b": 2}"#) {
      try $0.set(.string("new"), at: ["s", "shaar"])
    }
    #expect(after == #"{"a": 1, "s": {"shaar": "new", "other": {}}, "b": 2}"#)
  }

  @Test(arguments: [
    (#"{"s": {"shaar": 1}}"#, #"{"s": {}}"#),
    (#"{"s": {"shaar": 1, "b": 2}}"#, #"{"s": {"b": 2}}"#),
    (#"{"s": {"a": 0, "shaar": 1}}"#, #"{"s": {"a": 0}}"#),
    (#"{"s": {"a": 0, "shaar": 1, "b": 2}}"#, #"{"s": {"a": 0, "b": 2}}"#),
    (#"{"s": {"a": 0}}"#, #"{"s": {"a": 0}}"#),
    (#"{"other": true}"#, #"{"other": true}"#),
    (#"{"s": {"shaar": 1,}}"#, #"{"s": {}}"#),
    ("{\"s\": {\"a\": 0, // a\n // mine\n \"shaar\": 1}}", "{\"s\": {\"a\": 0 // a\n // mine\n }}"),
    (#"{"s": {/* mine */ "shaar": 1, /* b */ "b": 2}}"#, #"{"s": {/* mine */ /* b */ "b": 2}}"#),
    (#"{"s": {"a": 0 /* a */, "shaar": 1}}"#, #"{"s": {"a": 0 /* a */ }}"#),
  ])
  func anEntryIsRemovedWithItsComma(before: String, after: String) throws {
    #expect(try edited(before) { try $0.remove(at: ["s", "shaar"]) } == after)
  }

  /// Also a list of the user that was empty before.
  @Test(arguments: [
    "{}\n", #"{"model": "x"}"#, "{\n  \"model\": \"x\", // mine\n  \"a\": 1\n}\n",
    "{\n  \"permissions\": {\n    \"deny\": [\"a\"]\n  }\n}", #"{"permissions": {"allow": []}}"#,
    #"{"permissions": {}}"#, #"{"servers": {}, "permissions": {"allow": ["a"]}}"#,
  ])
  func nothingStaysBehind(before: String) throws {
    let connected = try edited(before) {
      try $0.set(.string("new"), at: ["servers", "shaar"])
      try $0.add("rule", toListAt: ["permissions", "allow"])
    }
    #expect(connected != before)
    let after = try edited(connected) {
      try $0.remove(at: ["servers", "shaar"])
      try $0.remove("rule", fromListAt: ["permissions", "allow"])
    }
    #expect(after == before)
  }

  @Test func aUTF8MarkAndCommentSurviveAReplacement() throws {
    let before = "\u{FEFF}" + #"/* { " ] */ {"a": 1,}"#
    let after = try edited(before) { try $0.set(2, at: ["a"]) }
    #expect(after == before.replacing("1", with: "2"))
  }

  @Test(arguments: [
    "{", "[]", "nonsense", #"{"a": 1"#, "{unquoted: 1}", #"{"a": 1, /* " }"#,
    #"{"a": 1, 'b': 'unterminated\'}"#,
  ])
  func whatIsNotReadableStays(text: String) {
    #expect(throws: JSONTextEdit.Failure.notReadable) {
      try edited(text) { try $0.set(.int(1), at: ["a", "b"]) }
    }
  }

  /// Many files with comments, line ends and texts that look like JSON.
  @Test func nothingOfTheUserGetsLost() throws {
    var files = SettingsFiles()
    for _ in 0..<2_000 {
      let before = files.next()
      let old = try #require(SettingsFiles.meaning(of: before))
      let connected = try edited(before) {
        try $0.set(.string("new"), at: ["mcpServers", "shaar"])
        try $0.add("rule", toListAt: ["permissions", "allow"])
      }
      let after = try edited(connected) {
        try $0.remove(at: ["mcpServers", "shaar"])
        try $0.remove("rule", fromListAt: ["permissions", "allow"])
      }
      #expect(connected.contains("rule") && !after.contains("rule"))
      #expect(SettingsFiles.meaning(of: after) == old, "\(before)")
      #expect(SettingsFiles.comments(in: after) == SettingsFiles.comments(in: before), "\(before)")
    }
  }

  @Test func aValueOfAnotherKindIsNotOverwritten() {
    #expect(throws: JSONTextEdit.Failure.notReadable) {
      try edited(#"{"permissions": "all"}"#) {
        try $0.add("x", toListAt: ["permissions", "allow"])
      }
    }
  }
}

/// Settings files that are the same in every run.
private struct SettingsFiles {
  private var state: UInt64 = 7
  private var comments = 0

  mutating func next() -> String {
    let servers = object((0..<number(3)).map { "s\($0)" })
    let rules = list((0..<number(3)).map { _ in text() })
    let others = object((0..<number(3)).map { "k\($0)" })
    let permissions = container([#""deny": []"#, #""allow": \#(rules)"#], "{", "}")
    return filler()
      + container(
        [#""mcpServers": \#(servers)"#, #""x": \#(others)"#, #""permissions": \#(permissions)"#],
        "{", "}") + filler()
  }

  static func meaning(of text: String) -> NSDictionary? {
    let options = JSONSerialization.ReadingOptions.json5Allowed
    return try? JSONSerialization.jsonObject(with: Data(text.utf8), options: options)
      as? NSDictionary
  }

  static func comments(in text: String) -> [String] {
    text.matches(of: /#\d+#/).map { String($0.output) }
  }

  private mutating func number(_ limit: UInt64) -> Int {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return Int((state >> 33) % limit)
  }

  private mutating func text() -> String {
    ["\"a\"", "\"x\\\"y\"", "\"//no\"", "\"/*\"", "\"]\"", "\",\"", "\"\\u05d0\""][number(7)]
  }

  private mutating func filler() -> String {
    comments += 1
    return switch number(7) {
    case 0: "\n  "
    case 1: " // it's, a {note #\(comments)#\n"
    case 2: "/* \"x\": [ #\(comments)# */"
    case 3: "\r\n"
    default: ""
    }
  }

  private mutating func list(_ items: [String]) -> String { container(items, "[", "]") }

  private mutating func object(_ keys: [String]) -> String {
    container(keys.map { "\"\($0)\"" + filler() + ":" + filler() + text() }, "{", "}")
  }

  private mutating func container(_ items: [String], _ open: String, _ close: String) -> String {
    var all = open + filler()
    for (index, item) in items.enumerated() {
      let hasComma = index + 1 < items.count || number(5) == 0
      all += item + filler() + (hasComma ? "," : "") + filler()
    }
    return all + close
  }
}
