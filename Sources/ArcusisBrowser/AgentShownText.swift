// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  /// Text from a page or another program, made safe for a window the user has to trust.
  enum AgentShownText {
    private static let marksPerLetter = 2
    private static let quotationMarks: Set<Unicode.Scalar> = [
      "\"", "“", "”", "„", "‟", "«", "»", "״",
    ]

    /// `nil` if nothing visible is left. A text that is cut ends in "…".
    static func clean(_ raw: String?, limit: Int = 120) -> String? {
      guard let raw else { return nil }
      // A letter with its marks takes at most 12 bytes. The rest is room for the cut.
      let label = AgentStringSanitizer.sanitizeLabel(raw, maxUTF8Bytes: (limit + 1) * 12)
      let text = visible(label).trimmingCharacters(in: .whitespaces)
      guard !text.isEmpty else { return nil }
      guard text.count > limit else { return text }
      return text.prefix(limit - 1).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// The window puts foreign text between quotation marks, so the text itself has none. Marks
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
        result.append(quotationMarks.contains(scalar) ? "'" : scalar)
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

  /// An address as a question shows it: the site on its own, then the rest.
  struct AgentShownAddress: Equatable, Sendable {
    /// Never cut, because the end of a host name says whose it is. `nil` if there is no host.
    let site: String?
    let rest: String?

    /// - Parameter isComplete: An address that would be opened is shown as a whole, because it can
    ///   carry something away. The one of the page may hold a secret and ends before the "?".
    init(_ url: URL?, isComplete: Bool) {
      guard let url, let host = url.host(percentEncoded: true), !host.isEmpty else {
        site = nil
        rest = AgentShownText.clean(url?.scheme.map { "\($0):" })
        return
      }
      let port = url.port.map { ":\($0)" } ?? ""
      let scheme = url.scheme == "https" ? "" : "\(url.scheme ?? "")://"
      site = scheme + host.lowercased() + port
      var parts = url.path(percentEncoded: true)
      if isComplete {
        parts += url.query(percentEncoded: true).map { "?\($0)" } ?? ""
        parts += url.fragment(percentEncoded: true).map { "#\($0)" } ?? ""
      }
      rest = parts == "/" ? nil : AgentShownText.clean(parts, limit: 4_096)
    }
  }
#endif
