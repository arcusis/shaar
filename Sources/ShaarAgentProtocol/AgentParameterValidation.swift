// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Mouse button accepted by `click` RPC actions.
public enum AgentClickButton: String, Codable, CaseIterable, Equatable, Sendable {
  case left
  case right
  case middle
}

/// Named scroll direction accepted by `scroll` RPC actions.
public enum AgentScrollDirection: String, Codable, CaseIterable, Equatable, Sendable {
  case up
  case down
  case left
  case right
  case top
  case bottom
}

/// Image encoding format accepted by `screenshot` RPC actions.
public enum AgentScreenshotFormat: String, Codable, CaseIterable, Equatable, Sendable {
  case png
  case jpeg
}

/// Navigation readiness / document load state accepted by `open` and `wait` RPC actions.
public enum AgentLoadState: String, Codable, CaseIterable, Equatable, Sendable {
  case none
  case commit
  case domcontentloaded
  case load
  case networkidle
}

/// Element visibility / DOM attachment state accepted by `wait` RPC actions.
public enum AgentWaitElementState: String, Codable, CaseIterable, Equatable, Sendable {
  case attached
  case detached
  case visible
  case hidden
}

/// Shared parameter validation bounds used across host, CLI, and MCP adapters.
public enum AgentParameterLimits: Sendable {
  public static let maxSnapshotBytes: Int = AgentProtocolConstants.maxFrameBytes
  public static let minWindowDimension: Int = 1
  public static let maxWindowDimension: Int = 16_384
  public static let maxScrollAmount: Int = 100_000
  public static let maxDownloadsListLimit: Int = 1_000
  public static let minTimeoutMs: Int = 1
  public static let maxTimeoutMs: Int = 300_000
  public static let minScreenshotQuality: Int = 1
  public static let maxScreenshotQuality: Int = 100
  public static let maxClickCount: Int = 3
  public static let maxStdinBytes: Int = 1_048_576
  public static let maxFillValueUTF8Bytes: Int = 1_048_576
  public static let maxSelectorUTF8Bytes: Int = AgentProfileSelector.maxSelectorUTF8Bytes
  public static let maxWireErrorTextUTF8Bytes: Int = 512
  public static let maxWireErrorDetailsEntries: Int = 32
  public static let maxWireErrorDetailsDepth: Int = 4
}

/// Shared parameter validation helpers for keyboard chords and wire payloads.
public enum AgentParameterValidation: Sendable {
  /// Disallowed macOS Command / Meta / OS / Super / Win modifier and key tokens.
  public static let forbiddenCommandModifierTokens: Set<String> = [
    "cmd",
    "command",
    "commandkey",
    "cmdleft",
    "cmdright",
    "commandleft",
    "commandright",
    "lcmd",
    "rcmd",
    "meta",
    "metakey",
    "metaleft",
    "metaright",
    "leftmeta",
    "rightmeta",
    "lmeta",
    "rmeta",
    "os",
    "osleft",
    "osright",
    "super",
    "superleft",
    "superright",
    "win",
    "windows",
    "winleft",
    "winright",
    "⌘",
    "cmdorctrl",
    "cmdorcontrol",
    "commandorctrl",
    "commandorcontrol",
    "controlorcommand",
    "ctrlorcmd",
    "metaorcontrol",
    "metaorctrl",
  ]

  /// Returns `true` when `key` or any entry in `modifiers` contains a forbidden Command/Meta/OS
  /// key or chord token. Applies zero-width stripping and NFKC normalization, detects Command/Meta
  /// Unicode scalars (`⌘`, WebDriver `U+E03D`, `U+E053`), splits on `+`, `-`, `_`, `,`, and
  /// whitespace, and checks ALL tokens without dropping the final token.
  public static func containsForbiddenCommandModifier(
    key: String,
    modifiers: [String] = []
  ) -> Bool {
    containsForbiddenToken(in: key) || modifiers.contains(where: containsForbiddenToken(in:))
  }

  /// Sequence overload of `containsForbiddenCommandModifier(key:modifiers:)` for `Set<String>` and
  /// other string sequences.
  @_disfavoredOverload
  public static func containsForbiddenCommandModifier<S: Sequence>(
    key: String,
    modifiers: S
  ) -> Bool where S.Element == String {
    if containsForbiddenToken(in: key) {
      return true
    }
    for modifier in modifiers where containsForbiddenToken(in: modifier) {
      return true
    }
    return false
  }

