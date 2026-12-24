// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol
import Testing

@Suite struct JSONValueTests {
  private let everything: JSONValue = [
    "nothing": .null, "flag": true, "count": 42, "ratio": 3.5, "name": "shaar",
    "items": [1, "two", false], "inner": ["key": "value"],
  ]

  @Test func comesBackAsItWas() throws {
    let data = try JSONEncoder().encode(everything)
    #expect(try JSONDecoder().decode(JSONValue.self, from: data) == everything)
  }

  @Test func givesOnlyWhatFits() {
    #expect(everything["flag"]?.boolValue == true)
    #expect(everything["flag"]?.intValue == nil)
    #expect(everything["count"]?.intValue == 42)
    #expect(everything["count"]?.doubleValue == 42)
    #expect(everything["ratio"]?.intValue == nil)
    #expect(everything["items"]?[1]?.stringValue == "two")
    #expect(everything["items"]?[3] == nil)
    #expect(everything["missing"] == nil)
    #expect(everything["nothing"]?.isNull == true)
  }

  @Test func refusesNumbersThatJSONDoesNotKnow() {
    #expect(throws: (any Error).self) { try JSONEncoder().encode(JSONValue.double(.nan)) }
  }

  @Test func isReadableWithoutJSON() {
    #expect(JSONValue.string("a\nb").plainText == "a\nb")
    let page: JSONValue = ["title": "Home", "snapshot": "- a\n- b", "count": 2]
    #expect(page.plainText == "count: 2\ntitle: Home\n- a\n- b")
    let tabs: JSONValue = ["tabs": [["id": "1"], ["id": "2"]], "none": []]
    #expect(tabs.plainText == "none: []\ntabs:\n- {\"id\":\"1\"}\n- {\"id\":\"2\"}")
    #expect(JSONValue.array(["a", 1]).plainText == "a\n1")
    #expect(JSONValue.null.plainText == "null")
  }

  @Test func writesAPartOfALongTextAsText() {
    let first: JSONValue = [
      "text": "- button \"Send\"\n- link", "length": 90, "isCut": true,
      "more": ["id": "t1", "from": 23],
    ]
    let end = "\n(23 of 90 characters. The next part: shaar more t1 --from 23)"
    let page: JSONValue = ["title": "Home", "snapshot": first]
    #expect(page.plainText == "title: Home\n- button \"Send\"\n- link" + end)
    #expect(first.plainText == "- button \"Send\"\n- link" + end)
    // A script on a page can answer something like it.
    let other: JSONValue = ["text": "a", "length": 90, "width": 5]
    #expect(other.plainText == "length: 90\ntext: a\nwidth: 5")
  }
}
