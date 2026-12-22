// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol
import Testing

@Suite("JSONValue and JSONRPCID")
struct JSONValueTests {
  @Test func jsonValueRoundTripsAllTypesAndAccessors() throws {
    let original: JSONValue = .object([
      "null": .null,
      "flag": .bool(true),
      "count": .int(42),
      "ratio": .double(3.5),
      "name": .string("shaar"),
      "items": .array([.int(1), .string("two"), .bool(false)]),
      "nested": .object(["key": .string("value")]),
    ])

    let encoded = try JSONEncoder().encode(original)
    let decoded = try JSONDecoder().decode(JSONValue.self, from: encoded)
    #expect(decoded == original)

    #expect(decoded["null"]?.isNull == true)
    #expect(decoded["flag"]?.boolValue == true)
    #expect(decoded["flag"]?.intValue == nil)
    #expect(decoded["count"]?.intValue == 42)
    #expect(decoded["count"]?.doubleValue == 42.0)
    #expect(decoded["count"]?.boolValue == nil)
    #expect(decoded["ratio"]?.doubleValue == 3.5)
    #expect(decoded["ratio"]?.intValue == nil)
    #expect(decoded["name"]?.stringValue == "shaar")
    #expect(decoded["items"]?[0]?.intValue == 1)
    #expect(decoded["items"]?[1]?.stringValue == "two")
    #expect(decoded["items"]?[2]?.boolValue == false)
    #expect(decoded["items"]?[99] == nil)
    #expect(decoded["items"]?[-1] == nil)
    #expect(decoded["nested"]?["key"]?.stringValue == "value")
    #expect(decoded["missing"] == nil)
    #expect(decoded.objectValue?.count == 7)
    #expect(decoded["items"]?.arrayValue?.count == 3)
  }

