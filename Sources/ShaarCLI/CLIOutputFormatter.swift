// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol

/// Deterministic JSON output formatter for CLI stdout envelopes.
public enum CLIOutputFormatter {
  private struct SuccessEnvelope: Encodable {
    let ok: Bool
    let schemaVersion: Int
    let data: JSONValue
    let untrusted: JSONValue?

    enum CodingKeys: String, CodingKey {
      case ok
      case schemaVersion
      case data
      case untrusted
    }

    func encode(to encoder: Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encode(ok, forKey: .ok)
      try container.encode(schemaVersion, forKey: .schemaVersion)
      try container.encode(data, forKey: .data)
      if let untrusted {
        try container.encode(untrusted, forKey: .untrusted)
      }
    }
  }

  private struct ErrorEnvelope: Encodable {
    let ok: Bool
    let schemaVersion: Int
    let error: AgentRPCError
  }

  /// Formats an `AgentRPCResponse` as a UTF-8 JSON envelope suitable for CLI stdout.
  public static func formatResponse(_ response: AgentRPCResponse, pretty: Bool) throws -> Data {
    if response.ok {
      let envelope = SuccessEnvelope(
        ok: true,
        schemaVersion: response.schemaVersion,
        data: response.data ?? .object([:]),
        untrusted: response.untrusted)
      return try encode(envelope, pretty: pretty)
    }

    let rpcError =
      response.error
      ?? AgentRPCError(
        code: .internalError,
        message: "Server returned an unsuccessful response without error details.")
    return try formatError(rpcError, schemaVersion: response.schemaVersion, pretty: pretty)
  }

  /// Formats a structured error as a UTF-8 JSON error envelope suitable for CLI stdout.
  public static func formatError(
    _ error: AgentRPCError,
    schemaVersion: Int = AgentProtocolConstants.schemaVersion,
    pretty: Bool
  ) throws -> Data {
    let envelope = ErrorEnvelope(
      ok: false,
      schemaVersion: schemaVersion,
      error: normalizeErrorForOutput(error))
    return try encode(envelope, pretty: pretty)
  }

  private static let doNotRepeatHint = "Do not repeat this action without taking a new snapshot."

  /// Normalizes `.profileDisabled` and `.profileNotFound` errors to
  /// `AgentProfileSelectionError.profileUnavailableWireError` (`code: .profileNotFound`, fixed
  /// message/hint, `details: nil`), runs `sanitizedForWire()` on all other errors, and ensures
  /// `hint` contains the do-not-repeat warning whenever `details["performed"]` is `"partial"`
  /// or `"yes"`.
  internal static func normalizeErrorForOutput(_ error: AgentRPCError) -> AgentRPCError {
    if error.code == .profileDisabled || error.code == .profileNotFound {
      return AgentProfileSelectionError.profileUnavailableWireError
    }
    let sanitized = error.sanitizedForWire()
    guard let performed = sanitized.details?["performed"]?.stringValue,
      performed == "partial" || performed == "yes"
    else {
      return sanitized
    }
    let existingHint = sanitized.hint?.trimmingCharacters(in: .whitespacesAndNewlines)
    let updatedHint: String
    if let existingHint, !existingHint.isEmpty {
      updatedHint =
        existingHint.contains(doNotRepeatHint)
        ? existingHint
        : "\(existingHint) \(doNotRepeatHint)"
    } else {
      updatedHint = doNotRepeatHint
    }
    if updatedHint == sanitized.hint {
      return sanitized
    }
    return AgentRPCError(
      code: sanitized.code,
      message: sanitized.message,
      retryable: sanitized.retryable,
      hint: updatedHint,
      details: sanitized.details)
  }

  /// Formats a success payload directly as a UTF-8 JSON envelope.
  public static func formatSuccess(
    data: JSONValue,
    untrusted: JSONValue? = nil,
    schemaVersion: Int = AgentProtocolConstants.schemaVersion,
    pretty: Bool
  ) throws -> Data {
    let envelope = SuccessEnvelope(
      ok: true,
      schemaVersion: schemaVersion,
      data: data,
      untrusted: untrusted)
    return try encode(envelope, pretty: pretty)
  }

  private static func encode<T: Encodable>(_ value: T, pretty: Bool) throws -> Data {
    let encoder = JSONEncoder()
    var formatting: JSONEncoder.OutputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    if pretty {
      formatting.insert(.prettyPrinted)
    }
    encoder.outputFormatting = formatting
    return escapingTerminalControls(in: try encoder.encode(value))
  }

  /// Titles and texts come from pages. The encoder leaves some characters as they are that a terminal
  /// obeys or that turn the direction of a text. As `\uXXXX` they are only shown, and a program that
  /// reads the JSON gets the same value.
  private static func escapingTerminalControls(in json: Data) -> Data {
    var text = ""
    for scalar in String(decoding: json, as: UTF8.self).unicodeScalars {
      switch scalar.value {
      case 0x7F...0x9F, 0x061C, 0x200E...0x200F, 0x2028...0x202E, 0x2066...0x2069:
        text += String(format: "\\u%04x", scalar.value)
      default:
        text.unicodeScalars.append(scalar)
      }
    }
    return Data(text.utf8)
  }
}
