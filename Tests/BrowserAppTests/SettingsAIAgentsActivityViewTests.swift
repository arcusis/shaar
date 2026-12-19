// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import Foundation
  import Testing

  @testable import ArcusisBrowser

  @Suite @MainActor
  struct SettingsAIAgentsActivityViewTests {
    private let baseDate = Date(timeIntervalSince1970: 1_750_000_000)

    private func makeEntry(
      id: UUID = UUID(),
      offsetSeconds: TimeInterval = 0,
      agentID: String = "agent.one",
      agentDisplayName: String = "Agent One",
      profileID: UUID? = nil,
      profileName: String? = nil,
      action: String = "tabs.list",
      originHost: String? = "example.test",
      outcome: AgentActivityEntryOutcome = .allowed,
      errorCode: String? = nil,
      durationMs: Int? = 42
    ) -> AgentActivityEntry {
      AgentActivityEntry(
        id: id,
        timestamp: baseDate.addingTimeInterval(offsetSeconds),
        agentID: agentID,
        agentDisplayName: agentDisplayName,
        profileID: profileID,
        profileName: profileName,
        action: action,
        originHost: originHost,
        outcome: outcome,
        errorCode: errorCode,
        durationMs: durationMs)
    }

    @Test func filtersByProfileAgentOutcomeAndCaseInsensitiveSearch() {
      let workProfile = UUID()
      let personalProfile = UUID()

      let entryA = makeEntry(
        offsetSeconds: 10,
        agentID: "claude.code",
        agentDisplayName: "Claude Code",
        profileID: workProfile,
        profileName: "Work",
        action: "page.navigate",
        originHost: "docs.example.test",
        outcome: .allowed)
      let entryB = makeEntry(
        offsetSeconds: 20,
        agentID: "codex.cli",
        agentDisplayName: "Codex CLI",
        profileID: workProfile,
        profileName: "Work",
        action: "page.click",
        originHost: "app.example.test",
        outcome: .denied,
        errorCode: "policy_denied")
      let entryC = makeEntry(
        offsetSeconds: 30,
        agentID: "claude.code",
        agentDisplayName: "Claude Code",
        profileID: personalProfile,
        profileName: "Personal",
        action: "tab.snapshot",
        originHost: "news.example.test",
        outcome: .error,
        errorCode: "tab_timeout")

      let model = AgentActivityViewModel(entries: [entryA, entryB, entryC])

      model.selectedProfileID = workProfile
      #expect(model.filteredEntries.map(\.id) == [entryB.id, entryA.id])

      model.selectedAgentID = "codex.cli"
      #expect(model.filteredEntries.map(\.id) == [entryB.id])

      model.selectedProfileID = nil
      model.selectedAgentID = nil
      model.selectedOutcome = .error
      #expect(model.filteredEntries.map(\.id) == [entryC.id])

      model.selectedOutcome = nil
      model.searchText = "DOCS.EXAMPLE"
      #expect(model.filteredEntries.map(\.id) == [entryA.id])

      model.searchText = "POLICY_DENIED"
      #expect(model.filteredEntries.map(\.id) == [entryB.id])

      model.searchText = "  personal  "
      #expect(model.filteredEntries.map(\.id) == [entryC.id])
    }

    @Test func supportsAllSevenProtocolOutcomesAndSearchesLocalizedTitles() {
      #expect(
        AgentActivityEntryOutcome.allCases == [
          .allowed, .denied, .blocked, .error, .stopped, .paused, .revoked,
        ])
      #expect(AgentActivityEntryOutcome.allowed.symbolName == "checkmark.circle.fill")
      #expect(AgentActivityEntryOutcome.denied.symbolName == "hand.raised.fill")
      #expect(AgentActivityEntryOutcome.blocked.symbolName == "nosign")
      #expect(AgentActivityEntryOutcome.error.symbolName == "exclamationmark.triangle.fill")
      #expect(AgentActivityEntryOutcome.stopped.symbolName == "stop.circle.fill")
      #expect(AgentActivityEntryOutcome.paused.symbolName == "pause.circle.fill")
      #expect(AgentActivityEntryOutcome.revoked.symbolName == "xmark.shield.fill")

      let entries = AgentActivityEntryOutcome.allCases.enumerated().map { index, outcome in
        makeEntry(
          offsetSeconds: TimeInterval(index),
          action: "action.\(outcome.rawValue)",
          outcome: outcome)
      }
      let model = AgentActivityViewModel(entries: entries)

      for outcome in AgentActivityEntryOutcome.allCases {
        model.searchText = outcome.localizedTitle
        #expect(model.filteredEntries.contains { $0.outcome == outcome })
      }
    }

    @Test func sortsNewestFirstRespectsPaginationCapAndResetsOnFilterChanges() {
      let profileA = UUID()
      let entries = (0..<250).map { index in
        makeEntry(
          offsetSeconds: TimeInterval(index),
          profileID: profileA,
          profileName: "Work",
          action: "action.\(index)")
      }
      let model = AgentActivityViewModel(entries: Array(entries.reversed()), pageSize: 200)

      #expect(model.totalFilteredCount == 250)
      #expect(model.filteredEntries.count == 200)
      #expect(model.hasMoreEntries)
      #expect(model.filteredEntries.first?.action == "action.249")
      #expect(model.filteredEntries.last?.action == "action.50")

      model.showMore()
      #expect(model.filteredEntries.count == 250)
      #expect(!model.hasMoreEntries)
      #expect(model.filteredEntries.last?.action == "action.0")

      model.selectedProfileID = profileA
      #expect(model.visibleLimit == 200)

      model.showMore()
      #expect(model.visibleLimit == 400)
      model.searchText = "action"
      #expect(model.visibleLimit == 200)

      model.showMore()
      model.selectedOutcome = .allowed
      #expect(model.visibleLimit == 200)

      model.showMore()
      model.selectedAgentID = "agent.one"
      #expect(model.visibleLimit == 200)
    }

    @Test func showMoreIsOverflowSafe() {
      let model = AgentActivityViewModel(entries: [], pageSize: Int.max)
      #expect(model.visibleLimit == Int.max)
      model.showMore()
      #expect(model.visibleLimit == Int.max)
    }

    @Test func clearResetsEntriesSelectionsPaginationAndGuardsReentrancy() {
      let profileID = UUID()
      var clearCount = 0
      var modelRef: AgentActivityViewModel?
      let entries = (0..<5).map {
        makeEntry(
          offsetSeconds: TimeInterval($0),
          agentID: "agent.one",
          profileID: profileID,
          profileName: "Work")
      }
      let model = AgentActivityViewModel(entries: entries, pageSize: 2) {
        clearCount += 1
        modelRef?.clear()
      }
      modelRef = model

      model.selectedProfileID = profileID
      model.selectedAgentID = "agent.one"
      model.showMore()
      #expect(model.visibleLimit == 4)

      model.clear()

      #expect(clearCount == 1)
      #expect(model.entries.isEmpty)
      #expect(model.filteredEntries.isEmpty)
      #expect(model.selectedProfileID == nil)
      #expect(model.selectedAgentID == nil)
      #expect(model.visibleLimit == 2)
      #expect(model.emptyState == .noActivity)
    }

    @Test func replaceEntriesReconcilesStalePickerSelections() {
      let profileA = UUID()
      let profileB = UUID()
      let model = AgentActivityViewModel(entries: [
        makeEntry(
          agentID: "agent.a", agentDisplayName: "Agent A", profileID: profileA, profileName: "A")
      ])
      model.selectedProfileID = profileA
      model.selectedAgentID = "agent.a"

      model.replaceEntries([
        makeEntry(
          agentID: "agent.b", agentDisplayName: "Agent B", profileID: profileB, profileName: "B")
      ])

      #expect(model.selectedProfileID == nil)
      #expect(model.selectedAgentID == nil)
    }

    @Test func emptyVsFilteredEmptyStateAndResetFilters() {
      let emptyModel = AgentActivityViewModel()
      #expect(emptyModel.emptyState == .noActivity)
      #expect(!emptyModel.hasActiveFilters)

      let entry = makeEntry(action: "tabs.list", outcome: .allowed)
      let model = AgentActivityViewModel(entries: [entry])
      #expect(model.emptyState == .none)

      model.selectedOutcome = .denied
      #expect(model.hasActiveFilters)
      #expect(model.emptyState == .noMatches)

      model.resetFilters()
      #expect(!model.hasActiveFilters)
      #expect(model.emptyState == .none)
      #expect(model.filteredEntries.count == 1)
    }

    @Test func availableAgentsAndProfilesTrimSkipEmptyAndUseNewestDisplayName() {
      let profileID = UUID()
      let entries = [
        makeEntry(
          offsetSeconds: 10,
          agentID: "  agent.z  ",
          agentDisplayName: "Old Zeta",
          profileID: profileID,
          profileName: "Old Work"),
        makeEntry(
          offsetSeconds: 50,
          agentID: "agent.z",
          agentDisplayName: "New Zeta",
          profileID: profileID,
          profileName: "New Work"),
        makeEntry(
          offsetSeconds: 20,
          agentID: "   ",
          agentDisplayName: "Blank ID Agent",
          profileID: nil,
          profileName: nil),
        makeEntry(
          offsetSeconds: 30,
          agentID: "agent.a",
          agentDisplayName: "Alpha",
          profileID: nil,
          profileName: nil),
      ]

      let model = AgentActivityViewModel(entries: entries)
      #expect(model.availableProfiles.map(\.name) == ["New Work"])
      #expect(model.availableAgents.map(\.id) == ["agent.a", "agent.z"])
      #expect(model.availableAgents.map(\.displayName) == ["Alpha", "New Zeta"])
    }

    @Test func sanitizedOriginHostRejectsDisallowedSchemesSpoofingAndInvalidHosts() {
      // Disallowed explicit schemes must return nil.
      #expect(AgentActivityFormatting.sanitizedOriginHost("javascript:alert(1)") == nil)
      #expect(
        AgentActivityFormatting.sanitizedOriginHost("data:text/html;base64,PHNjcmlwdD4=") == nil)
      #expect(AgentActivityFormatting.sanitizedOriginHost("about:blank") == nil)
      #expect(AgentActivityFormatting.sanitizedOriginHost("ftp://files.example.test/a") == nil)
      #expect(AgentActivityFormatting.sanitizedOriginHost("file:///etc/passwd") == nil)
      #expect(
        AgentActivityFormatting.sanitizedOriginHost(
          "user:pass@portal.example.test/form?password=hidden#section") == nil)

      // Missing-scheme `://`-in-path spoofing must NOT return the embedded host.
      #expect(
        AgentActivityFormatting.sanitizedOriginHost(
          "evil.example/proxy/https://bank.example/secret"
        ) == "evil.example")

      // Valid http(s) URLs, bare hosts, ports, trailing dot, IPv6, and IDN punycode.
      #expect(AgentActivityFormatting.sanitizedOriginHost("EXAMPLE.TEST.") == "example.test")
      #expect(
        AgentActivityFormatting.sanitizedOriginHost(
          "https://alice:s3cr3t@secure.example.test:8443/checkout?token=secret123&card=4111#frag"
        ) == "secure.example.test")
      #expect(AgentActivityFormatting.sanitizedOriginHost("localhost:8080/api") == "localhost")
      #expect(AgentActivityFormatting.sanitizedOriginHost("example.test:8443/a") == "example.test")
      #expect(AgentActivityFormatting.sanitizedOriginHost("::1") == "::1")
      #expect(AgentActivityFormatting.sanitizedOriginHost("[::1]") == "::1")
      #expect(
        AgentActivityFormatting.sanitizedOriginHost("https://[::1]:8443/path?secret=1") == "::1")
      #expect(AgentActivityFormatting.sanitizedOriginHost("2001:DB8::1") == "2001:db8::1")
      #expect(
        AgentActivityFormatting.sanitizedOriginHost("https://münchen.example/path")
          == "xn--mnchen-3ya.example")

      // Invalid labels, sub-delims, Braille blank U+2800, control chars, and oversized hosts.
      #expect(AgentActivityFormatting.sanitizedOriginHost("https://-bad.example.test") == nil)
      #expect(AgentActivityFormatting.sanitizedOriginHost("https://bad-.example.test") == nil)
      #expect(AgentActivityFormatting.sanitizedOriginHost("https://example.test..") == nil)
      #expect(AgentActivityFormatting.sanitizedOriginHost("https://a;b=c.example.test") == nil)
      #expect(AgentActivityFormatting.sanitizedOriginHost("https://a&b,c.example.test") == nil)
      #expect(AgentActivityFormatting.sanitizedOriginHost("https://a<b.example.test") == nil)
      #expect(
        AgentActivityFormatting.sanitizedOriginHost("https://example\u{2800}.test/path") == nil)
      #expect(
        AgentActivityFormatting.sanitizedOriginHost("https://example\u{202E}.test/path") == nil)

      let longLabel = String(repeating: "a", count: 64)
      #expect(AgentActivityFormatting.sanitizedOriginHost("\(longLabel).example.test") == nil)

      let longHost = Array(repeating: String(repeating: "a", count: 50), count: 6).joined(
        separator: ".")
      #expect(longHost.count > 253)
      #expect(AgentActivityFormatting.sanitizedOriginHost(longHost) == nil)
      #expect(AgentActivityFormatting.sanitizedOriginHost("   ") == nil)
      #expect(AgentActivityFormatting.sanitizedOriginHost(nil) == nil)
    }

    @Test func sanitizedErrorCodeDurationAndZeroSecretLeakage() {
      #expect(
        AgentActivityFormatting.durationText(0)
          == SettingsL10n.format("%d ms", .integer(0)))
      #expect(
        AgentActivityFormatting.durationText(123)
          == SettingsL10n.format("%d ms", .integer(123)))
      #expect(
        BrowserLocalization.format(
          "%d ms", table: "Settings", language: .english, arguments: [.integer(123)])
          == "123 ms")
      #expect(
        BrowserLocalization.format(
          "%d ms", table: "Settings", language: .hebrew, arguments: [.integer(123)])
          == "123 מ״ש")
      #expect(AgentActivityFormatting.durationText(-5) == nil)
      #expect(AgentActivityFormatting.durationText(nil) == nil)

      #expect(
        AgentActivityFormatting.sanitizedErrorCode("auth_failed?secret=123\nextra=line")
          == "auth_failed")
      #expect(AgentActivityFormatting.sanitizedErrorCode("err:v1.2-code_0") == "err:v1.2-code_0")
      #expect(AgentActivityFormatting.sanitizedErrorCode("bad\u{202E}code") == nil)
      #expect(AgentActivityFormatting.sanitizedErrorCode("bad\u{0007}bell") == nil)
      #expect(AgentActivityFormatting.sanitizedErrorCode("bad code with spaces") == nil)
      #expect(AgentActivityFormatting.sanitizedErrorCode("err;drop=1") == nil)

      let longCode = String(repeating: "x", count: 100)
      #expect(AgentActivityFormatting.sanitizedErrorCode(longCode)?.count == 64)

      let entry = makeEntry(
        originHost: "https://bob:topsecret@bank.example.test/pay?cvv=999#confirm",
        errorCode: "auth_failed?secret=123\nextra=line")

      #expect(entry.originHost == "bank.example.test")
      #expect(entry.errorCode == "auth_failed")

      let model = AgentActivityViewModel(entries: [entry])
      model.searchText = "topsecret"
      #expect(model.filteredEntries.isEmpty)
      model.searchText = "cvv=999"
      #expect(model.filteredEntries.isEmpty)
      model.searchText = "secret=123"
      #expect(model.filteredEntries.isEmpty)
      model.searchText = "bank.example.test"
      #expect(model.filteredEntries.count == 1)
    }

    @Test func recordAdapterMapsExternalRecordTypesCleanly() {
      struct StubRecord {
        let id: UUID
        let timestamp: Date
        let agentID: String
        let agentName: String
        let action: String
        let host: String?
        let outcome: AgentActivityEntryOutcome
      }

      let id = UUID()
      let stub = StubRecord(
        id: id,
        timestamp: baseDate,
        agentID: "mcp.client",
        agentName: "MCP Client",
        action: "page.read",
        host: "https://docs.example.test/guide?token=redacted",
        outcome: .blocked)

      let model = AgentActivityViewModel()
      model.replaceRecords([stub]) { record in
        AgentActivityEntry(
          id: record.id,
          timestamp: record.timestamp,
          agentID: record.agentID,
          agentDisplayName: record.agentName,
          action: record.action,
          originHost: record.host,
          outcome: record.outcome)
      }

      #expect(model.filteredEntries.count == 1)
      #expect(model.filteredEntries.first?.id == id)
      #expect(model.filteredEntries.first?.originHost == "docs.example.test")
      #expect(model.filteredEntries.first?.outcome == .blocked)
    }

    @Test func accessibilityIdentifiersAndTimestampFormatting() {
      let id = UUID()
      #expect(AgentActivityAccessibilityID.root == "settings.agentControl.activity")
      #expect(
        AgentActivityAccessibilityID.filterProfile
          == "settings.agentControl.activity.filterProfile")
      #expect(
        AgentActivityAccessibilityID.filterAgent == "settings.agentControl.activity.filterAgent")
      #expect(AgentActivityAccessibilityID.clear == "settings.agentControl.activity.clear")
      #expect(
        AgentActivityAccessibilityID.row(id)
          == "settings.agentControl.activity.row.\(id.uuidString)")

      let recent = AgentActivityFormatting.timestampText(
        baseDate.addingTimeInterval(-120),
        relativeTo: baseDate,
        locale: Locale(identifier: "en_US"))
      #expect(!recent.isEmpty)

      let older = AgentActivityFormatting.timestampText(
        baseDate.addingTimeInterval(-172_800),
        relativeTo: baseDate,
        locale: Locale(identifier: "he_IL"))
      #expect(!older.isEmpty)
    }

    @Test func activityEntrySanitizesActionFallbackAgentIDAndProfileName() {
      let entry = AgentActivityEntry(
        timestamp: baseDate,
        agentID: "agent\u{202E}.cli\nspoof",
        agentDisplayName: "\u{200B}\u{202E}   ",
        profileID: UUID(),
        profileName: "\u{202E}Work\nFake\u{200B}Profile",
        action: "page.click\u{202E}\n\u{0007}spoof",
        outcome: .allowed)

      #expect(!entry.agentID.contains("\u{202E}"))
      #expect(!entry.agentID.contains("\n"))
      #expect(entry.agentDisplayName == entry.agentID)
      #expect(entry.profileName == "Work FakeProfile")
      #expect(!entry.action.contains("\u{202E}"))
      #expect(!entry.action.contains("\n"))
      #expect(!entry.action.contains("\u{0007}"))

      let blankProfileEntry = AgentActivityEntry(
        timestamp: baseDate,
        agentID: "agent.clean",
        agentDisplayName: "Clean Agent",
        profileID: UUID(),
        profileName: "\u{200B}\u{202E}",
        action: "tabs.list",
        outcome: .allowed)
      #expect(blankProfileEntry.profileName == nil)
    }
  }
#endif
