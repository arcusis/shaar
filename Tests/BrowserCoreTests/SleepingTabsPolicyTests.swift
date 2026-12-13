// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

@Suite struct SleepingTabsPolicyTests {
  @Test func hostKeyTrimsCaseAndLeadingWWW() {
    #expect(SleepingTabsPolicy.hostKey(" WWW.Example.COM ") == "example.com")
    #expect(SleepingTabsPolicy.hostKey("example.com") == "example.com")
    #expect(SleepingTabsPolicy.hostKey("notwww.example.com") == "notwww.example.com")
    #expect(SleepingTabsPolicy.hostKey("https://www.Mail.Example.com/inbox") == "mail.example.com")
    #expect(SleepingTabsPolicy.hostKey("mail.example.com/inbox") == "mail.example.com")
    #expect(SleepingTabsPolicy.hostKey("example.com:443") == "example.com")
  }

  @Test func neverSleepListCoversTheSiteAndItsSubdomains() {
    let policy = SleepingTabsPolicy(neverSleepHosts: ["example.com", "https://bank.test/home"])
    #expect(policy.neverSleeps("example.com"))
    #expect(policy.neverSleeps("mail.example.com"))
    #expect(policy.neverSleeps("mail.example.com."))
    #expect(policy.neverSleeps("www.example.com"))
    #expect(policy.neverSleeps("www.bank.test"))
    #expect(!policy.neverSleeps("notexample.com"))
    #expect(!policy.neverSleeps("example.com.evil"))
    #expect(
      SleepingTabPreferences.hosts(from: "https://www.Mail.Example.com/inbox")
        == ["mail.example.com"])
  }

  @Test func exemptionsCoverVisibleSoundCaptureFormsPinsAndThePrivateSelection() {
    let policy = SleepingTabsPolicy(neverSleepHosts: ["bank.test"])
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let idle = facts(lastActive: now.addingTimeInterval(-policy.timeout - 1))
    #expect(policy.isIdle(idle, now: now))
    #expect(!policy.isIdle(facts(isPinned: true, lastActive: idle.lastActive), now: now))
    #expect(!policy.isIdle(facts(keepAlive: true, lastActive: idle.lastActive), now: now))
    #expect(!policy.isIdle(facts(isVisible: true, lastActive: idle.lastActive), now: now))
    #expect(!policy.isIdle(facts(isPrivateActive: true, lastActive: idle.lastActive), now: now))
    #expect(!policy.isIdle(facts(isPlaying: true, lastActive: idle.lastActive), now: now))
    #expect(!policy.isIdle(facts(isCapturing: true, lastActive: idle.lastActive), now: now))
    #expect(!policy.isIdle(facts(formEdited: true, lastActive: idle.lastActive), now: now))
    #expect(!policy.isIdle(facts(hasInspector: true, lastActive: idle.lastActive), now: now))
    #expect(!policy.isIdle(facts(hasDeveloperTools: true, lastActive: idle.lastActive), now: now))
    #expect(
      !policy.isIdle(facts(profileIsDownloading: true, lastActive: idle.lastActive), now: now))
    #expect(!policy.isIdle(facts(host: "www.bank.test", lastActive: idle.lastActive), now: now))
    #expect(!policy.isIdle(facts(lastActive: now.addingTimeInterval(-60)), now: now))
  }

  @Test func disabledPolicyDiscardsNothing() {
    let policy = SleepingTabsPolicy(enabled: false, timeout: 1)
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let tabs = [facts(lastActive: now.addingTimeInterval(-100))]
    #expect(policy.idleTabs(tabs, now: now).isEmpty)
    #expect(policy.memoryPressureTabs(tabs).isEmpty)
  }

  @Test func memoryPressureListsEligibleTabsOldestFirst() {
    let policy = SleepingTabsPolicy()
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    var tabs: [SleepingTabFacts] = []
    for offset in 0..<6 {
      tabs.append(facts(lastActive: start.addingTimeInterval(TimeInterval(offset))))
    }
    tabs.append(facts(isPinned: true, lastActive: start.addingTimeInterval(-100)))
    let chosen = policy.memoryPressureTabs(tabs)
    #expect(chosen == Array(tabs.prefix(6).map(\.id)))
    let tied = (0..<6).map { _ in facts(lastActive: start) }
    #expect(policy.memoryPressureTabs(tied) == tied.map(\.id))
  }

  @Test func memoryPressureRespectsEverySleepExemption() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let eligible = facts(lastActive: now)
    let exempt = [
      facts(isPinned: true, lastActive: now),
      facts(keepAlive: true, lastActive: now),
      facts(isVisible: true, lastActive: now),
      facts(isPrivateActive: true, lastActive: now),
      facts(isPlaying: true, lastActive: now),
      facts(isCapturing: true, lastActive: now),
      facts(formEdited: true, lastActive: now),
      facts(hasInspector: true, lastActive: now),
      facts(hasDeveloperTools: true, lastActive: now),
      facts(profileIsDownloading: true, lastActive: now),
      facts(host: "mail.bank.test", lastActive: now),
    ]

    let policy = SleepingTabsPolicy(neverSleepHosts: ["bank.test"])

    #expect(policy.memoryPressureTabs([eligible] + exempt) == [eligible.id])
  }

  @Test func preferencesDefaultToTwoHoursAndParseNeverSleepHosts() {
    let name = "sleeping-tabs-policy-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    let fresh = SleepingTabPreferences.policy(defaults: defaults)
    #expect(fresh.enabled)
    #expect(fresh.timeout == SleepingTabsPolicy.defaultTimeout)
    defaults.set(false, forKey: SleepingTabPreferences.enabledKey)
    defaults.set(7, forKey: SleepingTabPreferences.timeoutMinutesKey)
    defaults.set(
      "Mail.Example.com, www.bank.test\nnews.example.com",
      forKey: SleepingTabPreferences.neverSleepHostsKey)
    let stored = SleepingTabPreferences.policy(defaults: defaults)
    #expect(!stored.enabled)
    #expect(stored.timeout == TimeInterval(SleepingTabPreferences.defaultTimeoutMinutes * 60))
    #expect(stored.neverSleepHosts == ["mail.example.com", "bank.test", "news.example.com"])
    defaults.set(15, forKey: SleepingTabPreferences.timeoutMinutesKey)
    #expect(SleepingTabPreferences.policy(defaults: defaults).timeout == 15 * 60)
  }

  @Test func formSignalReadsEditedAndFailsClosed() {
    #expect(SleepingFormSignal.edited("{\"edited\":false}") == false)
    #expect(SleepingFormSignal.edited("{\"edited\":true}") == true)
    #expect(SleepingFormSignal.edited("{\"x\":1}") == nil)
    #expect(SleepingFormSignal.edited(nil) == nil)
    #expect(SleepingFormSignal.script.contains("edited"))
    #expect(SleepingFormSignal.script.contains("iframe"))
    #expect(SleepingFormSignal.script.contains("shadowRoot"))
    #expect(SleepingFormSignal.script.contains("customElements.get"))
    #expect(SleepingFormSignal.script.contains("contenteditable=\"false\""))
    #expect(!SleepingFormSignal.script.contains("scrollX"))
    #expect(!SleepingFormSignal.script.contains("scrollTo"))
  }

  @Test func formSignalKeepsProductionRulesForUnsavedDrafts() {
    let script = SleepingFormSignal.script
    // Contenteditable counts as edited even when it is not focused.
    #expect(script.contains("if(e.isContentEditable)return true;"))
    #expect(!script.contains("activeElement"))
    // Unreadable or unknown content stays awake.
    #expect(script.contains("catch(e){return true;}"))
    #expect(!script.contains("catch(e){continue;}"))
    #expect(script.contains("if(!root)return true;"))
    #expect(script.contains("&&!el.shadowRoot)return true;"))
  }

  @Test func defaultsKeepProductionValues() {
    #expect(SleepingTabsPolicy.defaultTimeout == 2 * 60 * 60)
    #expect(SleepingTabPreferences.defaultTimeoutMinutes == 120)
    #expect(SleepingTabsPolicy.memoryPressureLimit == 4)
  }

  @Test func freezableTabsSkipPinnedTabsAndWaitFiveMinutes() {
    let policy = SleepingTabsPolicy()
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let stale = now.addingTimeInterval(-SleepingTabsPolicy.defaultFreezeTimeout - 1)
    let fresh = now.addingTimeInterval(-60)

    let pinnedStale = facts(isPinned: true, lastActive: stale)
    let regularStale = facts(lastActive: stale)
    let regularFresh = facts(lastActive: fresh)

    let chosen = policy.freezableTabs([pinnedStale, regularStale, regularFresh], now: now)
    #expect(chosen == [regularStale.id])
  }

  @Test func freezingSkipsEveryTabThatSleepingKeepsAwake() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let stale = now.addingTimeInterval(-SleepingTabsPolicy.defaultFreezeTimeout - 1)
    let policy = SleepingTabsPolicy(neverSleepHosts: ["never.test"])
    let kept = [
      facts(isPinned: true, lastActive: stale),
      facts(isVisible: true, lastActive: stale),
      facts(isPrivateActive: true, lastActive: stale),
      facts(isPlaying: true, lastActive: stale),
      facts(isCapturing: true, lastActive: stale),
      facts(keepAlive: true, lastActive: stale),
      facts(formEdited: true, lastActive: stale),
      facts(hasInspector: true, lastActive: stale),
      facts(hasDeveloperTools: true, lastActive: stale),
      facts(profileIsDownloading: true, lastActive: stale),
      facts(host: "app.never.test", lastActive: stale),
    ]
    #expect(policy.freezableTabs(kept, now: now).isEmpty)
    let disabled = SleepingTabsPolicy(enabled: false)
    #expect(disabled.freezableTabs([facts(lastActive: stale)], now: now).isEmpty)
  }

  private func facts(
    host: String = "example.test", isPinned: Bool = false, keepAlive: Bool = false,
    isVisible: Bool = false, isPrivateActive: Bool = false, isPlaying: Bool = false,
    isCapturing: Bool = false, formEdited: Bool = false, hasInspector: Bool = false,
    hasDeveloperTools: Bool = false, profileIsDownloading: Bool = false, lastActive: Date
  ) -> SleepingTabFacts {
    SleepingTabFacts(
      id: UUID(), host: host, isPinned: isPinned, keepAlive: keepAlive, isVisible: isVisible,
      isPrivateActive: isPrivateActive, isPlaying: isPlaying, isCapturing: isCapturing,
      formEdited: formEdited, hasInspector: hasInspector, hasDeveloperTools: hasDeveloperTools,
      profileIsDownloading: profileIsDownloading, lastActive: lastActive)
  }
}
