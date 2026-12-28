// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

enum InspectorAgentBundle {
  enum Part { case full, element, styles, css, tailwind }

  struct Diagnostics: Codable {
    var console: [String]
    var network: [String]

    init(
      console: [InspectorPageToolsModel.ConsoleRow], requests: [InspectorPageToolsModel.RequestRow]
    ) {
      self.console = console.reversed().lazy
        .filter { ["error", "unhandledrejection"].contains($0.level) }
        .prefix(10).map(\.message)
      network = requests.reversed().lazy.filter { $0.status >= 400 }.prefix(10).map {
        "\($0.method) \(InspectorAIFormatter.url($0.url)) — status \($0.status)"
      }
    }
  }

  /// Apply the bug report scrubber before escaping Markdown or encoding arbitrary utilities.
  static func clean(_ value: String) -> String {
    let text = InspectorAIFormatter.text(value, limit: Int.max)
      .replacingOccurrences(
        of: #"[\n\t\p{Cf}\x{2028}\x{2029}]"#, with: " ", options: .regularExpression)
    return DeveloperPageModel.redactedConsoleMessage(text)
      .replacingOccurrences(of: #"`{3,}"#, with: "``", options: .regularExpression)
      .replacingOccurrences(
        of: #"(?i)\b(?:bearer|basic)\s+\S+|\b(?:gh[pousr]_|github_pat_|sk-)[a-z0-9_-]{8,}"#,
        with: "[redacted]", options: .regularExpression
      )
      .replacingOccurrences(
        of:
          #"(?i)(?:token|session|signature|auth|nonce)["']?\s*[:=]\s*(?:"[^"]*"|'[^']*'|[^,;&]+)"#,
        with: "[redacted]", options: .regularExpression)
  }

  static func cssValue(_ value: String, property: String) -> String {
    if property.range(
      of: #"(?i)token|secret|password|credential|api[-_]?key|cookie|session|authorization"#,
      options: .regularExpression) != nil
    {
      return "[redacted]"
    }
    return clean(value).replacingOccurrences(
      of: #"(?i)url\([^)]*\)"#, with: "url([omitted])", options: .regularExpression)
  }

  static func markdown(
    _ context: InspectorAIFormatter.Context, locator: String, diff: InspectorCSSDiff,
    diagnostics: Diagnostics?, simulation: DeveloperSimulation?, part: Part = .full
  ) -> String {
    guard context.valid else { return "" }
    switch part {
    case .element: return InspectorAgentPayload.markdown(context, locator: locator)
    case .css: return bounded(diff.css, bytes: 16_384)
    case .tailwind: return bounded(diff.tailwind, bytes: 16_384)
    case .styles, .full: break
    }
    var sections = [String]()
    if part == .full {
      sections.append(InspectorAgentPayload.markdown(context, locator: locator))
      sections.append("## Simulation\n" + describe(simulation))
    }
    // Reserve 4 KiB for the element, 2 x 1850 bytes for errors and 988 bytes for
    // headings, fences and simulation enums. Scrubbing bounds backtick runs to two.
    let budget = part == .full ? 3800 : 8100
    for (heading, text) in [("CSS", diff.css), ("Tailwind", diff.tailwind)] {
      let body = text.isEmpty ? "No changes" : bounded(text, bytes: budget)
      sections.append("## \(heading) diff\n" + InspectorAIFormatter.fence(body, language: "diff"))
    }
    if part == .full {
      sections.append(errors("Console errors", diagnostics?.console))
      sections.append(errors("Failed requests", diagnostics?.network))
    }
    return sections.joined(separator: "\n\n")
  }

  static func describe(_ simulation: DeveloperSimulation?) -> String {
    guard let s = simulation else { return "Unavailable" }
    guard s.isActive else { return "None" }
    return "Device: \(s.device.rawValue), network: \(s.network.rawValue), CPU: \(s.cpu.rawValue)×"
      + ", dark: \(s.darkMode), reduced motion: \(s.reducedMotion), location: \(s.location.rawValue)"
      + ", timezone: \(s.timezone.rawValue), language: \(s.language.rawValue)"
  }

  private static func errors(_ title: String, _ rows: [String]?) -> String {
    let heading = "## \(title)\n"
    guard let rows else { return heading + "Diagnostics unavailable" }
    guard !rows.isEmpty else { return heading + "None recorded" }
    let text = rows.map { bounded(clean($0), bytes: 540) }.joined(separator: "\n")
    return heading + InspectorAIFormatter.fence(bounded(text, bytes: 1850))
  }

  // Split only between graphemes. Bound the content before fencing it.
  static func bounded(_ text: String, bytes: Int) -> String {
    guard text.utf8.count > bytes else { return text }
    var remaining = bytes - "…".utf8.count
    let prefix = text.prefix { character in
      remaining -= character.utf8.count
      return remaining >= 0
    }
    return String(prefix) + "…"
  }
}
