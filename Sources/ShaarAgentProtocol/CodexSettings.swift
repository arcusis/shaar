// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The part of Codex's `config.toml` that belongs to Shaar.
struct CodexSettings {
  private static let header = "[mcp_servers.\(AIProgramPlaces.server)]"
  private static let approval = "default_tools_approval_mode"

  private var lines: [Substring]

  init(_ text: String) { lines = text.split(separator: "\n", omittingEmptySubsequences: false) }

  /// `nil` for a file with Windows line ends too: it would end up with both kinds.
  init?(contentsOf file: URL) {
    guard let text = try? String(contentsOf: file, encoding: .utf8), !text.contains("\r\n") else {
      return nil
    }
    self.init(text)
  }

  var text: String { lines.joined(separator: "\n") }

  var hasServer: Bool { headerIndex != nil }

  /// Does nothing if Codex does not know Shaar.
  mutating func setApproval(_ isApproved: Bool) {
    guard let headerIndex else { return }
    let start = headerIndex + 1
    let end = lines[start...].firstIndex { Self.trimmed($0).hasPrefix("[") } ?? lines.endIndex
    let kept = lines[start..<end].filter { !Self.trimmed($0).hasPrefix(Self.approval) }
    lines.replaceSubrange(
      start..<end, with: (isApproved ? ["\(Self.approval) = \"approve\""] : []) + kept)
  }

  private var headerIndex: Int? { lines.firstIndex { Self.trimmed($0) == Self.header } }

  private static func trimmed(_ line: Substring) -> String {
    line.trimmingCharacters(in: .whitespaces)
  }
}
