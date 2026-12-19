// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Defensive text sanitizer for untrusted agent labels, identifiers, window titles, and UI strings.
///
/// Streams directly over `input.unicodeScalars` without upfront prefix truncation, strips 7-bit and
/// 8-bit ANSI escape sequences (bounding unterminated control strings to 256 scalars / line break),
/// C0/C1 controls, Unicode Tags (`U+E0000...U+E007F`), variation selector supplements, invisible
/// fillers (`U+2800`, `U+3164`, `U+FFA0`, `U+115F`, `U+1160`), BiDi overrides/isolates,
/// `U+2028`/`U+2029` line/paragraph separators, and optional zero-width characters, collapses
/// whitespace, and caps output length on valid UTF-8 grapheme boundaries.
public enum AgentStringSanitizer {
  public static let defaultLabelMaxUTF8Bytes: Int = 128
  public static let defaultTitleMaxUTF8Bytes: Int = 256
  public static let defaultIdentifierMaxUTF8Bytes: Int = 128

  /// Maximum payload scalars scanned when looking for a control-string terminator (ST / BEL).
  private static let maxControlStringScalars: Int = 256

  /// Sanitizes an untrusted string according to the supplied options.
  public static func sanitize(
    _ input: String,
    preserveNewlinesAndTabs: Bool = false,
    stripZeroWidth: Bool = false,
    collapseWhitespace: Bool = true,
    maxUTF8Bytes: Int? = nil
  ) -> String {
    if let limit = maxUTF8Bytes, limit <= 0 {
      return ""
    }

    let scalars = input.unicodeScalars
    let softByteLimit: Int? = maxUTF8Bytes.map { limit in
      // Allow a small margin beyond the byte cap so extended grapheme clusters at the boundary
      // are complete before exact grapheme-safe truncation.
      limit > Int.max - 64 ? Int.max : limit + 64
    }

    var output = String.UnicodeScalarView()
    var outputUTF8Bytes = 0
    var pendingSpace = false
    var index = scalars.startIndex

    while index < scalars.endIndex {
      let scalar = scalars[index]
      let value = scalar.value

      // 1. Strip 7-bit and 8-bit ANSI escape sequences (CSI, OSC, DCS/SOS/PM/APC, 2-byte escapes).
      if let skipped = consumeANSISequence(in: scalars, startingAt: index) {
        index = skipped
        continue
      }

      // 2. Unconditionally strip Unicode Tags, invisible smuggling/filler characters, and U+2028/2029.
      if isAlwaysStrippedInvisible(value) {
        index = scalars.index(after: index)
        continue
      }

      // 3. Strip BiDi overrides, isolates, and directional marks.
      if isBiDiControl(value) {
        index = scalars.index(after: index)
        continue
      }

      // 4. Strip zero-width and invisible formatting scalars when requested.
      if stripZeroWidth && isZeroWidthOrInvisible(value) {
        index = scalars.index(after: index)
        continue
      }

      // 5. Handle newlines, tabs, whitespace, and C0/C1 control characters.
      if preserveNewlinesAndTabs {
        if value == 0x0D {  // CR -> normalize CRLF or CR to LF
          let next = scalars.index(after: index)
          if next < scalars.endIndex && scalars[next].value == 0x0A {
            index = scalars.index(after: next)
          } else {
            index = next
          }
          pendingSpace = false
          appendScalar(Unicode.Scalar(0x0A)!, to: &output, utf8Bytes: &outputUTF8Bytes)
        } else if value == 0x0A {  // LF
          index = scalars.index(after: index)
          pendingSpace = false
          appendScalar(Unicode.Scalar(0x0A)!, to: &output, utf8Bytes: &outputUTF8Bytes)
        } else if value == 0x09 {  // TAB
          index = scalars.index(after: index)
          pendingSpace = false
          appendScalar(scalar, to: &output, utf8Bytes: &outputUTF8Bytes)
        } else if isC0OrC1Control(value) {
          index = scalars.index(after: index)
          continue
        } else if scalar.properties.isWhitespace {
          index = scalars.index(after: index)
          if collapseWhitespace {
            if !output.isEmpty && output.last?.value != 0x0A && output.last?.value != 0x09 {
              pendingSpace = true
            }
          } else {
            appendScalar(scalar, to: &output, utf8Bytes: &outputUTF8Bytes)
          }
        } else {
          index = scalars.index(after: index)
          if pendingSpace {
            appendScalar(Unicode.Scalar(0x20)!, to: &output, utf8Bytes: &outputUTF8Bytes)
            pendingSpace = false
          }
          appendScalar(scalar, to: &output, utf8Bytes: &outputUTF8Bytes)
        }
      } else {
        if isLineBreakOrTab(value) || scalar.properties.isWhitespace {
          index = scalars.index(after: index)
          if collapseWhitespace {
            if !output.isEmpty {
              pendingSpace = true
            }
          } else if !isC0OrC1Control(value) {
            appendScalar(scalar, to: &output, utf8Bytes: &outputUTF8Bytes)
          }
        } else if isC0OrC1Control(value) {
          index = scalars.index(after: index)
          continue
        } else {
          index = scalars.index(after: index)
          if pendingSpace {
            appendScalar(Unicode.Scalar(0x20)!, to: &output, utf8Bytes: &outputUTF8Bytes)
            pendingSpace = false
          }
          appendScalar(scalar, to: &output, utf8Bytes: &outputUTF8Bytes)
        }
      }

      if let softByteLimit, outputUTF8Bytes > softByteLimit {
        break
      }
    }

    var result = String(output)
    if let limit = maxUTF8Bytes {
      result = truncateUTF8(result, maxBytes: limit)
      if collapseWhitespace && !preserveNewlinesAndTabs {
        result = result.trimmingCharacters(in: CharacterSet(charactersIn: " "))
      }
    }
    return result
  }

