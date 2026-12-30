// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Typed identifiers for runtime feature switches.
/// Every case must have exactly one entry in `FeatureSwitches.registry`.
public enum FeatureSwitch: String, CaseIterable, Hashable, Sendable {
  case aggressiveTabFreeze = "aggressive_tab_freeze"

  /// Environment variable that overrides this switch for local development or verification.
  public var environmentVariable: String {
    "SHAAR_SWITCH_" + rawValue.uppercased()
  }
}

/// Metadata required for every entry in `FeatureSwitches.registry`.
public struct FeatureSwitchDefinition: Equatable, Sendable {
  public let id: FeatureSwitch
  public let key: String
  public let environmentVariable: String
  public let defaultValue: Bool
  public let owner: String
  public let removeBy: String
  public let summary: String

  public init(
    id: FeatureSwitch,
    defaultValue: Bool,
    owner: String,
    removeBy: String,
    summary: String,
    key: String? = nil,
    environmentVariable: String? = nil
  ) {
    self.id = id
    self.key = key ?? id.rawValue
    self.environmentVariable = environmentVariable ?? id.environmentVariable
    self.defaultValue = defaultValue
    self.owner = owner
    self.removeBy = removeBy
    self.summary = summary
  }
}

/// Invariant violations reported by `FeatureSwitches.validateRegistry(_:requireAllCases:)`.
public enum FeatureSwitchRegistryIssue: Equatable, Sendable {
  case missingSwitch(FeatureSwitch)
  case duplicateSwitch(FeatureSwitch)
  case invalidKey(FeatureSwitch, String)
  case invalidEnvironmentVariable(FeatureSwitch, String)
  case invalidOwner(FeatureSwitch, String)
  case invalidRemovalDate(FeatureSwitch, String)
  case emptySummary(FeatureSwitch)
}

/// Single registry and fast evaluator for off-by-default feature switches.
///
/// Process environment overrides (`SHAAR_SWITCH_<KEY>`) are parsed once at startup so checking a
/// disabled switch in production does no I/O, no `UserDefaults` lookup, and no allocation.
/// Tests can isolate overrides per task via `withOverrides(_:operation:)` or inject an explicit
/// environment dictionary via `isEnabled(_:environment:overrides:)`.
public enum FeatureSwitches {
  /// Single canonical list of every feature switch, its default, team/area owner, and ISO removal
  /// date (`YYYY-MM-DD`).
  public static let registry: [FeatureSwitchDefinition] = [
    FeatureSwitchDefinition(
      id: .aggressiveTabFreeze,
      defaultValue: false,
      owner: "browser-core",
      removeBy: "2027-03-31",
      summary: "Shortens background tab freeze timeout from 5 minutes to 60 seconds."
    )
  ]

  private static let definitionsByID: [FeatureSwitch: FeatureSwitchDefinition] = Dictionary(
    uniqueKeysWithValues: registry.map { ($0.id, $0) }
  )

  private static let processOverrides: [FeatureSwitch: Bool] = parseEnvironment(
    ProcessInfo.processInfo.environment)

  @TaskLocal private static var taskOverrides: [FeatureSwitch: Bool]?

  public static func definition(for feature: FeatureSwitch) -> FeatureSwitchDefinition? {
    definitionsByID[feature]
  }

  public static func defaultValue(for feature: FeatureSwitch) -> Bool {
    definitionsByID[feature]!.defaultValue
  }

  /// Evaluates a switch using task-local test overrides, then process startup environment
  /// overrides, then the registry default.
  public static func isEnabled(_ feature: FeatureSwitch) -> Bool {
    resolve(feature, processOverrides: processOverrides, taskOverrides: taskOverrides)
  }

  /// Pure evaluation against an explicit environment dictionary and optional override map.
  public static func isEnabled(
    _ feature: FeatureSwitch,
    environment: [String: String],
    overrides: [FeatureSwitch: Bool] = [:]
  ) -> Bool {
    resolve(
      feature,
      processOverrides: parseEnvironment(environment),
      taskOverrides: overrides.isEmpty ? nil : overrides
    )
  }

  /// Runs `operation` with task-local switch overrides that do not leak across parallel tasks.
  public static func withOverrides<R>(
    _ overrides: [FeatureSwitch: Bool],
    operation: () throws -> R
  ) rethrows -> R {
    try $taskOverrides.withValue(mergedTaskOverrides(overrides), operation: operation)
  }

  /// Runs an async `operation` with task-local switch overrides isolated to the current task.
  public nonisolated(nonsending) static func withOverrides<R>(
    _ overrides: [FeatureSwitch: Bool],
    operation: () async throws -> R
  ) async rethrows -> R {
    try await $taskOverrides.withValue(mergedTaskOverrides(overrides), operation: operation)
  }

