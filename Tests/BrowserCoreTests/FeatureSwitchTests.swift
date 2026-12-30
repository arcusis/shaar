// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

@Suite struct FeatureSwitchTests {
  @Test func registrySatisfiesAllInvariants() {
    #expect(FeatureSwitches.validateRegistry().isEmpty)
    #expect(FeatureSwitches.registry.count == FeatureSwitch.allCases.count)

    let keys = Set(FeatureSwitches.registry.map(\.key))
    let envVars = Set(FeatureSwitches.registry.map(\.environmentVariable))
    #expect(keys.count == FeatureSwitches.registry.count)
    #expect(envVars.count == FeatureSwitches.registry.count)
  }

  @Test func aggressiveTabFreezeMetadataAndDefaultAreExplicit() throws {
    let definition = try #require(FeatureSwitches.definition(for: .aggressiveTabFreeze))
    #expect(definition.key == "aggressive_tab_freeze")
    #expect(definition.environmentVariable == "SHAAR_SWITCH_AGGRESSIVE_TAB_FREEZE")
    #expect(definition.defaultValue == false)
    #expect(definition.owner == "browser-core")
    #expect(definition.removeBy == "2027-03-31")
    #expect(!definition.summary.isEmpty)
    #expect(FeatureSwitches.defaultValue(for: .aggressiveTabFreeze) == false)
  }

  @Test func overrideValueParserHandlesAcceptedBooleansAndRejectsGarbage() {
    for truthy in ["1", "true", "TRUE", " yes ", "On"] {
      #expect(FeatureSwitches.parseOverrideValue(truthy) == true)
    }
    for falsy in ["0", "false", "FALSE", " no ", "Off"] {
      #expect(FeatureSwitches.parseOverrideValue(falsy) == false)
    }
    for invalid in ["", "   ", "2", "maybe", "enabled", "disabled"] {
      #expect(FeatureSwitches.parseOverrideValue(invalid) == nil)
    }
  }