  private static func containsForbiddenCommandScalar(_ text: String) -> Bool {
    text.unicodeScalars.contains { scalar in
      scalar == "\u{2318}" || scalar == "\u{E03D}" || scalar == "\u{E053}"
    }
  }

  private static func stripZeroWidthAndIgnorables(_ text: String) -> String {
    var view = String.UnicodeScalarView()
    view.reserveCapacity(text.unicodeScalars.count)
    for scalar in text.unicodeScalars {
      let v = scalar.value
      // Preserve WebDriver Meta private-use scalars U+E03D / U+E053.
      if v == 0xE03D || v == 0xE053 {
        view.append(scalar)
        continue
      }
      if AgentStringSanitizer.isZeroWidthOrInvisible(v)
        || AgentStringSanitizer.isBiDiControl(v)
        || AgentStringSanitizer.isAlwaysStrippedInvisible(v)
        || AgentStringSanitizer.isVariationSelector(v)
        || scalar.properties.isDefaultIgnorableCodePoint
        || scalar.properties.generalCategory == .format
      {
        continue
      }
      view.append(scalar)
    }
    return String(view)
  }

  private static func containsForbiddenToken(in raw: String) -> Bool {
    if containsForbiddenCommandScalar(raw) {
      return true
    }
    let stripped = stripZeroWidthAndIgnorables(raw)
    let nfkc = stripZeroWidthAndIgnorables(stripped.precomposedStringWithCompatibilityMapping)
    if containsForbiddenCommandScalar(nfkc) {
      return true
    }
    let normalized = nfkc.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !normalized.isEmpty else { return false }
    if forbiddenCommandModifierTokens.contains(normalized) {
      return true
    }
    let tokens = normalized.split { ch in
      ch == "+" || ch == "-" || ch == "_" || ch == "," || ch.isWhitespace
    }
    for token in tokens where forbiddenCommandModifierTokens.contains(String(token)) {
      return true
    }
    return false
  }
}

/// Shared convenience helper checking whether `key` or `modifiers` contains any forbidden
/// Command / Meta / OS / Super / Win key or chord token.
public func containsForbiddenCommandModifier(
  key: String,
  modifiers: [String] = []
) -> Bool {
  AgentParameterValidation.containsForbiddenCommandModifier(key: key, modifiers: modifiers)
}

/// Sequence overload of `containsForbiddenCommandModifier(key:modifiers:)`.
@_disfavoredOverload
public func containsForbiddenCommandModifier<S: Sequence>(
  key: String,
  modifiers: S
) -> Bool where S.Element == String {
  AgentParameterValidation.containsForbiddenCommandModifier(key: key, modifiers: modifiers)
}

/// Validated base64 screenshot payload extracted from an agent RPC response envelope.
public struct AgentScreenshotPayload: Equatable, Sendable {
  public static let base64Keys: [String] = [
    "imageBase64",
    "dataBase64",
    "inlineBase64",
    "pngBase64",
  ]

  public let key: String
  public let base64: String
  public let data: Data
  public let format: AgentScreenshotFormat?

  public init(key: String, base64: String, data: Data, format: AgentScreenshotFormat? = nil) {
    self.key = key
    self.base64 = base64
    self.data = data
    self.format = format
  }

  /// Extracts and validates the first non-empty base64-encoded screenshot payload from `dictionary`.
  /// Returns `nil` when absent or when the value is not valid non-empty base64.
  public static func extract(from dictionary: [String: JSONValue]) -> AgentScreenshotPayload? {
    let format = dictionary["format"]?.stringValue.flatMap {
      AgentScreenshotFormat(rawValue: $0.lowercased())
    }
    for key in base64Keys {
      guard case .string(let encoded) = dictionary[key] else { continue }
      guard !encoded.isEmpty,
        let decoded = Data(base64Encoded: encoded),
        !decoded.isEmpty
      else {
        return nil
      }
      return AgentScreenshotPayload(key: key, base64: encoded, data: decoded, format: format)
    }
    return nil
  }