  /// Sanitizes an agent display label for UI presentation (single line, no zero-width chars, capped).
  public static func sanitizeLabel(
    _ input: String, maxUTF8Bytes: Int = defaultLabelMaxUTF8Bytes
  ) -> String {
    sanitize(
      input,
      preserveNewlinesAndTabs: false,
      stripZeroWidth: true,
      collapseWhitespace: true,
      maxUTF8Bytes: maxUTF8Bytes)
  }

  /// Sanitizes an identifier such as a profile slug or client hint (single line, no zero-width chars).
  public static func sanitizeIdentifier(
    _ input: String, maxUTF8Bytes: Int = defaultIdentifierMaxUTF8Bytes
  ) -> String {
    sanitize(
      input,
      preserveNewlinesAndTabs: false,
      stripZeroWidth: true,
      collapseWhitespace: true,
      maxUTF8Bytes: maxUTF8Bytes)
  }

  /// Sanitizes a window or tab title for safe display (single line, no zero-width/smuggling chars).
  public static func sanitizeTitle(
    _ input: String, maxUTF8Bytes: Int = defaultTitleMaxUTF8Bytes
  ) -> String {
    sanitize(
      input,
      preserveNewlinesAndTabs: false,
      stripZeroWidth: true,
      collapseWhitespace: true,
      maxUTF8Bytes: maxUTF8Bytes)
  }

  /// Truncates `input` to at most `maxBytes` UTF-8 bytes without splitting any extended grapheme
  /// cluster or multi-byte UTF-8 sequence.
  public static func truncateUTF8(_ input: String, maxBytes: Int) -> String {
    guard maxBytes > 0 else { return "" }
    if input.utf8.count <= maxBytes {
      return input
    }
    var usedBytes = 0
    var endIndex = input.startIndex
    for character in input {
      let charBytes = character.utf8.count
      if usedBytes + charBytes > maxBytes {
        break
      }
      usedBytes += charBytes
      endIndex = input.index(after: endIndex)
    }
    return String(input[..<endIndex])
  }

  private static func appendScalar(
    _ scalar: Unicode.Scalar,
    to view: inout String.UnicodeScalarView,
    utf8Bytes: inout Int
  ) {
    view.append(scalar)
    utf8Bytes += scalar.utf8.count
  }

  private static func consumeANSISequence(
    in scalars: String.UnicodeScalarView, startingAt start: String.UnicodeScalarView.Index
  ) -> String.UnicodeScalarView.Index? {
    let first = scalars[start].value
    let afterFirst = scalars.index(after: start)

    if first == 0x1B {  // ESC
      guard afterFirst < scalars.endIndex else { return afterFirst }
      let next = scalars[afterFirst].value
      let afterSecond = scalars.index(after: afterFirst)
      if next == 0x5B {  // CSI: ESC [
        return consumeCSIBody(in: scalars, startingAt: afterSecond)
      }
      if next == 0x5D {  // OSC: ESC ]
        return consumeStringTerminatedBody(
          in: scalars, startingAt: afterSecond, introducerEnd: afterSecond, allowBEL: true)
      }
      if next == 0x50 || next == 0x58 || next == 0x5E || next == 0x5F {  // DCS / SOS / PM / APC
        return consumeStringTerminatedBody(
          in: scalars, startingAt: afterSecond, introducerEnd: afterSecond, allowBEL: false)
      }
      if (0x20...0x2F).contains(next) {  // nF intermediate sequence
        var cursor = afterSecond
        var scanned = 0
        while cursor < scalars.endIndex && scanned < 16
          && (0x20...0x2F).contains(scalars[cursor].value)
        {
          cursor = scalars.index(after: cursor)
          scanned += 1
        }
        if cursor < scalars.endIndex && (0x30...0x7E).contains(scalars[cursor].value) {
          cursor = scalars.index(after: cursor)
        }
        return cursor
      }
      if (0x40...0x7E).contains(next) {  // 2-byte ESC sequence
        return afterSecond
      }
      return afterFirst
    }

    if first == 0x9B {  // 8-bit CSI
      return consumeCSIBody(in: scalars, startingAt: afterFirst)
    }
    if first == 0x9D {  // 8-bit OSC
      return consumeStringTerminatedBody(
        in: scalars, startingAt: afterFirst, introducerEnd: afterFirst, allowBEL: true)
    }
    if first == 0x90 || first == 0x98 || first == 0x9E || first == 0x9F {  // 8-bit DCS/SOS/PM/APC
      return consumeStringTerminatedBody(
        in: scalars, startingAt: afterFirst, introducerEnd: afterFirst, allowBEL: false)
    }
    return nil
  }

