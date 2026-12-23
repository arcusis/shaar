// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

extension JSONValue {
  /// For a person or a model to read, with fewer signs than JSON: a text as it is, the values of an
  /// object one below the other, and the longest text, such as an outline of a page, last.
  public var plainText: String {
    switch self {
    case .string(let text): text
    case .array(let items): items.map(\.oneLine).joined(separator: "\n")
    case .object(let values): Self.plainText(of: values)
    default: oneLine
    }
  }

  private static func plainText(of values: [String: JSONValue]) -> String {
    let names = values.keys.sorted()
    let isLong = { (name: String) in values[name]?.stringValue?.contains("\n") ?? false }
    let short = names.filter { !isLong($0) }.map { name -> String in
      guard case .array(let items)? = values[name], !items.isEmpty else {
        return "\(name): \(values[name]?.oneLine ?? "")"
      }
      return ([name + ":"] + items.map { "- " + $0.oneLine }).joined(separator: "\n")
    }
    return (short + names.filter(isLong).compactMap { values[$0]?.stringValue })
      .joined(separator: "\n")
  }

  private var oneLine: String {
    if case .string(let text) = self, !text.contains("\n") { return text }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
  }
}
