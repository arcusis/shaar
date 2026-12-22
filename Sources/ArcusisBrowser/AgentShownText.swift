// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import ShaarAgentProtocol
  import Synchronization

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
      guard let text = readable(raw) else { return nil }
      guard text.count > limit else { return text }
      return text.prefix(limit - 1).trimmingCharacters(in: .whitespaces) + "…"
    }

    fileprivate static func readable(_ raw: String?) -> String? {
      let words = raw.map { visible($0).split(separator: " ") } ?? []
      return words.isEmpty ? nil : words.joined(separator: " ")
    }

    /// What can be seen of a text. Nothing else is left out: a page shows the rest of a command for
    /// a terminal like any other text.
    ///
    /// Our own sentences put some names between quotation marks, so a foreign text has none. Marks
    /// that are piled up on one letter could cover the lines around it.
    private static func visible(_ raw: String) -> String {
      var result = String.UnicodeScalarView()
      var marks = marksPerLetter
      for raw in raw.unicodeScalars {
        let scalar = raw.properties.isWhitespace ? " " : raw
        guard !hasNoShape(scalar), !isMark(scalar) || marks < marksPerLetter else { continue }
        if isMark(scalar) { marks += 1 } else { marks = scalar == " " ? marksPerLetter : 0 }
        let shown = quotationMarks.contains(scalar) ? "'" : scalar
        if apostrophes.contains(shown), let last = result.last, apostrophes.contains(last) {
          continue
        }
        result.append(shown)
      }
      return String(result)
    }

    fileprivate static func hasNoShape(_ scalar: Unicode.Scalar) -> Bool {
      if ["\u{2800}", "\u{FFFC}"].contains(scalar) || scalar.properties.isDefaultIgnorableCodePoint
      {
        return true
      }
      switch scalar.properties.generalCategory {
      case .control, .format, .surrogate, .privateUse, .unassigned: return true
      default: return false
      }
    }

    fileprivate static func isMark(_ scalar: Unicode.Scalar) -> Bool {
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
      guard let shown = AgentShownText.readable(raw) else { return nil }
      missing = max(0, shown.count - limit)
      text = missing == 0 ? shown : shown.prefix(limit) + "…"
    }
  }

  /// A text that would be entered, exactly as it would be. It has a frame of its own, so its marks
  /// can stay. Line breaks and tabs are shown as signs, because one can send a message.
  struct AgentEnteredText: Equatable, Sendable {
    private static let limit = 20_000
    /// The font service of macOS can stop answering if many threads measure at the same time.
    private static let measuring = Mutex(())
    /// They change how the letters beside them look.
    private static let joiners: Set<Unicode.Scalar> = [
      "\u{200C}", "\u{200D}", "\u{FE0E}", "\u{FE0F}",
    ]
    /// England, Scotland and Wales. Only here "tag" letters belong to something that is drawn.
    private static let flags: Set<Character> = [
      "\u{1F3F4}\u{E0067}\u{E0062}\u{E0065}\u{E006E}\u{E0067}\u{E007F}",
      "\u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}",
      "\u{1F3F4}\u{E0067}\u{E0062}\u{E0077}\u{E006C}\u{E0073}\u{E007F}",
    ]

    /// `nil` if nothing of it can be seen.
    let text: String?
    /// How much is not shown and could tell somebody else something. Then only a no is possible.
    let missing: Int
    /// How many characters would be entered without being seen. Emoji and some languages need
    /// such characters, so they are no reason to refuse.
    let unseen: Int

    init(_ raw: String) {
      var shown = String.UnicodeScalarView()
      var (unseen, missing) = (0, 0)
      var previous: Unicode.Scalar?
      for character in raw {
        if let sign = Self.sign(for: character) {
          shown += sign.unicodeScalars
          previous = nil
          continue
        }
        let isFlag = Self.flags.contains(character)
        for scalar in character.unicodeScalars {
          let belongsHere = isFlag || Self.selectsAForm(scalar, of: previous)
          previous = scalar
          if AgentShownText.hasNoShape(scalar) {
            unseen += 1
            if Self.canCarryAMessage(scalar), !belongsHere { missing += 1 }
            guard belongsHere || Self.joiners.contains(scalar) else { continue }
          }
          shown.append(scalar)
        }
      }
      let isBlank = shown.allSatisfy {
        $0.properties.isWhitespace || AgentShownText.hasNoShape($0)
      }
      let rest = max(0, shown.count - Self.limit)
      let shownLines = shown.dropLast(rest).split(
        separator: "\n", omittingEmptySubsequences: false
      ).map(String.init)
      let lines = Self.measuring.withLock { _ in shownLines.map(Self.keptInItsLine) }
      let end = rest > 0 ? "…" : ""
      text = isBlank ? nil : lines.map(\.text).joined(separator: "\n") + end
      self.missing = missing + rest + lines.map(\.missing).reduce(0, +)
      self.unseen = unseen
    }

    /// Marks that are piled up draw over the lines around them, so that a number there reads like
    /// another one. A line with such marks is shown without its marks, and they are missing. Some
    /// letters of old scripts reach as far without a mark, so at least one counts as missing.
    private static func keptInItsLine(_ line: String) -> (text: String, missing: Int) {
      guard !staysInItsLine(line) else { return (line, 0) }
      let letters = line.unicodeScalars.filter { !AgentShownText.isMark($0) }
      let marks = line.unicodeScalars.count - letters.count
      return (String(String.UnicodeScalarView(letters)), max(1, marks))
    }

    /// Measured in the font of the frame. The limits leave room for the highest letters of Thai and
    /// the lowest ones of Khmer. The room between the lines of `AgentForeignLines` belongs to them.
    private static func staysInItsLine(_ text: String) -> Bool {
      let font = NSFont.preferredFont(forTextStyle: .body)
      let line = CTLineCreateWithAttributedString(
        NSAttributedString(string: text, attributes: [.font: font]))
      let drawn = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
      return drawn.maxY <= font.pointSize * 1.15 && drawn.minY >= font.pointSize * -0.7
    }

    private static func sign(for character: Character) -> String? {
      if character.isNewline { return "↵\n" }
      return character == "\t" ? "⇥" : nil
    }

    /// "Tag" letters and the signs that select a form of a letter. Each of them can stand for one
    /// letter of a hidden message.
    private static func canCarryAMessage(_ scalar: Unicode.Scalar) -> Bool {
      (0xE0000...0xE007F).contains(scalar.value) || isSelector(scalar)
    }

    private static func isSelector(_ scalar: Unicode.Scalar) -> Bool {
      (0xFE00...0xFE0D).contains(scalar.value) || (0xE0100...0xE01EF).contains(scalar.value)
    }

    /// Chinese and Japanese names need one such sign behind a letter.
    private static func selectsAForm(
      _ scalar: Unicode.Scalar, of letter: Unicode.Scalar?
    ) -> Bool {
      isSelector(scalar) && letter?.properties.isIdeographic == true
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
    /// How many letters of an address that would be opened are not shown. A user name or a password
    /// in it is one reason: it could carry something away.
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
      missing =
        (whole?.missing ?? 0) + (parts?.percentEncodedUser?.count ?? 0)
        + (parts?.percentEncodedPassword?.count ?? 0)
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