  private static func consumeCSIBody(
    in scalars: String.UnicodeScalarView, startingAt start: String.UnicodeScalarView.Index
  ) -> String.UnicodeScalarView.Index {
    var cursor = start
    var scanned = 0
    while cursor < scalars.endIndex && scanned < 64
      && (0x30...0x3F).contains(scalars[cursor].value)
    {
      cursor = scalars.index(after: cursor)
      scanned += 1
    }
    while cursor < scalars.endIndex && scanned < 80
      && (0x20...0x2F).contains(scalars[cursor].value)
    {
      cursor = scalars.index(after: cursor)
      scanned += 1
    }
    if cursor < scalars.endIndex && (0x40...0x7E).contains(scalars[cursor].value) {
      cursor = scalars.index(after: cursor)
    }
    return cursor
  }

  /// Scans for a control-string terminator (BEL, 8-bit ST, or 7-bit `ESC \`), bounded to
  /// `maxControlStringScalars` scalars and stopping at line breaks. If no terminator is found,
  /// returns `introducerEnd` so only the 1-2 scalar introducer is stripped and trailing text is
  /// never erased.
  private static func consumeStringTerminatedBody(
    in scalars: String.UnicodeScalarView,
    startingAt start: String.UnicodeScalarView.Index,
    introducerEnd: String.UnicodeScalarView.Index,
    allowBEL: Bool
  ) -> String.UnicodeScalarView.Index {
    var cursor = start
    var scanned = 0
    while cursor < scalars.endIndex && scanned < maxControlStringScalars {
      let value = scalars[cursor].value
      if allowBEL && value == 0x07 {
        return scalars.index(after: cursor)
      }
      if value == 0x9C {  // 8-bit ST
        return scalars.index(after: cursor)
      }
      if value == 0x1B {
        let next = scalars.index(after: cursor)
        if next < scalars.endIndex && scalars[next].value == 0x5C {
          return scalars.index(after: next)  // 7-bit ST: ESC \
        }
      }
      if value == 0x0A || value == 0x0D {
        return introducerEnd
      }
      cursor = scalars.index(after: cursor)
      scanned += 1
    }
    return introducerEnd
  }

  static func isC0OrC1Control(_ value: UInt32) -> Bool {
    value <= 0x1F || value == 0x7F || (0x80...0x9F).contains(value)
  }

  static func isLineBreakOrTab(_ value: UInt32) -> Bool {
    value == 0x09 || value == 0x0A || value == 0x0B || value == 0x0C || value == 0x0D
      || value == 0x85
  }

  static func isAlwaysStrippedInvisible(_ value: UInt32) -> Bool {
    (0xE0000...0xE007F).contains(value)  // Unicode Tags
      || (0xE0100...0xE01EF).contains(value)  // Variation Selectors Supplement
      || value == 0x2028 || value == 0x2029  // Line / Paragraph Separators
      || value == 0x2800  // Braille Pattern Blank
      || value == 0x3164 || value == 0xFFA0  // Hangul / Halfwidth Hangul Fillers
      || value == 0x115F || value == 0x1160  // Hangul Choseong / Jungseong Fillers
      || (0x2061...0x2064).contains(value)  // Invisible math operators
      || (0x206A...0x206F).contains(value)  // Deprecated format characters
      || (0xFFF9...0xFFFB).contains(value)  // Interlinear annotation anchors
  }

  static func isBiDiControl(_ value: UInt32) -> Bool {
    value == 0x061C
      || (0x200E...0x200F).contains(value)
      || (0x202A...0x202E).contains(value)
      || (0x2066...0x2069).contains(value)
  }

  static func isZeroWidthOrInvisible(_ value: UInt32) -> Bool {
    value == 0x00AD
      || value == 0x034F
      || value == 0x180E
      || (0x200B...0x200D).contains(value)
      || value == 0x2060
      || value == 0xFEFF
  }

  static func isVariationSelector(_ value: UInt32) -> Bool {
    (0xFE00...0xFE0F).contains(value)
      || (0xE0100...0xE01EF).contains(value)
  }
}
