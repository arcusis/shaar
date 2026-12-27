// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The renderer coalesces edits by declaration block and property, in first-edit order.
struct InspectorCSSDiff: Equatable {
  struct Delta: Decodable, Equatable {
    let selector: String
    let property: String
    let before: String
    let after: String
    enum Kind: String { case added, changed, removed }
    var kind: Kind { before.isEmpty ? .added : (after.isEmpty ? .removed : .changed) }
  }

  let changes: [Delta]
  init(_ changes: [Delta] = []) { self.changes = changes.filter { $0.before != $0.after } }

  static func decode(_ raw: Any?) throws -> Self {
    guard let rows = raw as? [[String: Any]], rows.count <= 512 else {
      throw InspectorFailure(InspectorL10n.string("Style data exceeds the supported size."))
    }
    let data = try JSONSerialization.data(withJSONObject: rows)
    guard data.count <= 1_048_576 else {
      throw InspectorFailure(InspectorL10n.string("Style data exceeds the supported size."))
    }
    return try Self(JSONDecoder().decode([Delta].self, from: data))
  }

  var css: String { render(tailwind: false) }
  var tailwind: String { render(tailwind: true) }

  private func render(tailwind: Bool) -> String {
    var lines = [String]()
    var selector: String?
    for delta in changes {
      if selector != delta.selector {
        selector = delta.selector
        lines.append("@@ \(InspectorAgentBundle.clean(delta.selector)) @@")
      }
      let name = InspectorAgentBundle.clean(delta.property)
      for (sign, raw) in [("-", delta.before), ("+", delta.after)] where !raw.isEmpty {
        let value = InspectorAgentBundle.cssValue(raw, property: name)
        let content =
          tailwind
          ? InspectorTailwindMapper.utility(property: name, value: value)
          : "\(name): \(value);"
        lines.append("\(sign) \(content)")
      }
    }
    return lines.joined(separator: "\n")
  }
}
