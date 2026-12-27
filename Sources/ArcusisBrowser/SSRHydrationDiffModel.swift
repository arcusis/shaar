// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

struct SSRHydrationDiffModel {
  enum Signal: String, CaseIterable {
    case react418 = "React #418"
    case react423 = "React #423"
    case react425 = "React #425"
    case react = "React"
    case next = "Next.js"
    case vue = "Vue"
    case svelte = "Svelte"
    case astro = "Astro"
    case generic = "SSR"

    static func parse(_ message: String) -> Self? {
      let text = message.prefix(4096).lowercased()
      if text.contains("react") {
        for (code, signal) in [(418, Self.react418), (423, .react423), (425, .react425)] {
          if text.range(
            of: #"(?:react(?: error)? #|invariant=|react\.dev/errors/)"# + String(code) + #"\b"#,
            options: .regularExpression) != nil
          {
            return signal
          }
        }
      }
      guard
        text.contains("hydration") || text.contains("hydrating")
          || text.contains("server-rendered") || text.contains("server rendered")
          || text.contains("server html") || text.contains("did not match. server:")
      else { return nil }
      guard
        [
          "mismatch", "does not match", "did not match", "didn't match", "failed",
          "error", "replaced", "extra attributes", "expected server html", "did not expect",
        ]
        .contains(where: text.contains)
      else { return nil }
      if text.contains("next.js") || text.contains("nextjs.org") { return .next }
      if text.contains("vue") || text.contains("hydration completed but contains") { return .vue }
      if text.contains("svelte") || text.contains("hydration_mismatch") { return .svelte }
      if text.contains("astro") { return .astro }
      if text.contains("react") || text.contains("server html")
        || text.contains("did not match. server:")
      {
        return .react
      }
      return .generic
    }
  }

  struct Fragment: Equatable {
    let text: String
    let changed: Bool
  }

  struct Mismatch: Decodable, Identifiable {
    let path: [Int]
    let field: String
    let server: String
    let client: String
    var id: String { path.map(String.init).joined(separator: ".") + ":" + field }

    var valid: Bool {
      path.count <= 32 && path.allSatisfy { (0...10000).contains($0) }
        && [
          "text", "tag", "class", "id", "style", "title", "lang", "dir", "role",
          "aria-label", "aria-expanded", "hidden", "data-theme",
        ].contains(field)
        && server.utf8.count <= 2048 && client.utf8.count <= 2048 && server != client
    }

    /// Work in graphemes so Hebrew combining marks and emoji never split between runs.
    var diff: (server: [Fragment], client: [Fragment]) {
      let changes = client.difference(from: server)
      var removed = Set<Int>()
      var inserted = Set<Int>()
      for change in changes {
        switch change {
        case .remove(let offset, _, _): removed.insert(offset)
        case .insert(let offset, _, _): inserted.insert(offset)
        }
      }
      return (Self.runs(server, removed), Self.runs(client, inserted))
    }

    private static func runs(_ text: String, _ offsets: Set<Int>) -> [Fragment] {
      var result = [Fragment]()
      var buffer = ""
      var changed = false
      for (index, character) in text.enumerated() {
        if changed != offsets.contains(index) {
          if !buffer.isEmpty { result.append(Fragment(text: buffer, changed: changed)) }
          buffer = ""
          changed.toggle()
        }
        buffer.append(character)
      }
      if !buffer.isEmpty { result.append(Fragment(text: buffer, changed: changed)) }
      return result
    }
  }

  private(set) var signals: [Signal] = []
  private(set) var mismatches: [Mismatch] = []
  var preDocument = false
  private(set) var compared = false

  mutating func observe(_ message: String) {
    if let signal = Signal.parse(message), !signals.contains(signal) { signals.append(signal) }
  }

  mutating func compare(_ candidates: [Mismatch]) {
    guard preDocument, !signals.isEmpty, !compared else { return }
    // Freeze even an empty result. Later edits by the user are not hydration evidence.
    compared = true
    var seen = Set<String>()
    mismatches = candidates.prefix(24).filter { $0.valid && seen.insert($0.id).inserted }
  }

  var summary: String { signals.map(\.rawValue).joined(separator: ", ") }

  /// Only structural coordinates and known field names leave the inspector.
  var prompt: String {
    let locations = mismatches.map { "- body (zero-based element path) \($0.id)" }
    return
      ([
        "Diagnose the SSR hydration mismatch (\(summary)).",
        "Check these possible differences between the server and first client render:",
      ] + locations + [
        "Check locale, time, random IDs, invalid nesting and browser-only state.",
        "Propose a minimal deterministic fix and a regression test. Keep SSR enabled.",
      ]).joined(separator: "\n")
  }
}
