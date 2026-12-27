// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A small text-only handoff from the already scrubbed Inspector context.
enum InspectorAgentPayload {
  static func markdown(_ context: InspectorAIFormatter.Context, locator: String) -> String {
    guard context.valid else { return "" }
    typealias Format = InspectorAIFormatter
    let clean = InspectorAgentBundle.clean
    var lines = ["## Element", "Page: \(clean(Format.url(context.url)))"]
    let chain = context.components.prefix(12).filter(Format.readableComponent)
    if !chain.isEmpty {
      lines.append(
        "Component: " + chain.map { Format.inline(clean($0), limit: 120) }.joined(separator: " → "))
    }
    if Format.available(context.source) {
      lines.append("Source: \(Format.inline(clean(Format.url(context.source)), limit: 512))")
    }
    if !context.selector.isEmpty {
      lines.append("Selector: \(Format.code(clean(context.selector), limit: 512))")
    }
    if !locator.isEmpty { lines.append("Locator: \(Format.code(clean(locator), limit: 512))") }
    if Format.available(context.role) {
      lines.append("Role: \(Format.inline(clean(context.role), limit: 80))")
    }
    if !context.accessibleName.isEmpty {
      lines.append("Name: \(Format.inline(clean(context.accessibleName), limit: 160))")
    }
    lines.append(
      "Box: \(Format.number(context.bounds.width.rounded())) × \(Format.number(context.bounds.height.rounded()))"
    )
    let names: Set<String> = [
      "display", "position", "font-size", "font-family", "font-weight", "color", "background-color",
      "padding", "margin",
    ]
    let styles = context.styles.filter { names.contains($0.name) && !$0.value.isEmpty }.prefix(8)
    if !styles.isEmpty {
      lines.append(
        "Styles: "
          + styles.map { "\($0.name): \(Format.inline(clean($0.value), limit: 80))" }.joined(
            separator: "; "))
    }
    let html = clean(Format.html(context.html))
    if !html.isEmpty { lines.append("HTML: \(Format.code(String(html.prefix(900)), limit: 900))") }
    var output = ""
    for line in lines {
      guard output.utf8.count + line.utf8.count + 5 <= 4096 else {
        output += "…\n"
        break
      }
      output += line + "\n"
    }
    return output
  }
}
