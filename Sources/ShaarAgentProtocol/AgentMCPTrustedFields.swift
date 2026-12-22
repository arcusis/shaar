// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The fields of an answer that Shaar fills in itself. Only these reach the agent outside the marked
/// page content.
///
/// A name means the same in every answer. Addresses, titles, file names and paths are not listed,
/// because a page can choose them. Nor are the accounts of a profile, because they are private.
enum AgentMCPTrustedFields {
  private enum Kind {
    /// The name the user gave a profile.
    case label
    /// An id or a fixed word. Never a sentence.
    case code
    case number
    case flag
  }

  private static let labels = ["name", "profileName"]
  private static let codes = [
    "action", "appVersion", "channel", "currentState", "evidence", "format", "id", "inputMode",
    "performed", "permissionLevel", "profileId", "readyState", "ref", "state", "tabId", "windowId",
  ]
  private static let numbers = [
    "byteCount", "documentSequence", "elapsedMs", "maskedCrossOriginFrames",
    "maskedSensitiveFields", "minimumTrustedAutomationABIMinor", "protocolVersion",
    "receivedBytes", "refCount", "schemaVersion", "skippedCrossOriginFrames",
    "skippedExtensionFrames", "snapshotGeneration", "tabCount", "totalBytes",
  ]
  private static let flags = [
    "available", "captureBeyondViewport", "closed", "dangerous", "isActive", "isAgentOwned",
    "isLoading", "matched", "paused", "supportsTrustedAutomation", "trustedEngineInputAvailable",
  ]
  private static let kinds = Dictionary(
    uniqueKeysWithValues: labels.map { ($0, Kind.label) } + codes.map { ($0, .code) }
      + numbers.map { ($0, .number) } + flags.map { ($0, .flag) })

  /// Fields that hold further fields, or a list of them.
  private static let containers: Set<String> = [
    "downloads", "profiles", "summary", "tabs", "windows",
  ]

  static func select(from data: JSONValue?, isPinned: Bool = false) -> [String: JSONValue] {
    guard case .object(var fields) = data, !isHidden(fields) else { return [:] }
    if isPinned, let profiles = fields["profiles"] {
      fields["profiles"] = onlyThePinnedProfile(
        profiles, isScoped: fields["scopedToSelector"]?.boolValue == true)
    }
    return listed(fields)
  }

  /// The app looks up the pinned profile. An answer that does not say so could name other profiles.
  private static func onlyThePinnedProfile(_ profiles: JSONValue, isScoped: Bool) -> JSONValue {
    guard isScoped, let entries = profiles.arrayValue, entries.count <= 1 else { return .array([]) }
    return profiles
  }

  private static func listed(_ fields: [String: JSONValue]) -> [String: JSONValue] {
    var result: [String: JSONValue] = [:]
    for (name, value) in fields {
      result[name] = containers.contains(name) ? contents(of: value) : scalar(value, named: name)
    }
    return result
  }

  private static func contents(of value: JSONValue) -> JSONValue? {
    switch value {
    case .object(let fields): isHidden(fields) ? nil : .object(listed(fields))
    case .array(let entries): .array(entries.compactMap(contents))
    default: nil
    }
  }

  private static func scalar(_ value: JSONValue, named name: String) -> JSONValue? {
    switch (kinds[name], value) {
    case (.label, .string(let text)): .string(AgentUntrustedContent.sanitize(text).sanitized)
    case (.code, .string(let text)): isCode(text) ? value : nil
    case (.number, .int), (.flag, .bool): value
    default: nil
    }
  }

  private static func isCode(_ text: String) -> Bool {
    (1...128).contains(text.utf8.count)
      && text.utf8.allSatisfy { byte in
        let character = Character(Unicode.Scalar(byte))
        return character.isASCII && (character.isLetter || character.isNumber)
          || "@._-".contains(character)
      }
  }

  /// The app never sends these. If it ever does, they stop here.
  private static func isHidden(_ fields: [String: JSONValue]) -> Bool {
    fields["isPrivate"]?.boolValue == true || fields["agentEnabled"]?.boolValue == false
  }
}
