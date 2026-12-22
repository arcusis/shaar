// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Duration parsing helpers for `--timeout` and `SHAAR_TIMEOUT` (`1500ms`, `5s`, `2m`).
public enum CLIDurationParser {
  /// Maximum accepted timeout duration (5 minutes = 300,000 ms), matching protocol
  /// `AgentParameterLimits.maxTimeoutMs`.
  public static let maxDurationMilliseconds: Int64 = 300_000

  /// Parses a positive duration string with `ms`, `s`, or `m` suffix.
  public static func parse(_ raw: String) throws -> Duration {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Duration value must not be empty.",
        hint: "Use a positive duration such as 500ms, 5s, or 2m.")
    }

    let unitMultiplierMilliseconds: Double
    let numberSubstring: Substring
    if trimmed.hasSuffix("ms") {
      unitMultiplierMilliseconds = 1
      numberSubstring = trimmed.dropLast(2)
    } else if trimmed.hasSuffix("s") {
      unitMultiplierMilliseconds = 1_000
      numberSubstring = trimmed.dropLast(1)
    } else if trimmed.hasSuffix("m") {
      unitMultiplierMilliseconds = 60_000
      numberSubstring = trimmed.dropLast(1)
    } else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Invalid duration '\(raw)'.",
        hint: "Specify a unit suffix: ms, s, or m (for example, 1500ms, 5s, or 2m).")
    }

    let numberString = String(numberSubstring)
    guard isStrictDecimalNumber(numberString),
      let scalar = Double(numberString),
      scalar.isFinite,
      scalar > 0
    else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Duration '\(raw)' must be a positive decimal number.",
        hint: "Use a positive duration such as 1500ms, 5s, or 2m.")
    }

    let totalMilliseconds = scalar * unitMultiplierMilliseconds
    guard totalMilliseconds.isFinite,
      totalMilliseconds >= 1,
      totalMilliseconds <= Double(maxDurationMilliseconds)
    else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Duration '\(raw)' is out of supported range (1ms to 5m).")
    }

    let roundedMilliseconds = Int64(totalMilliseconds.rounded())
    guard roundedMilliseconds >= 1, roundedMilliseconds <= maxDurationMilliseconds else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Duration '\(raw)' is out of supported range (1ms to 5m).")
    }
    return .milliseconds(roundedMilliseconds)
  }

  /// Accepts strictly decimal ASCII digits with an optional single fractional part (`^[0-9]+(\.[0-9]+)?$`).
  private static func isStrictDecimalNumber(_ value: String) -> Bool {
    let bytes = Array(value.utf8)
    guard !bytes.isEmpty else { return false }
    if bytes.first == 0x2E || bytes.last == 0x2E {
      return false
    }
    var seenDot = false
    for byte in bytes {
      if byte == 0x2E {
        if seenDot { return false }
        seenDot = true
      } else if byte < 0x30 || byte > 0x39 {
        return false
      }
    }
    return true
  }

  /// Converts a `Duration` to positive whole milliseconds (clamping sub-millisecond values to 1ms).
  public static func milliseconds(of duration: Duration) -> Int64 {
    let components = duration.components
    let secondsPart = components.seconds.multipliedReportingOverflow(by: 1_000)
    if secondsPart.overflow {
      return maxDurationMilliseconds
    }
    let millisFromAtto = components.attoseconds / 1_000_000_000_000_000
    let sum = secondsPart.partialValue.addingReportingOverflow(millisFromAtto)
    if sum.overflow {
      return maxDurationMilliseconds
    }
    return max(1, min(maxDurationMilliseconds, sum.partialValue))
  }
}