  /// Extracts and validates a screenshot payload from a `JSONValue` object if present.
  @_disfavoredOverload
  public static func extract(from value: JSONValue?) -> AgentScreenshotPayload? {
    guard case .object(let dictionary) = value else { return nil }
    return extract(from: dictionary)
  }

  /// Extracts and validates a screenshot payload from `response`, checking `untrusted` before `data`.
  public static func extract(from response: AgentRPCResponse) -> AgentScreenshotPayload? {
    if let payload = extract(from: response.untrusted) {
      return payload
    }
    return extract(from: response.data)
  }
}

extension AgentRPCError {
  /// Returns a wire-safe copy of this error with ANSI escape sequences, control characters,
  /// zero-width/BiDi/Unicode-tag characters, and untrusted boundary markers scrubbed from
  /// `message`, `hint`, and `details`, while enforcing the anti-enumeration invariant that
  /// `.profileDisabled` is never emitted on the wire.
  public func sanitizedForWire() -> AgentRPCError {
    if code == .profileDisabled {
      return AgentProfileSelectionError.profileUnavailableWireError
    }

    let cleanedMessage = Self.sanitizeWireText(message)
    let safeMessage =
      cleanedMessage.isEmpty ? "Request failed (\(code.rawValue))." : cleanedMessage

    let safeHint: String? = hint.flatMap { raw in
      let cleaned = Self.sanitizeWireText(raw)
      return cleaned.isEmpty ? nil : cleaned
    }

    let safeDetails: [String: JSONValue]? = details.flatMap { dictionary in
      let cleaned = Self.sanitizeWireDetails(dictionary, depth: 0)
      return cleaned.isEmpty ? nil : cleaned
    }

    return AgentRPCError(
      code: code,
      message: safeMessage,
      retryable: retryable,
      hint: safeHint,
      details: safeDetails
    )
  }

  private static func sanitizeWireText(_ raw: String) -> String {
    // Strip ANSI escapes, controls, zero-width, and BiDi first (with bounded pre-truncation
    // budget), neutralize untrusted boundary markers BEFORE final truncation, then strictly enforce
    // `maxWireErrorTextUTF8Bytes` so marker expansion can never exceed the 512-byte wire cap.
    let preClean = AgentStringSanitizer.sanitize(
      raw,
      preserveNewlinesAndTabs: false,
      stripZeroWidth: true,
      collapseWhitespace: true,
      maxUTF8Bytes: AgentParameterLimits.maxWireErrorTextUTF8Bytes * 4
    )
    let neutralized = AgentUntrustedContent.sanitize(preClean).sanitized
    return AgentStringSanitizer.truncateUTF8(
      neutralized,
      maxBytes: AgentParameterLimits.maxWireErrorTextUTF8Bytes
    ).trimmingCharacters(in: CharacterSet(charactersIn: " "))
  }

  private static func sanitizeWireDetails(
    _ dictionary: [String: JSONValue],
    depth: Int
  ) -> [String: JSONValue] {
    guard depth < AgentParameterLimits.maxWireErrorDetailsDepth else { return [:] }
    let entryCap = AgentParameterLimits.maxWireErrorDetailsEntries
    var result: [String: JSONValue] = [:]
    result.reserveCapacity(min(dictionary.count, entryCap))
    for key in dictionary.keys.sorted() {
      guard result.count < entryCap else { break }
      let safeKey = sanitizeWireText(key)
      guard !safeKey.isEmpty, let value = dictionary[key] else { continue }
      result[safeKey] = sanitizeWireJSONValue(value, depth: depth + 1)
    }
    return result
  }

  private static func sanitizeWireJSONValue(_ value: JSONValue, depth: Int) -> JSONValue {
    switch value {
    case .null, .bool, .int, .double:
      return value
    case .string(let text):
      return .string(sanitizeWireText(text))
    case .array(let elements):
      guard depth < AgentParameterLimits.maxWireErrorDetailsDepth else { return .array([]) }
      return .array(
        elements
          .prefix(AgentParameterLimits.maxWireErrorDetailsEntries)
          .map { sanitizeWireJSONValue($0, depth: depth + 1) }
      )
    case .object(let dictionary):
      return .object(sanitizeWireDetails(dictionary, depth: depth))
    }
  }
}
