// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The fields of an answer that Shaar fills in itself. Only these reach the agent outside the marked
/// page content.
///
/// A name means the same in every answer. Addresses, titles, file names and paths are not listed,
/// because a page can choose them. `name` and `profileName` are the names the user gave a profile.
enum AgentMCPTrustedFields {
  private enum Kind {
    case text
    case number
    case flag
  }

  private static let texts = [
    "action", "appVersion", "channel", "currentState", "email", "evidence", "format", "id",
    "inputMode", "name", "performed", "permissionLevel", "profileId", "profileName", "provider",
    "readyState", "ref", "state", "tabId", "windowId",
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
    uniqueKeysWithValues: texts.map { ($0, Kind.text) } + numbers.map { ($0, .number) }
      + flags.map { ($0, .flag) })

  /// Fields that hold further fields, or a list of them.
  private static let containers: Set<String> = [
    "accounts", "downloads", "profiles", "summary", "tabs", "windows",
  ]

  static func select(from data: JSONValue?, isPinned: Bool) -> [String: JSONValue] {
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
    case (.text, .string(let text)): .string(AgentUntrustedContent.sanitize(text).sanitized)
    case (.number, .int), (.flag, .bool): value
    default: nil
    }
  }

  /// The app never sends these. If it ever does, they stop here.
  private static func isHidden(_ fields: [String: JSONValue]) -> Bool {
    fields["isPrivate"]?.boolValue == true || fields["agentEnabled"]?.boolValue == false
  }
}