  @Test func environmentAndExplicitOverridesRespectPrecedence() {
    let envKey = FeatureSwitch.aggressiveTabFreeze.environmentVariable
    #expect(FeatureSwitches.isEnabled(.aggressiveTabFreeze, environment: [:]) == false)
    #expect(FeatureSwitches.isEnabled(.aggressiveTabFreeze, environment: [envKey: "1"]) == true)
    #expect(FeatureSwitches.isEnabled(.aggressiveTabFreeze, environment: [envKey: "true"]) == true)
    #expect(
      FeatureSwitches.isEnabled(.aggressiveTabFreeze, environment: [envKey: "invalid"]) == false)
    #expect(
      FeatureSwitches.isEnabled(
        .aggressiveTabFreeze,
        environment: [envKey: "1"],
        overrides: [.aggressiveTabFreeze: false]
      ) == false)
    #expect(
      FeatureSwitches.isEnabled(
        .aggressiveTabFreeze,
        environment: [envKey: "0"],
        overrides: [.aggressiveTabFreeze: true]
      ) == true)
  }

  @Test func taskLocalOverridesAreScopedAndIsolatedAcrossConcurrentTasks() async {
    let baseline = FeatureSwitches.isEnabled(.aggressiveTabFreeze)
    #expect(baseline == false)

    FeatureSwitches.withOverrides([.aggressiveTabFreeze: true]) {
      #expect(FeatureSwitches.isEnabled(.aggressiveTabFreeze) == true)
      FeatureSwitches.withOverrides([.aggressiveTabFreeze: false]) {
        #expect(FeatureSwitches.isEnabled(.aggressiveTabFreeze) == false)
      }
      #expect(FeatureSwitches.isEnabled(.aggressiveTabFreeze) == true)
    }
    #expect(FeatureSwitches.isEnabled(.aggressiveTabFreeze) == baseline)

    let results = await withTaskGroup(of: (Bool, Bool).self) { group in
      group.addTask {
        await FeatureSwitches.withOverrides([.aggressiveTabFreeze: true]) {
          await Task.yield()
          return (true, FeatureSwitches.isEnabled(.aggressiveTabFreeze))
        }
      }
      group.addTask {
        await FeatureSwitches.withOverrides([.aggressiveTabFreeze: false]) {
          await Task.yield()
          return (false, FeatureSwitches.isEnabled(.aggressiveTabFreeze))
        }
      }
      var collected: [(Bool, Bool)] = []
      for await pair in group {
        collected.append(pair)
      }
      return collected
    }
    #expect(results.count == 2)
    for (expected, actual) in results {
      #expect(actual == expected)
    }
  }

  @Test func removalDateValidationEnforcesStrictISOCalendarDates() {
    #expect(FeatureSwitches.isValidRemovalDate("2027-03-31"))
    #expect(FeatureSwitches.isValidRemovalDate("2028-02-29"))

    for invalid in [
      "",
      "2027-02-29",
      "2027-02-30",
      "2027-13-01",
      "2027-00-10",
      "2027-3-1",
      "2027/03/31",
      "2027-03-31T00:00:00Z",
      "2027-03-3é",
    ] {
      #expect(!FeatureSwitches.isValidRemovalDate(invalid))
    }
  }

  @Test func registryValidationDetectsMalformedEntries() {
    let valid = FeatureSwitchDefinition(
      id: .aggressiveTabFreeze,
      defaultValue: false,
      owner: "browser-core",
      removeBy: "2027-03-31",
      summary: "Valid test entry."
    )

    #expect(FeatureSwitches.validateRegistry([]) == [.missingSwitch(.aggressiveTabFreeze)])
    #expect(
      FeatureSwitches.validateRegistry([valid, valid]) == [.duplicateSwitch(.aggressiveTabFreeze)])

    let malformed = FeatureSwitchDefinition(
      id: .aggressiveTabFreeze,
      defaultValue: false,
      owner: "dev@example.com",
      removeBy: "2027-02-30",
      summary: "   ",
      key: "Bad-Key",
      environmentVariable: "WRONG_PREFIX"
    )
    let issues = FeatureSwitches.validateRegistry([malformed])
    #expect(issues.contains(.invalidKey(.aggressiveTabFreeze, "Bad-Key")))
    #expect(issues.contains(.invalidEnvironmentVariable(.aggressiveTabFreeze, "WRONG_PREFIX")))
    #expect(issues.contains(.invalidOwner(.aggressiveTabFreeze, "dev@example.com")))
    #expect(issues.contains(.invalidRemovalDate(.aggressiveTabFreeze, "2027-02-30")))
    #expect(issues.contains(.emptySummary(.aggressiveTabFreeze)))

    let malformedBoundaries = FeatureSwitchDefinition(
      id: .aggressiveTabFreeze,
      defaultValue: false,
      owner: "browser--core",
      removeBy: "2027-03-31",
      summary: "Boundary check.",
      key: "bad__key",
      environmentVariable: "SHAAR_SWITCH_"
    )
    let boundaryIssues = FeatureSwitches.validateRegistry([malformedBoundaries])
    #expect(boundaryIssues.contains(.invalidKey(.aggressiveTabFreeze, "bad__key")))
    #expect(
      boundaryIssues.contains(.invalidEnvironmentVariable(.aggressiveTabFreeze, "SHAAR_SWITCH_")))
    #expect(boundaryIssues.contains(.invalidOwner(.aggressiveTabFreeze, "browser--core")))

    let digitSuffix = FeatureSwitchDefinition(
      id: .aggressiveTabFreeze,
      defaultValue: false,
      owner: "browser-core-2",
      removeBy: "2027-03-31",
      summary: "Digit suffix check.",
      key: "aggressive_tab_freeze_2",
      environmentVariable: "SHAAR_SWITCH_V2"
    )
    #expect(FeatureSwitches.validateRegistry([digitSuffix]).isEmpty)

    let nonASCII = FeatureSwitchDefinition(
      id: .aggressiveTabFreeze,
      defaultValue: false,
      owner: "core-é",
      removeBy: "2027-03-31",
      summary: "Non-ASCII check.",
      key: "key_é",
      environmentVariable: "SHAAR_SWITCH_É"
    )
    let nonASCIIIssues = FeatureSwitches.validateRegistry([nonASCII])
    #expect(nonASCIIIssues.contains(.invalidKey(.aggressiveTabFreeze, "key_é")))
    #expect(
      nonASCIIIssues.contains(.invalidEnvironmentVariable(.aggressiveTabFreeze, "SHAAR_SWITCH_É")))
    #expect(nonASCIIIssues.contains(.invalidOwner(.aggressiveTabFreeze, "core-é")))
  }

  @Test func aggressiveTabFreezeCallSiteUsesDefaultWhenOffAndShortensTimeoutWhenOverridden() {
    let policy = SleepingTabsPolicy()
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let tab = SleepingTabFacts(
      id: UUID(),
      host: "example.com",
      isPinned: false,
      keepAlive: false,
      isVisible: false,
      isPrivateActive: false,
      isPlaying: false,
      isCapturing: false,
      formEdited: false,
      hasInspector: false,
      hasDeveloperTools: false,
      profileIsDownloading: false,
      lastActive: now.addingTimeInterval(-90)
    )

    #expect(policy.freezableTabs([tab], now: now).isEmpty)

    FeatureSwitches.withOverrides([.aggressiveTabFreeze: true]) {
      #expect(policy.freezableTabs([tab], now: now) == [tab.id])
    }

    #expect(policy.freezableTabs([tab], now: now).isEmpty)
  }
}
