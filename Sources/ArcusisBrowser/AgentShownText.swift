// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  /// Text from a page or another program, made safe for a window the user has to trust.
  enum AgentShownText {
    private static let marksPerLetter = 2
    /// The marks of our own sentences, and everything that looks like one of them.
    private static let quotationMarks: Set<Unicode.Scalar> = [
      "\"", "“", "”", "„", "‟", "«", "»", "״", "\u{02BA}", "\u{02DD}", "\u{02EE}", "\u{02F5}",
      "\u{02F6}", "\u{1CD3}", "\u{2033}", "\u{2034}", "\u{2036}", "\u{2037}", "\u{2057}",
      "\u{275D}",
      "\u{275E}", "\u{2760}", "\u{2E42}", "\u{3003}", "\u{301D}", "\u{301E}", "\u{301F}",
      "\u{FF02}",
      "\u{1F676}", "\u{1F677}", "\u{1F678}",
    ]
    /// Two of them side by side look like a quotation mark.
    private static let apostrophes: Set<Unicode.Scalar> = [
      "'", "`", "´", "‘", "’", "‚", "‛", "׳", "\u{02B9}", "\u{02BB}", "\u{02BC}", "\u{02BD}",
      "\u{02C8}", "\u{02CA}", "\u{02CB}", "\u{02F4}", "\u{2032}", "\u{2035}", "\u{275B}",
      "\u{275C}",
      "\u{A78C}", "\u{FF07}", "\u{FF40}",
    ]

    /// `nil` if nothing visible is left. A text that is cut ends in "…".
    static func clean(_ raw: String?, limit: Int = 120) -> String? {
      // A letter with its marks takes at most 12 bytes. The rest is room for the cut.
      guard let text = readable(raw, maxBytes: (limit + 1) * 12) else { return nil }
      guard text.count > limit else { return text }
      return text.prefix(limit - 1).trimmingCharacters(in: .whitespaces) + "…"
    }

    fileprivate static func readable(_ raw: String?, maxBytes: Int = .max) -> String? {
      guard let raw else { return nil }
      let label = AgentStringSanitizer.sanitizeLabel(raw, maxUTF8Bytes: maxBytes)
      let text = visible(label).trimmingCharacters(in: .whitespaces)
      return text.isEmpty ? nil : text
    }

    /// Our own sentences put some names between quotation marks, so a foreign text has none. Marks
    /// that are piled up on one letter could cover the lines around it.
    private static func visible(_ text: String) -> String {
      var result = String.UnicodeScalarView()
      var marks = marksPerLetter
      for scalar in text.unicodeScalars where !hasNoShape(scalar) {
        if isMark(scalar) {
          guard marks < marksPerLetter else { continue }
          marks += 1
        } else {
          marks = scalar == " " ? marksPerLetter : 0
        }
        let shown = quotationMarks.contains(scalar) ? "'" : scalar
        if apostrophes.contains(shown), let last = result.last, apostrophes.contains(last) {
          continue
        }
        result.append(shown)
      }
      return String(result)
    }

    private static func hasNoShape(_ scalar: Unicode.Scalar) -> Bool {
      if scalar == "\u{FFFC}" || scalar.properties.isDefaultIgnorableCodePoint { return true }
      switch scalar.properties.generalCategory {
      case .control, .format, .surrogate, .privateUse, .unassigned: return true
      default: return false
      }
    }

    private static func isMark(_ scalar: Unicode.Scalar) -> Bool {
      switch scalar.properties.generalCategory {
      case .nonspacingMark, .spacingMark, .enclosingMark: true
      default: false
      }
    }
  }

  /// A text that a yes covers. It is shown as a whole. If it is too long for that, only a no is
  /// possible.
  struct AgentWholeText: Equatable, Sendable {
    let text: String
    /// How many letters are not shown.
    let missing: Int

    /// `nil` if nothing visible is left.
    init?(_ raw: String?, limit: Int = 4_096) {
      self.init(shown: AgentShownText.readable(raw), limit: limit)
    }

    /// A text that would be entered. Its line breaks are shown, because one can send a message.
    init?(entered raw: String?, limit: Int = 20_000) {
      let lines = raw?.split(omittingEmptySubsequences: false) { $0.isNewline }
        .map { AgentShownText.readable(String($0)) ?? "" }
      self.init(shown: lines?.joined(separator: "↵\n"), limit: limit)
    }

    private init?(shown: String?, limit: Int) {
      guard let shown, !shown.isEmpty else { return nil }
      missing = max(0, shown.count - limit)
      text = missing == 0 ? shown : shown.prefix(limit) + "…"
    }
  }

  /// A key as a question shows it. A space or a line break would look like nothing.
  enum AgentShownKey {
    private static let names: [Character: String] = [
      " ": "Space", "\t": "Tab", "\r": "Return", "\n": "Return", "\r\n": "Return",
      "\u{3}": "Enter", "\u{8}": "Delete", "\u{1B}": "Escape", "\u{7F}": "Delete",
      "\u{F700}": "Up", "\u{F701}": "Down", "\u{F702}": "Left", "\u{F703}": "Right",
      "\u{F728}": "Forward Delete",
    ]

    static func name(_ raw: String?) -> String? {
      guard let raw, let key = raw.last else { return nil }
      let name = names[key] ?? (key.isWhitespace ? "Space" : nil)
      return name.map { (AgentShownText.clean(String(raw.dropLast())) ?? "") + $0 }
        ?? AgentShownText.clean(raw)
    }
  }

  /// An address as a question shows it: the site on its own, then the rest.
  struct AgentShownAddress: Equatable, Sendable {
    /// Never cut, because the end of a host name says whose it is. Letters of other alphabets are
    /// written as "xn--", because some of them look like ours. `nil` if there is no host.
    let site: String?
    let rest: String?
    /// How many letters of an address that would be opened are not shown.
    let missing: Int

    /// - Parameter isComplete: An address that would be opened is shown as a whole, because it can
    ///   carry something away. The one of the page may hold a secret and ends before the "?".
    init(_ url: URL?, isComplete: Bool) {
      let parts = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: true) }
      let host = parts?.encodedHost?.lowercased() ?? ""
      site = host.isEmpty ? nil : Self.site(of: parts, host)
      guard isComplete else {
        missing = 0
        rest = AgentShownText.clean(
          site == nil ? url?.scheme.map { "\($0):" } : Self.path(of: parts), limit: 4_096)
        return
      }
      let whole = AgentWholeText(
        site == nil ? url?.absoluteString : Self.path(of: parts, withTheEnd: true),
        limit: AgentURLPolicy.maxURLLength)
      rest = whole?.text
      missing = whole?.missing ?? 0
    }

    private static func site(of parts: URLComponents?, _ host: String) -> String {
      let scheme = parts?.scheme?.lowercased() ?? ""
      return (scheme == "https" ? "" : "\(scheme)://") + host
        + (parts?.port.map { ":\($0)" } ?? "")
    }

    private static func path(of parts: URLComponents?, withTheEnd: Bool = false) -> String? {
      guard let parts else { return nil }
      let query = parts.percentEncodedQuery.map { "?\($0)" } ?? ""
      let fragment = parts.percentEncodedFragment.map { "#\($0)" } ?? ""
      let path = parts.percentEncodedPath + (withTheEnd ? query + fragment : "")
      return path == "/" ? nil : path
    }
  }
#endif
