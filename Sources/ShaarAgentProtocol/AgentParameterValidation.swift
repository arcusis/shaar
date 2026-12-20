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
  public static let maxWireErrorDetailsNodes: Int = 128
  public static let maxWireErrorDetailsUTF8Bytes: Int = 16_384
  public static let maxWireErrorDetailsScannedKeys: Int = 256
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
    "leftcmd",
    "rightcmd",
    "leftcommand",
    "rightcommand",
    "lcmd",
    "rcmd",
    "lcommand",
    "rcommand",
    "meta",
    "metakey",
    "metaleft",
    "metaright",
    "leftmeta",
    "rightmeta",
    "lmeta",
    "rmeta",
    "os",
    "oskey",
    "osleft",
    "osright",
    "leftos",
    "rightos",
    "los",
    "ros",
    "super",
    "superkey",
    "superleft",
    "superright",
    "leftsuper",
    "rightsuper",
    "lsuper",
    "rsuper",
    "win",
    "winkey",
    "windows",
    "windowskey",
    "winleft",
    "winright",
    "leftwin",
    "rightwin",
    "lwin",
    "rwin",
    "leftwindows",
    "rightwindows",
    "⌘",
    "cmdorctrl",
    "cmdorcontrol",
    "commandorctrl",
    "commandorcontrol",
    "controlorcommand",
    "controlorcmd",
    "ctrlorcmd",
    "ctrlorcommand",
    "controlormeta",
    "ctrlormeta",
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
      if (v <= 0x1F && !scalar.properties.isWhitespace)
        || v == 0x7F
        || AgentStringSanitizer.isZeroWidthOrInvisible(v)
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
      var budget = WireDetailsBudget()
      guard budget.consumeNode(bytes: 2) else { return nil }
      let cleaned = Self.sanitizeWireDetails(dictionary, depth: 0, budget: &budget)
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

  private struct WireDetailsBudget {
    var remainingNodes: Int = AgentParameterLimits.maxWireErrorDetailsNodes
    var remainingBytes: Int = AgentParameterLimits.maxWireErrorDetailsUTF8Bytes
    var remainingScannedKeys: Int = AgentParameterLimits.maxWireErrorDetailsScannedKeys

    mutating func consumeNode(bytes: Int) -> Bool {
      guard remainingNodes > 0, bytes >= 0, remainingBytes >= bytes else {
        return false
      }
      remainingNodes -= 1
      remainingBytes -= bytes
      return true
    }

    mutating func consumeBytes(_ bytes: Int) -> Bool {
      guard bytes >= 0, remainingBytes >= bytes else {
        return false
      }
      remainingBytes -= bytes
      return true
    }

    mutating func consumeScannedKey() -> Bool {
      guard remainingScannedKeys > 0 else { return false }
      remainingScannedKeys -= 1
      return true
    }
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
    depth: Int,
    budget: inout WireDetailsBudget
  ) -> [String: JSONValue] {
    guard depth < AgentParameterLimits.maxWireErrorDetailsDepth,
      budget.remainingNodes > 0,
      budget.remainingScannedKeys > 0
    else {
      return [:]
    }
    let entryCap = AgentParameterLimits.maxWireErrorDetailsEntries
    let candidateKeys: [String]
    if dictionary.count <= budget.remainingScannedKeys {
      candidateKeys = dictionary.keys.sorted()
    } else {
      candidateKeys = Array(dictionary.keys.prefix(budget.remainingScannedKeys)).sorted()
    }

    var result: [String: JSONValue] = [:]
    result.reserveCapacity(min(candidateKeys.count, entryCap))
    for key in candidateKeys {
      guard result.count < entryCap, budget.remainingNodes > 0 else { break }
      guard budget.consumeScannedKey() else { break }
      let safeKey = sanitizeWireText(key)
      guard !safeKey.isEmpty, let value = dictionary[key] else { continue }
      let savedNodes = budget.remainingNodes
      let savedBytes = budget.remainingBytes
      let keyOverhead = safeKey.utf8.count + 4
      guard budget.consumeBytes(keyOverhead) else {
        budget.remainingNodes = savedNodes
        budget.remainingBytes = savedBytes
        continue
      }
      guard let sanitizedValue = sanitizeWireJSONValue(value, depth: depth + 1, budget: &budget)
      else {
        budget.remainingNodes = savedNodes
        budget.remainingBytes = savedBytes
        continue
      }
      result[safeKey] = sanitizedValue
    }
    return result
  }

  private static func sanitizeWireJSONValue(
    _ value: JSONValue,
    depth: Int,
    budget: inout WireDetailsBudget
  ) -> JSONValue? {
    switch value {
    case .null:
      guard budget.consumeNode(bytes: 4) else { return nil }
      return .null
    case .bool(let flag):
      guard budget.consumeNode(bytes: flag ? 4 : 5) else { return nil }
      return .bool(flag)
    case .int(let number):
      guard budget.consumeNode(bytes: String(number).utf8.count) else { return nil }
      return .int(number)
    case .double(let number):
      guard number.isFinite else { return nil }
      guard budget.consumeNode(bytes: String(number).utf8.count) else { return nil }
      return .double(number)
    case .string(let text):
      let cleaned = sanitizeWireText(text)
      guard budget.consumeNode(bytes: cleaned.utf8.count + 2) else { return nil }
      return .string(cleaned)
    case .array(let elements):
      guard depth < AgentParameterLimits.maxWireErrorDetailsDepth else { return nil }
      guard budget.consumeNode(bytes: 2) else { return nil }
      var sanitizedElements: [JSONValue] = []
      let cap = min(elements.count, AgentParameterLimits.maxWireErrorDetailsEntries)
      sanitizedElements.reserveCapacity(cap)
      for element in elements.prefix(AgentParameterLimits.maxWireErrorDetailsEntries) {
        guard budget.remainingNodes > 0 else { break }
        let savedNodes = budget.remainingNodes
        let savedBytes = budget.remainingBytes
        if !sanitizedElements.isEmpty && !budget.consumeBytes(1) {
          budget.remainingNodes = savedNodes
          budget.remainingBytes = savedBytes
          break
        }
        guard
          let cleanedElement = sanitizeWireJSONValue(element, depth: depth + 1, budget: &budget)
        else {
          budget.remainingNodes = savedNodes
          budget.remainingBytes = savedBytes
          continue
        }
        sanitizedElements.append(cleanedElement)
      }
      return .array(sanitizedElements)
    case .object(let dictionary):
      guard depth < AgentParameterLimits.maxWireErrorDetailsDepth else { return nil }
      guard budget.consumeNode(bytes: 2) else { return nil }
      return .object(sanitizeWireDetails(dictionary, depth: depth, budget: &budget))
    }
  }
}