  /// Parses an environment override string into a boolean, returning `nil` for unrecognized input.
  public static func parseOverrideValue(_ raw: String) -> Bool? {
    switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "1", "true", "yes", "on":
      true
    case "0", "false", "no", "off":
      false
    default:
      nil
    }
  }

  /// Validates that `value` is a real Gregorian calendar date formatted strictly as `YYYY-MM-DD`.
  public static func isValidRemovalDate(_ value: String) -> Bool {
    guard value.utf8.count == 10 else { return false }
    let parts = value.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.count == 3,
      parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
      parts.allSatisfy({ $0.allSatisfy(\.isASCIIDigit) }),
      let year = Int(parts[0]),
      let month = Int(parts[1]),
      let day = Int(parts[2])
    else { return false }

    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    let components = DateComponents(
      calendar: calendar, timeZone: .gmt, year: year, month: month, day: day)
    let date = calendar.date(from: components)!
    let resolved = calendar.dateComponents([.year, .month, .day], from: date)
    return resolved.year == year && resolved.month == month && resolved.day == day
  }

  /// Validates registry invariants: unique switch entries, complete enum coverage, lowercase
  /// snake_case keys, team/area owners, valid ISO removal dates, and non-empty summaries.
  public static func validateRegistry(
    _ definitions: [FeatureSwitchDefinition] = registry,
    requireAllCases: Bool = true
  ) -> [FeatureSwitchRegistryIssue] {
    var issues: [FeatureSwitchRegistryIssue] = []
    var seen: Set<FeatureSwitch> = []

    for definition in definitions {
      if !seen.insert(definition.id).inserted {
        issues.append(.duplicateSwitch(definition.id))
      }
      if !isValidKey(definition.key) {
        issues.append(.invalidKey(definition.id, definition.key))
      }
      if !isValidEnvironmentVariable(definition.environmentVariable) {
        issues.append(.invalidEnvironmentVariable(definition.id, definition.environmentVariable))
      }
      if !isValidOwner(definition.owner) {
        issues.append(.invalidOwner(definition.id, definition.owner))
      }
      if !isValidRemovalDate(definition.removeBy) {
        issues.append(.invalidRemovalDate(definition.id, definition.removeBy))
      }
      if definition.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        issues.append(.emptySummary(definition.id))
      }
    }

    if requireAllCases {
      for feature in FeatureSwitch.allCases where !seen.contains(feature) {
        issues.append(.missingSwitch(feature))
      }
    }

    return issues
  }

  private static func resolve(
    _ feature: FeatureSwitch,
    processOverrides: [FeatureSwitch: Bool],
    taskOverrides: [FeatureSwitch: Bool]?
  ) -> Bool {
    if let taskOverride = taskOverrides?[feature] {
      return taskOverride
    }
    if !processOverrides.isEmpty, let envOverride = processOverrides[feature] {
      return envOverride
    }
    return defaultValue(for: feature)
  }

  private static func mergedTaskOverrides(_ overrides: [FeatureSwitch: Bool])
    -> [FeatureSwitch: Bool]
  {
    (taskOverrides ?? [:]).merging(overrides) { _, new in new }
  }

  private static func parseEnvironment(_ environment: [String: String]) -> [FeatureSwitch: Bool] {
    var parsed: [FeatureSwitch: Bool] = [:]
    for feature in FeatureSwitch.allCases {
      if let raw = environment[feature.environmentVariable],
        let value = parseOverrideValue(raw)
      {
        parsed[feature] = value
      }
    }
    return parsed
  }

  private static func isValidKey(_ value: String) -> Bool {
    guard let first = value.first, let last = value.last,
      first.isASCIILowercase, last.isASCIILowercase || last.isASCIIDigit,
      !value.contains("__")
    else { return false }
    return value.allSatisfy { $0.isASCIILowercase || $0.isASCIIDigit || $0 == "_" }
  }

  private static func isValidEnvironmentVariable(_ value: String) -> Bool {
    let prefix = "SHAAR_SWITCH_"
    guard value.hasPrefix(prefix) else { return false }
    let suffix = value.dropFirst(prefix.count)
    guard let first = suffix.first, let last = suffix.last,
      first.isASCIIUppercase, last.isASCIIUppercase || last.isASCIIDigit,
      !suffix.contains("__")
    else { return false }
    return suffix.allSatisfy { $0.isASCIIUppercase || $0.isASCIIDigit || $0 == "_" }
  }

  private static func isValidOwner(_ value: String) -> Bool {
    guard let first = value.first, let last = value.last,
      first.isASCIILowercase, last.isASCIILowercase || last.isASCIIDigit,
      !value.contains("--")
    else { return false }
    return value.allSatisfy { $0.isASCIILowercase || $0.isASCIIDigit || $0 == "-" }
  }
}

extension Character {
  fileprivate var isASCIIDigit: Bool {
    asciiValue.map { (48...57).contains($0) } ?? false
  }

  fileprivate var isASCIILowercase: Bool {
    asciiValue.map { (97...122).contains($0) } ?? false
  }

  fileprivate var isASCIIUppercase: Bool {
    asciiValue.map { (65...90).contains($0) } ?? false
  }
}
