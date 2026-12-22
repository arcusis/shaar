// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// One argument of a tool: what the agent is told about it, and what Shaar takes.
struct AgentMCPArgument: Encodable, Equatable, Sendable {
  enum Kind: Equatable, Sendable {
    /// One line of text that is not empty.
    case line(maxBytes: Int)
    /// Any text, also an empty one.
    case text(maxBytes: Int)
    case choice([String])
    case flag
    case number(ClosedRange<Int64>)
    /// Lines of text, or, with `of`, some of a few words.
    case list(maxBytes: Int, of: [String]? = nil)
  }

  let kind: Kind
  let description: String

  init(_ kind: Kind, _ description: String) {
    self.kind = kind
    self.description = description
  }

  private struct Items: Encodable {
    let type = "string"
    let `enum`: [String]?
  }

  private enum CodingKeys: String, CodingKey {
    case type, description, `enum`, minimum, maximum, items
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(description, forKey: .description)
    switch kind {
    case .line, .text:
      try container.encode("string", forKey: .type)
    case .choice(let words):
      try container.encode("string", forKey: .type)
      try container.encode(words, forKey: .enum)
    case .flag:
      try container.encode("boolean", forKey: .type)
    case .number(let range):
      try container.encode("integer", forKey: .type)
      try container.encode(range.lowerBound, forKey: .minimum)
      try container.encode(range.upperBound, forKey: .maximum)
    case .list(_, let words):
      try container.encode("array", forKey: .type)
      try container.encode(Items(enum: words), forKey: .items)
    }
  }
}

/// Arguments that depend on each other.
enum AgentMCPArgumentRule: Sendable {
  case exactlyOne([String])
  case atMostOne([String])
  case together([String])
}

extension AgentMCPTool {
  /// What is wrong with the arguments, or `nil` if nothing is. Nothing is sent to the app before.
  func problem(in values: [String: JSONValue]) -> String? {
    if let unknown = values.keys.sorted().first(where: { arguments[$0] == nil }) {
      return "'\(name)' has no argument '\(unknown)'."
    }
    if let missing = required.first(where: { values[$0] == nil }) {
      return "'\(name)' needs the argument '\(missing)'."
    }
    for (argument, value) in values.sorted(by: { $0.key < $1.key }) {
      if let expected = arguments[argument]?.expectation(notMetBy: value) {
        return "'\(argument)' of '\(name)' must be \(expected)."
      }
    }
    if let key = values["key"]?.stringValue,
      AgentParameterValidation.containsForbiddenCommandModifier(key: key)
    {
      return "Keys with Command are not possible. Click the button on the page instead."
    }
    return rules.lazy.compactMap { $0.problem(in: Set(values.keys)) }.first
  }
}

extension AgentMCPArgumentRule {
  fileprivate func problem(in given: Set<String>) -> String? {
    switch self {
    case .exactlyOne(let names):
      let count = given.intersection(names).count
      return count == 1 ? nil : "Give exactly one of: \(names.joined(separator: ", "))."
    case .atMostOne(let names):
      let count = given.intersection(names).count
      return count <= 1 ? nil : "Give only one of: \(names.joined(separator: ", "))."
    case .together(let names):
      let count = given.intersection(names).count
      return count == 0 || count == names.count
        ? nil : "These belong together: \(names.joined(separator: ", "))."
    }
  }
}

extension AgentMCPArgument {
  /// What the value should have been, or `nil` if it is fine.
  fileprivate func expectation(notMetBy value: JSONValue) -> String? {
    switch (kind, value) {
    case (.line(let maxBytes), .string(let line)) where Self.isLine(line, maxBytes: maxBytes),
      (.text(let maxBytes), .string(let line))
    where line.utf8.count <= maxBytes && !line.utf8.contains(0):
      return nil
    case (.choice(let words), .string(let word)) where words.contains(word): return nil
    case (.flag, .bool): return nil
    case (.number(let range), .int(let number)) where range.contains(number): return nil
    case (.list(let maxBytes, let words), .array(let entries))
    where Self.isList(entries, maxBytes: maxBytes, of: words):
      return nil
    default: return expectation
    }
  }

  private var expectation: String {
    switch kind {
    case .line(let maxBytes): "one line of text with at most \(maxBytes) bytes"
    case .text(let maxBytes): "text with at most \(maxBytes) bytes"
    case .choice(let words): "one of: \(words.joined(separator: ", "))"
    case .flag: "true or false"
    case .number(let range): "a whole number from \(range.lowerBound) to \(range.upperBound)"
    case .list(_, let words?): "a list of: \(words.joined(separator: ", "))"
    case .list(let maxBytes, nil): "a list of lines with at most \(maxBytes) bytes each"
    }
  }

  private static func isList(_ entries: [JSONValue], maxBytes: Int, of words: [String]?) -> Bool {
    !entries.isEmpty
      && entries.allSatisfy { entry in
        guard let line = entry.stringValue, isLine(line, maxBytes: maxBytes) else { return false }
        return words?.contains(line) ?? true
      }
  }

  private static func isLine(_ text: String, maxBytes: Int) -> Bool {
    !text.isEmpty && text.utf8.count <= maxBytes
      && !text.unicodeScalars.contains {
        AgentStringSanitizer.isC0OrC1Control($0.value)
          || AgentStringSanitizer.isBiDiControl($0.value)
          || $0.properties.generalCategory == .lineSeparator
          || $0.properties.generalCategory == .paragraphSeparator
      }
  }
}
