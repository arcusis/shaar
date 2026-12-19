// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import Darwin
  import Foundation
  import Observation
  import ShaarAgentProtocol
  import SwiftUI

  /// Locale-independent accessibility identifiers for the AI agent activity log.
  public enum AgentActivityAccessibilityID {
    public static let root = "settings.agentControl.activity"
    public static let filterProfile = "settings.agentControl.activity.filterProfile"
    public static let filterAgent = "settings.agentControl.activity.filterAgent"
    public static let filterOutcome = "settings.agentControl.activity.filterOutcome"
    public static let search = "settings.agentControl.activity.search"
    public static let clear = "settings.agentControl.activity.clear"

    public static func row(_ id: UUID) -> String {
      "settings.agentControl.activity.row.\(id.uuidString)"
    }
  }

  /// Settings-table localization lookups for the AI agent activity viewer.
  public enum AgentActivityStrings {
    public static var title: String { SettingsL10n.string("AI Agent Activity") }
    public static var activity: String { SettingsL10n.string("Activity") }
    public static var profile: String { SettingsL10n.string("Profile") }
    public static var allProfiles: String { SettingsL10n.string("All profiles") }
    public static var agent: String { SettingsL10n.string("Agent") }
    public static var allAgents: String { SettingsL10n.string("All agents") }
    public static var outcome: String { SettingsL10n.string("Outcome") }
    public static var allOutcomes: String { SettingsL10n.string("All outcomes") }
    public static var searchActivity: String { SettingsL10n.string("Search activity") }
    public static var clear: String { SettingsL10n.string("Clear") }
    public static var clearActivityLog: String { SettingsL10n.string("Clear activity") }
    public static var clearConfirmationMessage: String {
      SettingsL10n.string("Remove all recorded AI agent activity entries from this device?")
    }
    public static var cancel: String { SettingsL10n.string("Cancel") }
    public static var outcomeAllowed: String { SettingsL10n.string("Allowed") }
    public static var outcomeDenied: String { SettingsL10n.string("Denied") }
    public static var outcomeBlocked: String { SettingsL10n.string("Blocked") }
    public static var outcomeError: String { SettingsL10n.string("Error") }
    public static var outcomeStopped: String { SettingsL10n.string("Stopped") }
    public static var outcomePaused: String { SettingsL10n.string("Paused") }
    public static var outcomeRevoked: String { SettingsL10n.string("Revoked") }
    public static var noActivityTitle: String { SettingsL10n.string("No activity yet") }
    public static var noActivityDescription: String {
      SettingsL10n.string(
        "Actions taken by connected AI agents will appear here, showing only hostnames without query strings or form values."
      )
    }
    public static var noMatchesTitle: String { SettingsL10n.string("No matching activity") }
    public static var noMatchesDescription: String {
      SettingsL10n.string("Try clearing your search or changing the active filters.")
    }
    public static var resetFilters: String { SettingsL10n.string("Reset filters") }
    public static var showMore: String { SettingsL10n.string("Show more") }

    public static func showingCount(shown: Int, total: Int) -> String {
      SettingsL10n.format("Showing %d of %d", .integer(shown), .integer(total))
    }
  }

  /// Outcome classification for a single local AI agent activity entry.
  public enum AgentActivityEntryOutcome: String, CaseIterable, Codable, Hashable, Sendable,
    Identifiable
  {
    case allowed
    case denied
    case blocked
    case error
    case stopped
    case paused
    case revoked

    public var id: String { rawValue }

    public var localizedTitle: String {
      switch self {
      case .allowed: AgentActivityStrings.outcomeAllowed
      case .denied: AgentActivityStrings.outcomeDenied
      case .blocked: AgentActivityStrings.outcomeBlocked
      case .error: AgentActivityStrings.outcomeError
      case .stopped: AgentActivityStrings.outcomeStopped
      case .paused: AgentActivityStrings.outcomePaused
      case .revoked: AgentActivityStrings.outcomeRevoked
      }
    }

    public var symbolName: String {
      switch self {
      case .allowed: "checkmark.circle.fill"
      case .denied: "hand.raised.fill"
      case .blocked: "nosign"
      case .error: "exclamationmark.triangle.fill"
      case .stopped: "stop.circle.fill"
      case .paused: "pause.circle.fill"
      case .revoked: "xmark.shield.fill"
      }
    }

    public var tintColor: Color {
      switch self {
      case .allowed: .green
      case .denied: .orange
      case .blocked: .red
      case .error: .red
      case .stopped: .secondary
      case .paused: .orange
      case .revoked: .red
      }
    }
  }

  /// Redaction-safe formatting helpers for activity hostnames, error codes, durations, and dates.
  public enum AgentActivityFormatting {
    private static let maxHostLength = 253
    private static let maxLabelLength = 63
    private static let maxErrorCodeLength = 64

    @MainActor
    private static var relativeFormatters: [String: RelativeDateTimeFormatter] = [:]
    @MainActor
    private static var absoluteFormatters: [String: DateFormatter] = [:]

    /// Extracts only a validated bare hostname or IPv6 literal from an http(s) URL or host string.
    public static func sanitizedOriginHost(_ raw: String?) -> String? {
      guard let raw else { return nil }
      let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return nil }

      // Bare IPv6 literal (e.g. "::1" or "2001:db8::1").
      if isValidIPv6(trimmed) {
        return trimmed.lowercased()
      }

      let candidateForURL: String
      if let schemePrefix = leadingSchemeWithAuthority(in: trimmed) {
        guard schemePrefix == "http" || schemePrefix == "https" else {
          return nil
        }
        candidateForURL = trimmed
      } else if hasDisallowedLeadingScheme(in: trimmed) {
        return nil
      } else {
        candidateForURL = "https://\(trimmed)"
      }

      // Reject invisible/control characters (including Braille Pattern Blank U+2800 and Bidi Cf)
      // in the authority portion before punycode/URL parsing.
      guard !authorityContainsForbiddenScalars(candidateForURL) else {
        return nil
      }

      guard let components = URLComponents(string: candidateForURL),
        let encodedHost = components.encodedHost,
        !encodedHost.isEmpty
      else {
        return nil
      }

      return validatedHost(encodedHost)
    }

    /// Matches a leading RFC 3986 scheme followed immediately by `://`.
    private static func leadingSchemeWithAuthority(in value: String) -> String? {
      guard let delimiter = value.range(of: "://") else { return nil }
      let prefix = value[..<delimiter.lowerBound]
      guard isValidSchemeName(prefix) else { return nil }
      return prefix.lowercased()
    }

    /// Rejects explicit non-http(s) schemes without `://` such as `javascript:alert(1)`,
    /// `data:text/html,...`, or `about:blank`, while still allowing `example.test:8443` and
    /// `localhost:8080`.
    private static func hasDisallowedLeadingScheme(in value: String) -> Bool {
      if value.hasPrefix("[") {
        return false
      }
      let firstDelimiter = value.firstIndex {
        $0 == ":" || $0 == "/" || $0 == "?" || $0 == "#" || $0 == "@"
      }
      guard let colonIndex = firstDelimiter, value[colonIndex] == ":" else {
        return false
      }
      let prefix = value[..<colonIndex]
      guard isValidSchemeName(prefix) else {
        return true
      }

      let afterColon = value[value.index(after: colonIndex)...]
      let portEnd =
        afterColon.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? afterColon.endIndex
      let portSlice = afterColon[..<portEnd]
      let isNumericPort =
        !portSlice.isEmpty && portSlice.count <= 5
        && portSlice.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
        && (Int(portSlice).map { $0 >= 0 && $0 <= 65_535 } ?? false)
      let looksLikeHostWithPort =
        isNumericPort && (prefix.contains(".") || prefix.lowercased() == "localhost")
      return !looksLikeHostWithPort
    }

    private static func isValidSchemeName(_ prefix: Substring) -> Bool {
      guard let first = prefix.utf8.first, isASCIIAlpha(first) else { return false }
      return prefix.utf8.allSatisfy { byte in
        isASCIIAlpha(byte) || (byte >= 0x30 && byte <= 0x39)
          || byte == 0x2B || byte == 0x2D || byte == 0x2E
      }
    }

    private static func authorityContainsForbiddenScalars(_ urlString: String) -> Bool {
      guard let schemeRange = urlString.range(of: "://") else { return true }
      let afterScheme = urlString[schemeRange.upperBound...]
      let authorityEnd =
        afterScheme.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? afterScheme.endIndex
      let authority = afterScheme[..<authorityEnd]
      for scalar in authority.unicodeScalars {
        if scalar.value == 0x2800
          || scalar.properties.generalCategory == .format
          || CharacterSet.controlCharacters.contains(scalar)
          || CharacterSet.whitespacesAndNewlines.contains(scalar)
        {
          return true
        }
      }
      return false
    }

    private static func validatedHost(_ candidate: String) -> String? {
      var normalized = candidate.lowercased()
      if normalized.hasPrefix("[") && normalized.hasSuffix("]") {
        normalized = String(normalized.dropFirst().dropLast())
      }

      if normalized.contains(":") {
        return isValidIPv6(normalized) ? normalized : nil
      }

      if normalized.hasSuffix(".") {
        normalized.removeLast()
      }

      guard !normalized.isEmpty, normalized.utf8.count <= maxHostLength else {
        return nil
      }

      let labels = normalized.split(separator: ".", omittingEmptySubsequences: false)
      guard !labels.isEmpty else { return nil }

      for label in labels {
        let utf8 = label.utf8
        guard !utf8.isEmpty, utf8.count <= maxLabelLength else { return nil }
        guard utf8.first != 0x2D, utf8.last != 0x2D else { return nil }
        guard utf8.allSatisfy({ isHostnameLabelByte($0) }) else { return nil }
      }

      return normalized
    }

    private static func isValidIPv6(_ candidate: String) -> Bool {
      guard !candidate.isEmpty,
        candidate.utf8.allSatisfy({ byte in
          (byte >= 0x30 && byte <= 0x39)
            || (byte >= 0x41 && byte <= 0x46)
            || (byte >= 0x61 && byte <= 0x66)
            || byte == 0x3A
            || byte == 0x2E
        })
      else {
        return false
      }
      var address = in6_addr()
      return candidate.withCString { inet_pton(AF_INET6, $0, &address) == 1 }
    }

    private static func isASCIIAlpha(_ byte: UInt8) -> Bool {
      (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
    }

    private static func isHostnameLabelByte(_ byte: UInt8) -> Bool {
      (byte >= 0x61 && byte <= 0x7A) || (byte >= 0x30 && byte <= 0x39) || byte == 0x2D
    }

    /// Validates an opaque error code, stripping trailing queries/lines and allowing only
    /// `[A-Za-z0-9._:-]` up to 64 characters.
    public static func sanitizedErrorCode(_ raw: String?) -> String? {
      guard let raw else { return nil }
      var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      if let cutIndex = cleaned.firstIndex(where: {
        $0 == "?" || $0 == "#" || $0 == "\r" || $0 == "\n"
      }) {
        cleaned = String(cleaned[..<cutIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
      }
      guard !cleaned.isEmpty else { return nil }

      for scalar in cleaned.unicodeScalars {
        if scalar.properties.generalCategory == .format
          || CharacterSet.controlCharacters.contains(scalar)
          || CharacterSet.newlines.contains(scalar)
        {
          return nil
        }
        guard isAllowedErrorCodeScalar(scalar) else { return nil }
      }

      return String(cleaned.prefix(maxErrorCodeLength))
    }

    private static func isAllowedErrorCodeScalar(_ scalar: UnicodeScalar) -> Bool {
      let value = scalar.value
      return (value >= 0x30 && value <= 0x39)
        || (value >= 0x41 && value <= 0x5A)
        || (value >= 0x61 && value <= 0x7A)
        || value == 0x2E
        || value == 0x5F
        || value == 0x3A
        || value == 0x2D
    }

    /// Sanitizes untrusted display strings (action names, agent IDs, display names, profile names)
    /// by stripping ANSI escapes, BiDi controls, zero-width fillers, and collapsing whitespace.
    public static func sanitizedText(
      _ raw: String,
      maxUTF8Bytes: Int = AgentStringSanitizer.defaultLabelMaxUTF8Bytes
    ) -> String {
      AgentStringSanitizer.sanitize(
        raw,
        preserveNewlinesAndTabs: false,
        stripZeroWidth: true,
        collapseWhitespace: true,
        maxUTF8Bytes: maxUTF8Bytes)
    }

    /// Formats a non-negative millisecond duration using the localized `"%d ms"` format string.
    public static func durationText(_ durationMs: Int?) -> String? {
      guard let durationMs, durationMs >= 0 else { return nil }
      return SettingsL10n.format("%d ms", .integer(durationMs))
    }

    /// Formats a timestamp relative to `referenceDate` for recent entries, or abbreviated date/time.
    @MainActor
    public static func timestampText(
      _ date: Date,
      relativeTo referenceDate: Date = Date(),
      locale: Locale = .current
    ) -> String {
      let key = locale.identifier
      let interval = abs(referenceDate.timeIntervalSince(date))
      if interval < 86_400 {
        let formatter: RelativeDateTimeFormatter
        if let cached = relativeFormatters[key] {
          formatter = cached
        } else {
          let created = RelativeDateTimeFormatter()
          created.locale = locale
          created.unitsStyle = .abbreviated
          relativeFormatters[key] = created
          formatter = created
        }
        return formatter.localizedString(for: date, relativeTo: referenceDate)
      }

      let formatter: DateFormatter
      if let cached = absoluteFormatters[key] {
        formatter = cached
      } else {
        let created = DateFormatter()
        created.locale = locale
        created.dateStyle = .medium
        created.timeStyle = .short
        absoluteFormatters[key] = created
        formatter = created
      }
      return formatter.string(from: date)
    }
  }

  /// Self-contained display entry mirroring `AgentActivityRecord`.
  public struct AgentActivityEntry: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let agentID: String
    public let agentDisplayName: String
    public let profileID: UUID?
    public let profileName: String?
    public let action: String
    public let originHost: String?
    public let outcome: AgentActivityEntryOutcome
    public let errorCode: String?
    public let durationMs: Int?

    public init(
      id: UUID = UUID(),
      timestamp: Date,
      agentID: String,
      agentDisplayName: String,
      profileID: UUID? = nil,
      profileName: String? = nil,
      action: String,
      originHost: String? = nil,
      outcome: AgentActivityEntryOutcome,
      errorCode: String? = nil,
      durationMs: Int? = nil
    ) {
      let sanitizedAgentID = AgentActivityFormatting.sanitizedText(agentID)
      let sanitizedAgentName = AgentActivityFormatting.sanitizedText(agentDisplayName)
      let sanitizedProfileName =
        profileName
        .map { AgentActivityFormatting.sanitizedText($0) }
        .flatMap { $0.isEmpty ? nil : $0 }
      let sanitizedAction = AgentActivityFormatting.sanitizedText(action)
      self.id = id
      self.timestamp = timestamp
      self.agentID = sanitizedAgentID
      self.agentDisplayName = sanitizedAgentName.isEmpty ? sanitizedAgentID : sanitizedAgentName
      self.profileID = profileID
      self.profileName = sanitizedProfileName
      self.action = sanitizedAction
      self.originHost = AgentActivityFormatting.sanitizedOriginHost(originHost)
      self.outcome = outcome
      self.errorCode = AgentActivityFormatting.sanitizedErrorCode(errorCode)
      self.durationMs = durationMs
    }

    /// Adapts protocol records into display entries without coupling this view to transport types.
    public static func mapRecords<Record>(
      _ records: [Record],
      adapter: (Record) -> AgentActivityEntry
    ) -> [AgentActivityEntry] {
      records.map(adapter)
    }
  }

  /// Profile filter choice derived from recorded activity entries.
  public struct AgentActivityProfileOption: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let name: String

    public init(id: UUID, name: String) {
      self.id = id
      self.name = name
    }
  }

  /// Agent filter choice derived from recorded activity entries.
  public struct AgentActivityAgentOption: Identifiable, Hashable, Sendable {
    public let id: String
    public let displayName: String

    public init(id: String, displayName: String) {
      self.id = id
      self.displayName = displayName
    }
  }

  /// Distinguishes an empty activity log from active filters that match no entries.
  public enum AgentActivityEmptyState: Equatable, Sendable {
    case none
    case noActivity
    case noMatches
  }

  /// View model managing local AI agent activity filtering, sorting, pagination, and clearing.
  @MainActor
  @Observable
  public final class AgentActivityViewModel {
    public static let defaultPageSize = 200

    public var entries: [AgentActivityEntry] {
      didSet {
        reconcileSelections()
      }
    }

    public var selectedProfileID: UUID? {
      didSet {
        if selectedProfileID != oldValue {
          visibleLimit = pageSize
        }
      }
    }

    public var selectedAgentID: String? {
      didSet {
        if selectedAgentID != oldValue {
          visibleLimit = pageSize
        }
      }
    }

    public var selectedOutcome: AgentActivityEntryOutcome? {
      didSet {
        if selectedOutcome != oldValue {
          visibleLimit = pageSize
        }
      }
    }

    public var searchText: String {
      didSet {
        if searchText != oldValue {
          visibleLimit = pageSize
        }
      }
    }

    public let pageSize: Int
    public private(set) var visibleLimit: Int

    private var isClearing = false
    private let onClear: (@MainActor () -> Void)?

    public init(
      entries: [AgentActivityEntry] = [],
      pageSize: Int = AgentActivityViewModel.defaultPageSize,
      onClear: (@MainActor () -> Void)? = nil
    ) {
      let resolvedPageSize = max(1, pageSize)
      self.entries = entries
      self.selectedProfileID = nil
      self.selectedAgentID = nil
      self.selectedOutcome = nil
      self.searchText = ""
      self.pageSize = resolvedPageSize
      self.visibleLimit = resolvedPageSize
      self.onClear = onClear
    }

    /// All entries matching the current filter state, sorted newest first.
    public var allFilteredEntries: [AgentActivityEntry] {
      let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
      return
        entries
        .filter { entry in
          if let selectedProfileID, entry.profileID != selectedProfileID {
            return false
          }
          if let selectedAgentID, entry.agentID != selectedAgentID {
            return false
          }
          if let selectedOutcome, entry.outcome != selectedOutcome {
            return false
          }
          if !query.isEmpty {
            return matchesSearch(entry, query: query)
          }
          return true
        }
        .sorted { lhs, rhs in
          if lhs.timestamp != rhs.timestamp {
            return lhs.timestamp > rhs.timestamp
          }
          return lhs.id.uuidString > rhs.id.uuidString
        }
    }

    /// Filtered entries newest first, capped at `visibleLimit` for pagination.
    public var filteredEntries: [AgentActivityEntry] {
      Array(allFilteredEntries.prefix(visibleLimit))
    }

    public var totalFilteredCount: Int {
      allFilteredEntries.count
    }

    public var hasMoreEntries: Bool {
      allFilteredEntries.count > visibleLimit
    }

    public var hasActiveFilters: Bool {
      selectedProfileID != nil
        || selectedAgentID != nil
        || selectedOutcome != nil
        || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var emptyState: AgentActivityEmptyState {
      if entries.isEmpty {
        return .noActivity
      }
      if allFilteredEntries.isEmpty {
        return .noMatches
      }
      return .none
    }

    /// Distinct profiles present in `entries`, using the newest timestamp's non-empty display name.
    public var availableProfiles: [AgentActivityProfileOption] {
      var newest: [UUID: (timestamp: Date, name: String, hasCustomName: Bool)] = [:]
      for entry in entries {
        guard let profileID = entry.profileID else { continue }
        let trimmedName = entry.profileName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasCustomName = !trimmedName.isEmpty
        let candidate = hasCustomName ? trimmedName : profileID.uuidString

        if let existing = newest[profileID] {
          let shouldReplace: Bool
          if hasCustomName != existing.hasCustomName {
            shouldReplace = hasCustomName
          } else {
            shouldReplace = entry.timestamp > existing.timestamp
          }
          if shouldReplace {
            newest[profileID] = (entry.timestamp, candidate, hasCustomName)
          }
        } else {
          newest[profileID] = (entry.timestamp, candidate, hasCustomName)
        }
      }

      return
        newest
        .map { AgentActivityProfileOption(id: $0.key, name: $0.value.name) }
        .sorted { lhs, rhs in
          let comparison = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
          if comparison != .orderedSame {
            return comparison == .orderedAscending
          }
          return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    /// Distinct agents present in `entries`, skipping empty IDs and picking the newest timestamp's
    /// display name per ID.
    public var availableAgents: [AgentActivityAgentOption] {
      var newest: [String: (timestamp: Date, displayName: String, hasCustomName: Bool)] = [:]
      for entry in entries {
        guard !entry.agentID.isEmpty else { continue }
        let trimmedName = entry.agentDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasCustomName = !trimmedName.isEmpty
        let candidate = hasCustomName ? trimmedName : entry.agentID

        if let existing = newest[entry.agentID] {
          let shouldReplace: Bool
          if hasCustomName != existing.hasCustomName {
            shouldReplace = hasCustomName
          } else {
            shouldReplace = entry.timestamp > existing.timestamp
          }
          if shouldReplace {
            newest[entry.agentID] = (entry.timestamp, candidate, hasCustomName)
          }
        } else {
          newest[entry.agentID] = (entry.timestamp, candidate, hasCustomName)
        }
      }

      return
        newest
        .map { AgentActivityAgentOption(id: $0.key, displayName: $0.value.displayName) }
        .sorted { lhs, rhs in
          let comparison = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
          if comparison != .orderedSame {
            return comparison == .orderedAscending
          }
          return lhs.id < rhs.id
        }
    }

    public func showMore() {
      let (sum, overflow) = visibleLimit.addingReportingOverflow(pageSize)
      visibleLimit = overflow ? Int.max : sum
    }

    public func resetPagination() {
      visibleLimit = pageSize
    }

    public func resetFilters() {
      selectedProfileID = nil
      selectedAgentID = nil
      selectedOutcome = nil
      searchText = ""
      visibleLimit = pageSize
    }

    public func replaceEntries(_ newEntries: [AgentActivityEntry]) {
      entries = newEntries
    }

    public func replaceRecords<Record>(
      _ records: [Record],
      adapter: (Record) -> AgentActivityEntry
    ) {
      entries = AgentActivityEntry.mapRecords(records, adapter: adapter)
    }

    public func clear() {
      guard !isClearing else { return }
      isClearing = true
      defer { isClearing = false }
      entries = []
      visibleLimit = pageSize
      onClear?()
    }

    private func reconcileSelections() {
      if let selectedProfileID,
        !availableProfiles.contains(where: { $0.id == selectedProfileID })
      {
        self.selectedProfileID = nil
      }
      if let selectedAgentID,
        !availableAgents.contains(where: { $0.id == selectedAgentID })
      {
        self.selectedAgentID = nil
      }
    }

    private func matchesSearch(_ entry: AgentActivityEntry, query: String) -> Bool {
      if entry.action.localizedCaseInsensitiveContains(query) { return true }
      if entry.agentDisplayName.localizedCaseInsensitiveContains(query) { return true }
      if entry.agentID.localizedCaseInsensitiveContains(query) { return true }
      if let profileName = entry.profileName,
        profileName.localizedCaseInsensitiveContains(query)
      {
        return true
      }
      if let originHost = entry.originHost,
        originHost.localizedCaseInsensitiveContains(query)
      {
        return true
      }
      if let errorCode = entry.errorCode,
        errorCode.localizedCaseInsensitiveContains(query)
      {
        return true
      }
      if entry.outcome.rawValue.localizedCaseInsensitiveContains(query) { return true }
      if entry.outcome.localizedTitle.localizedCaseInsensitiveContains(query) { return true }
      return false
    }
  }

  /// Local AI agent activity list viewer with filtering, redaction-safe host display, and clear
  /// confirmation.
  public struct SettingsAIAgentsActivityView: View {
    @Bindable private var model: AgentActivityViewModel
    @State private var isClearConfirmationPresented = false

    public init(model: AgentActivityViewModel) {
      self.model = model
    }

    public var body: some View {
      let allFiltered = model.allFilteredEntries
      let visibleEntries = Array(allFiltered.prefix(model.visibleLimit))
      let totalFilteredCount = allFiltered.count
      let hasMore = totalFilteredCount > visibleEntries.count

      VStack(alignment: .leading, spacing: 12) {
        filterBar
        content(
          visibleEntries: visibleEntries,
          totalFilteredCount: totalFilteredCount,
          hasMore: hasMore)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .accessibilityIdentifier(AgentActivityAccessibilityID.root)
      .confirmationDialog(
        AgentActivityStrings.clearActivityLog,
        isPresented: $isClearConfirmationPresented,
        titleVisibility: .visible
      ) {
        Button(AgentActivityStrings.clear, role: .destructive) {
          model.clear()
        }
        Button(AgentActivityStrings.cancel, role: .cancel) {}
      } message: {
        Text(AgentActivityStrings.clearConfirmationMessage)
      }
    }

    private var filterBar: some View {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
          TextField(AgentActivityStrings.searchActivity, text: $model.searchText)
            .textFieldStyle(.roundedBorder)
            .accessibilityIdentifier(AgentActivityAccessibilityID.search)

          Button(AgentActivityStrings.clear, role: .destructive) {
            isClearConfirmationPresented = true
          }
          .disabled(model.entries.isEmpty)
          .accessibilityIdentifier(AgentActivityAccessibilityID.clear)
        }

        HStack(spacing: 10) {
          Picker(AgentActivityStrings.profile, selection: $model.selectedProfileID) {
            Text(AgentActivityStrings.allProfiles).tag(Optional<UUID>.none)
            ForEach(model.availableProfiles) { profile in
              Text(profile.name).tag(Optional(profile.id))
            }
          }
          .labelsHidden()
          .accessibilityLabel(AgentActivityStrings.profile)
          .accessibilityIdentifier(AgentActivityAccessibilityID.filterProfile)

          Picker(AgentActivityStrings.agent, selection: $model.selectedAgentID) {
            Text(AgentActivityStrings.allAgents).tag(Optional<String>.none)
            ForEach(model.availableAgents) { agent in
              Text(agent.displayName).tag(Optional(agent.id))
            }
          }
          .labelsHidden()
          .accessibilityLabel(AgentActivityStrings.agent)
          .accessibilityIdentifier(AgentActivityAccessibilityID.filterAgent)

          Picker(AgentActivityStrings.outcome, selection: $model.selectedOutcome) {
            Text(AgentActivityStrings.allOutcomes).tag(Optional<AgentActivityEntryOutcome>.none)
            ForEach(AgentActivityEntryOutcome.allCases) { outcome in
              Text(outcome.localizedTitle).tag(Optional(outcome))
            }
          }
          .labelsHidden()
          .accessibilityLabel(AgentActivityStrings.outcome)
          .accessibilityIdentifier(AgentActivityAccessibilityID.filterOutcome)

          Spacer(minLength: 0)
        }
      }
    }

    @ViewBuilder
    private func content(
      visibleEntries: [AgentActivityEntry],
      totalFilteredCount: Int,
      hasMore: Bool
    ) -> some View {
      if model.entries.isEmpty {
        emptyStateView(
          symbol: "clock.arrow.circlepath",
          title: AgentActivityStrings.noActivityTitle,
          description: AgentActivityStrings.noActivityDescription,
          showsResetFilters: false)
      } else if totalFilteredCount == 0 {
        emptyStateView(
          symbol: "line.3.horizontal.decrease.circle",
          title: AgentActivityStrings.noMatchesTitle,
          description: AgentActivityStrings.noMatchesDescription,
          showsResetFilters: true)
      } else {
        activityList(
          visibleEntries: visibleEntries,
          totalFilteredCount: totalFilteredCount,
          hasMore: hasMore)
      }
    }

    private func activityList(
      visibleEntries: [AgentActivityEntry],
      totalFilteredCount: Int,
      hasMore: Bool
    ) -> some View {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 6) {
          ForEach(visibleEntries) { entry in
            AgentActivityRowView(entry: entry)
          }

          if hasMore {
            HStack(spacing: 10) {
              Text(
                AgentActivityStrings.showingCount(
                  shown: visibleEntries.count,
                  total: totalFilteredCount)
              )
              .font(.caption)
              .foregroundStyle(.secondary)

              Spacer(minLength: 8)

              Button(AgentActivityStrings.showMore) {
                model.showMore()
              }
              .buttonStyle(.bordered)
              .controlSize(.small)
            }
            .padding(.top, 6)
          }
        }
        .padding(.vertical, 2)
      }
    }

    private func emptyStateView(
      symbol: String,
      title: String,
      description: String,
      showsResetFilters: Bool
    ) -> some View {
      VStack(spacing: 8) {
        Image(systemName: symbol)
          .font(.title2)
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)

        Text(title)
          .font(.headline)
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)

        Text(description)
          .font(.callout)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: 380)

        if showsResetFilters {
          Button(AgentActivityStrings.resetFilters) {
            model.resetFilters()
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .padding(.top, 4)
        }
      }
      .frame(maxWidth: .infinity, minHeight: 160)
      .padding(.vertical, 20)
    }
  }

  private struct AgentActivityRowView: View {
    @Environment(\.locale) private var locale
    let entry: AgentActivityEntry

    var body: some View {
      let trimmedProfileName = entry.profileName?.trimmingCharacters(in: .whitespacesAndNewlines)

      HStack(alignment: .top, spacing: 10) {
        outcomeBadge

        VStack(alignment: .leading, spacing: 3) {
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(entry.action)
              .font(.body.weight(.medium))
              .fixedSize(horizontal: false, vertical: true)
              .environment(\.layoutDirection, .leftToRight)

            if let originHost = entry.originHost {
              Text(originHost)
                .font(.callout.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .environment(\.layoutDirection, .leftToRight)
            }
          }

          HStack(spacing: 6) {
            Text(entry.agentDisplayName)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)

            if let trimmedProfileName, !trimmedProfileName.isEmpty {
              Text(trimmedProfileName)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(.quaternary.opacity(0.6), in: Capsule())
            }

            if let errorCode = entry.errorCode {
              Text(errorCode)
                .font(.caption2.monospaced())
                .foregroundStyle(.red)
                .lineLimit(1)
                .environment(\.layoutDirection, .leftToRight)
            }
          }
        }

        Spacer(minLength: 8)

        VStack(alignment: .trailing, spacing: 2) {
          Text(AgentActivityFormatting.timestampText(entry.timestamp, locale: locale))
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)

          if let durationText = AgentActivityFormatting.durationText(entry.durationMs) {
            Text(durationText)
              .font(.caption.monospacedDigit())
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 8)
      .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 8))
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier(AgentActivityAccessibilityID.row(entry.id))
    }

    private var outcomeBadge: some View {
      HStack(spacing: 4) {
        Image(systemName: entry.outcome.symbolName)
          .font(.caption2)
        Text(entry.outcome.localizedTitle)
          .font(.caption2.weight(.semibold))
          .lineLimit(1)
      }
      .fixedSize(horizontal: true, vertical: false)
      .foregroundStyle(entry.outcome.tintColor)
      .padding(.horizontal, 7)
      .padding(.vertical, 3)
      .background(entry.outcome.tintColor.opacity(0.14), in: Capsule())
    }
  }
#endif