  @Test func jsonValueRejectsNonFiniteDoubles() {
    #expect(throws: Error.self) {
      _ = try JSONEncoder().encode(JSONValue.double(.nan))
    }
    #expect(throws: Error.self) {
      _ = try JSONEncoder().encode(JSONValue.double(.infinity))
    }
  }

  @Test func jsonRPCIDPreservesExactIntegerAndStringTypes() throws {
    let intID = JSONRPCID.int(1)
    let stringID = JSONRPCID.string("1")
    #expect(intID != stringID)

    let encodedInt = try JSONEncoder().encode(intID)
    let encodedString = try JSONEncoder().encode(stringID)
    #expect(String(decoding: encodedInt, as: UTF8.self) == "1")
    #expect(String(decoding: encodedString, as: UTF8.self) == #""1""#)

    let decodedInt = try JSONDecoder().decode(JSONRPCID.self, from: encodedInt)
    let decodedString = try JSONDecoder().decode(JSONRPCID.self, from: encodedString)
    #expect(decodedInt == .int(1))
    #expect(decodedString == .string("1"))

    let largeInt = JSONRPCID.int(9_007_199_254_740_991)
    let roundTrippedLarge = try JSONDecoder().decode(
      JSONRPCID.self, from: JSONEncoder().encode(largeInt))
    #expect(roundTrippedLarge == largeInt)
  }

  @Test func jsonRPCIDRejectsBooleanAndNullValues() {
    for invalid in ["true", "false", "null", "[]", "{}"] {
      #expect(throws: Error.self) {
        _ = try JSONDecoder().decode(JSONRPCID.self, from: Data(invalid.utf8))
      }
    }
  }

  @Test func nestingDepthAcceptsExactLimitAndRejectsDepthBombs() {
    let depth32 = String(repeating: "[", count: 32) + String(repeating: "]", count: 32)
    #expect(validateJSONNestingDepth(Data(depth32.utf8), maxDepth: 32))

    let depth33 = String(repeating: "[", count: 33) + String(repeating: "]", count: 33)
    #expect(!validateJSONNestingDepth(Data(depth33.utf8), maxDepth: 32))

    let depthBombArrays = String(repeating: "[", count: 500) + String(repeating: "]", count: 500)
    #expect(!validateJSONNestingDepth(Data(depthBombArrays.utf8)))

    let depthBombObjects =
      String(repeating: #"{"a":"#, count: 500) + "0" + String(repeating: "}", count: 500)
    #expect(!validateJSONNestingDepth(Data(depthBombObjects.utf8)))
  }

  @Test func nestingDepthIgnoresBracesInsideStringsAndEscapes() {
    let stringWithManyBraces =
      #"{"text":"\#(String(repeating: "[{", count: 200))","escaped":"\"[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[","backslash":"\\","ok":true}"#
    #expect(validateJSONNestingDepth(Data(stringWithManyBraces.utf8), maxDepth: 2))

    // Escaped backslash immediately before closing quote ("\\") MUST terminate the string
    // so subsequent nesting is still counted and depth bombs cannot bypass the scanner.
    let bombAfterEscapedBackslash =
      #"{"k":"\\","bomb":"# + String(repeating: "[", count: 500)
      + String(repeating: "]", count: 500) + "}"
    #expect(!validateJSONNestingDepth(Data(bombAfterEscapedBackslash.utf8), maxDepth: 32))

    // Unbalanced leading closing brackets MUST fail immediately (no negative-depth bypass).
    let negativeDepthBypass =
      String(repeating: "]", count: 100) + String(repeating: "[", count: 40)
      + String(repeating: "]", count: 40)
    #expect(!validateJSONNestingDepth(Data(negativeDepthBypass.utf8), maxDepth: 32))
    #expect(!validateJSONNestingDepth(Data("]]]]]][[[[[".utf8), maxDepth: 32))

    // Raw NUL bytes anywhere in payload MUST be rejected.
    #expect(!validateJSONNestingDepth(Data([0x7B, 0x00, 0x7D])))
    #expect(!validateJSONNestingDepth(Data("{\"a\":\"\0\"}".utf8)))

    // Unmatched brackets, unclosed strings, empty data, invalid UTF-8, and negative limits fail.
    #expect(!validateJSONNestingDepth(Data("]".utf8)))
    #expect(!validateJSONNestingDepth(Data("[[".utf8)))
    #expect(!validateJSONNestingDepth(Data()))
    #expect(!validateJSONNestingDepth(Data([0x7B, 0xFF, 0x7D])))
    #expect(!validateJSONNestingDepth(Data("{}".utf8), maxDepth: -1))
    #expect(!validateJSONNestingDepth(Data("{}".utf8), maxNodes: -1))
  }

  @Test func structuralNodeBudgetRejectsFlatArrayBomb() {
    // 1 '[' + 5 '{' + 4 ',' = 10 structural nodes.
    let smallFlat = Data("[{},{},{},{},{}]".utf8)
    #expect(validateJSONNestingDepth(smallFlat, maxDepth: 32, maxNodes: 10))
    #expect(!validateJSONNestingDepth(smallFlat, maxDepth: 32, maxNodes: 9))

    // A realistic ~4,000-node snapshot payload fits cleanly within the default 262_144 node budget.
    let snapshotElement = #"{"ref":"e1","tag":"button","role":"button","name":"Open","x":1,"y":2}"#
    let realisticSnapshot =
      #"{"elements":["# + Array(repeating: snapshotElement, count: 4_000).joined(separator: ",")
      + "]}"
    #expect(validateJSONNestingDepth(Data(realisticSnapshot.utf8)))

    // Exceeds default 262_144 node cap with shallow depth = 2 (flat-array throw-cascade DoS).
    let flatBomb =
      "[" + Array(repeating: "{}", count: 132_000).joined(separator: ",") + "]"
    #expect(!validateJSONNestingDepth(Data(flatBomb.utf8)))
  }

  @Test func duplicateObjectKeysAreRejectedAtTopLevelAndNestedLevels() {
    // Top-level duplicate key.
    let topLevelDup = Data(#"{"a":1,"a":2}"#.utf8)
    #expect(!validateJSONNestingDepth(topLevelDup))
    #expect(validateJSONStructureAndNoDuplicateKeys(topLevelDup) == .duplicateObjectKey("a"))

    // Unicode-escaped duplicate key (`\u0061` == `"a"`).
    let escapedDup = Data(#"{"a":1,"\u0061":2}"#.utf8)
    #expect(!validateJSONNestingDepth(escapedDup))
    #expect(validateJSONStructureAndNoDuplicateKeys(escapedDup) == .duplicateObjectKey("a"))

    // Nested duplicate key inside object and inside array of objects.
    let nestedDup = Data(#"{"outer":{"k":1,"k":2}}"#.utf8)
    #expect(!validateJSONNestingDepth(nestedDup))
    #expect(validateJSONStructureAndNoDuplicateKeys(nestedDup) == .duplicateObjectKey("k"))

    let arrayNestedDup = Data(#"{"items":[{"x":1,"y":2},{"x":1,"x":3}]}"#.utf8)
    #expect(!validateJSONNestingDepth(arrayNestedDup))
    #expect(validateJSONStructureAndNoDuplicateKeys(arrayNestedDup) == .duplicateObjectKey("x"))

    // Same key name at DIFFERENT nesting levels or sibling array objects MUST remain valid.
    let sameNameDifferentScopes = Data(#"{"a":{"a":1},"list":[{"a":1},{"a":2}]}"#.utf8)
    #expect(validateJSONNestingDepth(sameNameDifferentScopes))
    #expect(validateJSONStructureAndNoDuplicateKeys(sameNameDifferentScopes) == .valid)

    // Clear distinction between depth error and malformed/mismatched delimiters.
    let deepBomb = Data(
      (String(repeating: "[", count: 40) + String(repeating: "]", count: 40)).utf8)
    #expect(
      validateJSONStructureAndNoDuplicateKeys(deepBomb, maxDepth: 32)
        == .nestingTooDeep(maxDepth: 32))
    let mismatched = Data(#"{"a":1]"#.utf8)
    if case .malformedJSON = validateJSONStructureAndNoDuplicateKeys(mismatched) {
      // Expected
    } else {
      Issue.record("Expected malformedJSON for mismatched delimiters")
    }
  }

  @Test func strictJSONValidatorRejectsWhitespaceOnlyNonJSONTrailingGarbageCommasAndMissingCommas()
  {
    let malformedCases: [String] = [
      "   \t\r\n",
      "foo",
      "tru",
      "NaN",
      "01",
      "1.",
      "1e+",
      "{}{}",
      "{}foo",
      "[1] 2",
      #"{"a":1,}"#,
      "[1,2,]",
      "[,1]",
      "[1,,2]",
      #"{"a":1 "a":2}"#,
      #"{"a":1"a":2}"#,
      #"{"a" 1}"#,
      #"{"a":}"#,
      #"{"a":"\q"}"#,
    ]

    for raw in malformedCases {
      let result = validateJSONStructureAndNoDuplicateKeys(Data(raw.utf8))
      if case .malformedJSON = result {
        // Expected
      } else {
        Issue.record("Expected .malformedJSON for '\(raw)', got \(result)")
      }
      #expect(!validateJSONNestingDepth(Data(raw.utf8)))
    }

    // Valid RFC 8259 primitives and containers remain accepted.
    for valid in ["true", "false", "null", "0", "-42.5e+2", #""hello\u0020world""#, "[]", "{}"] {
      #expect(
        validateJSONStructureAndNoDuplicateKeys(Data(valid.utf8)) == .valid,
        "Expected .valid for '\(valid)'")
    }
  }
}
