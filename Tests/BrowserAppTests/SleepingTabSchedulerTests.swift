// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct SleepingTabSchedulerTests {
  @Test func activeLifecycleTransitionRestartsBackgroundIdleTimeout() throws {
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://background.example/page")!))
    let tabID = try #require(store.session.selectedSpace.selectedTabID)
    store.perform(.open(URL(string: "https://selected.example/page")!))
    let candidate = SleepingTabScheduler.Candidate(
      id: tabID, host: "background.example", isPinned: false, keepAlive: false,
      isVisible: false, isPrivateActive: false, isPlaying: false, isCapturing: false,
      hasInspector: false, hasDeveloperTools: false, hasAgentConnection: false,
      profileIsDownloading: false, isLive: true)
    let scheduler = SleepingTabScheduler()
    scheduler.capability = .capable
    scheduler.policy = { SleepingTabsPolicy(timeout: 10) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var slept: [UUID] = []
    let probe: @MainActor (UUID, @MainActor (Bool) -> Void) -> Void = { _, done in done(true) }
    let evaluate: @MainActor (UUID, @MainActor (String?) -> Void) -> Void = {
      _, done in done("{\"edited\":false}")
    }
    let sleep: @MainActor (UUID, String, @MainActor (Bool) -> Void) -> Void = { id, _, done in
      slept.append(id)
      done(true)
    }
    let fresh: @MainActor () -> [SleepingTabScheduler.Candidate] = { [candidate] }
    let onSlept: @MainActor (UUID) -> Void = { _ in }

    scheduler.consider(
      [candidate], now: now, sleeping: [], urgent: false, probe: probe, evaluate: evaluate,
      sleep: sleep, fresh: fresh, onSlept: onSlept)
    scheduler.apply(state: "frozen", audible: false, capturing: false, id: tabID, store: store)
    scheduler.apply(state: "active", audible: false, capturing: false, id: tabID, store: store)
    scheduler.consider(
      [candidate], now: now.addingTimeInterval(11), sleeping: store.sleepingTabIDs, urgent: false,
      probe: probe, evaluate: evaluate, sleep: sleep, fresh: fresh, onSlept: onSlept)

    #expect(slept.isEmpty)
    #expect(!store.sleepingTabIDs.contains(tabID))
  }

  @Test func aFrozenTabIsNotMarkedSleeping() throws {
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://background.example/page")!))
    let tabID = try #require(store.session.selectedSpace.selectedTabID)
    store.perform(.open(URL(string: "https://selected.example/page")!))
    let scheduler = SleepingTabScheduler()

    scheduler.apply(state: "frozen", audible: false, capturing: false, id: tabID, store: store)
    #expect(store.sleepingTabIDs.isEmpty)

    scheduler.apply(state: "discarded", audible: false, capturing: false, id: tabID, store: store)
    #expect(store.sleepingTabIDs == [tabID])
  }

  @Test func aFrozenTabIsStillDiscardedAfterTheIdleTimeout() throws {
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://background.example/page")!))
    let tabID = try #require(store.session.selectedSpace.selectedTabID)
    store.perform(.open(URL(string: "https://selected.example/page")!))
    let candidate = SleepingTabScheduler.Candidate(
      id: tabID, host: "background.example", isPinned: false, keepAlive: false,
      isVisible: false, isPrivateActive: false, isPlaying: false, isCapturing: false,
      hasInspector: false, hasDeveloperTools: false, hasAgentConnection: false,
      profileIsDownloading: false, isLive: true)
    let scheduler = SleepingTabScheduler()
    scheduler.capability = .capable
    scheduler.policy = { SleepingTabsPolicy(timeout: 10) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var slept: [UUID] = []
    let probe: @MainActor (UUID, @MainActor (Bool) -> Void) -> Void = { _, done in done(true) }
    let evaluate: @MainActor (UUID, @MainActor (String?) -> Void) -> Void = {
      _, done in done("{\"edited\":false}")
    }
    let sleep: @MainActor (UUID, String, @MainActor (Bool) -> Void) -> Void = { id, _, done in
      slept.append(id)
      done(true)
    }
    let fresh: @MainActor () -> [SleepingTabScheduler.Candidate] = { [candidate] }
    let onSlept: @MainActor (UUID) -> Void = { _ in }

    scheduler.consider(
      [candidate], now: now, sleeping: store.sleepingTabIDs, urgent: false, probe: probe,
      evaluate: evaluate, sleep: sleep, fresh: fresh, onSlept: onSlept)
    scheduler.apply(state: "frozen", audible: false, capturing: false, id: tabID, store: store)
    scheduler.consider(
      [candidate], now: now.addingTimeInterval(11), sleeping: store.sleepingTabIDs, urgent: false,
      probe: probe, evaluate: evaluate, sleep: sleep, fresh: fresh, onSlept: onSlept)
    #expect(slept == [tabID])

    scheduler.apply(state: "frozen", audible: false, capturing: false, id: tabID, store: store)
    scheduler.consider(
      [candidate], now: now.addingTimeInterval(12), sleeping: store.sleepingTabIDs, urgent: true,
      probe: probe, evaluate: evaluate, sleep: sleep, fresh: fresh, onSlept: onSlept)
    #expect(slept == [tabID, tabID])
  }

  @Test(arguments: [(true, false), (false, true)])
  func forgettingAnUnknownTabClearsCachedActivitySignals(audible: Bool, capturing: Bool) {
    let id = UUID()
    let candidate = SleepingTabScheduler.Candidate(
      id: id, host: "media.example", isPinned: false, keepAlive: false,
      isVisible: false, isPrivateActive: false, isPlaying: false, isCapturing: false,
      hasInspector: false, hasDeveloperTools: false, hasAgentConnection: false,
      profileIsDownloading: false, isLive: true)
    let scheduler = SleepingTabScheduler()
    scheduler.capability = .capable
    scheduler.policy = { SleepingTabsPolicy() }
    scheduler.noteSignal(id, audible: audible, capturing: capturing)
    var slept: [UUID] = []
    let probe: @MainActor (UUID, @MainActor (Bool) -> Void) -> Void = { _, done in done(true) }
    let evaluate: @MainActor (UUID, @MainActor (String?) -> Void) -> Void = {
      _, done in done("{\"edited\":false}")
    }
    let sleep: @MainActor (UUID, String, @MainActor (Bool) -> Void) -> Void = { tabID, _, done in
      done(true)
      slept.append(tabID)
    }
    let fresh: @MainActor () -> [SleepingTabScheduler.Candidate] = { [candidate] }
    let onSlept: @MainActor (UUID) -> Void = { _ in }

    scheduler.consider(
      [candidate], now: Date(timeIntervalSince1970: 1_800_000_000), sleeping: [], urgent: true,
      probe: probe, evaluate: evaluate, sleep: sleep, fresh: fresh, onSlept: onSlept)
    #expect(slept.isEmpty)

    scheduler.apply(
      state: "active", audible: false, capturing: false, id: id, store: BrowserStore())
    scheduler.consider(
      [candidate], now: Date(timeIntervalSince1970: 1_800_000_001), sleeping: [], urgent: true,
      probe: probe, evaluate: evaluate, sleep: sleep, fresh: fresh, onSlept: onSlept)

    #expect(slept == [id])
  }

  @Test func warningMemoryPressureEvictsQuarterOfLiveTabsOldestFirst() {
    let visible = SleepingTabScheduler.Candidate(
      id: UUID(), host: "active.example", isPinned: false, keepAlive: false,
      isVisible: true, isPrivateActive: false, isPlaying: false, isCapturing: false,
      hasInspector: false, hasDeveloperTools: false, hasAgentConnection: false,
      profileIsDownloading: false, isLive: true)
    let background = (0..<39).map { index in
      SleepingTabScheduler.Candidate(
        id: UUID(), host: "tab-\(index).example", isPinned: false, keepAlive: false,
        isVisible: false, isPrivateActive: false, isPlaying: false, isCapturing: false,
        hasInspector: false, hasDeveloperTools: false, hasAgentConnection: false,
        profileIsDownloading: false, isLive: true)
    }
    let candidates = [visible] + background
    let scheduler = SleepingTabScheduler()
    scheduler.capability = .capable
    scheduler.policy = { SleepingTabsPolicy(timeout: 300) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var slept: [UUID] = []
    let probe: @MainActor (UUID, @MainActor (Bool) -> Void) -> Void = { _, done in done(true) }
    let evaluate: @MainActor (UUID, @MainActor (String?) -> Void) -> Void = {
      _, done in done("{\"edited\":false}")
    }
    let sleep: @MainActor (UUID, String, @MainActor (Bool) -> Void) -> Void = { id, _, done in
      slept.append(id)
      done(true)
    }

    scheduler.consider(
      candidates, now: now, sleeping: [], urgent: false, probe: probe, evaluate: evaluate,
      sleep: sleep, fresh: { candidates }, onSlept: { _ in })
    scheduler.consider(
      candidates, now: now.addingTimeInterval(1), sleeping: [], urgent: true, pressure: .warning,
      probe: probe, evaluate: evaluate, sleep: sleep, fresh: { candidates }, onSlept: { _ in })

    #expect(slept == background.prefix(10).map(\.id))
  }

  @Test func criticalMemoryPressureEvictsAllEligibleLiveTabsAndSurvivesProbeWarning() {
    let visible = SleepingTabScheduler.Candidate(
      id: UUID(), host: "active.example", isPinned: false, keepAlive: false,
      isVisible: true, isPrivateActive: false, isPlaying: false, isCapturing: false,
      hasInspector: false, hasDeveloperTools: false, hasAgentConnection: false,
      profileIsDownloading: false, isLive: true)
    let background = (0..<24).map { index in
      SleepingTabScheduler.Candidate(
        id: UUID(), host: "tab-\(index).example", isPinned: false, keepAlive: false,
        isVisible: false, isPrivateActive: false, isPlaying: false, isCapturing: false,
        hasInspector: false, hasDeveloperTools: false, hasAgentConnection: false,
        profileIsDownloading: false, isLive: true)
    }
    let candidates = [visible] + background
    let scheduler = SleepingTabScheduler()
    scheduler.policy = { SleepingTabsPolicy(timeout: 300) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var heldProbe: (@MainActor (Bool) -> Void)?
    var slept: [UUID] = []
    let probe: @MainActor (UUID, @escaping @MainActor (Bool) -> Void) -> Void = { _, done in
      heldProbe = done
    }
    let evaluate: @MainActor (UUID, @MainActor (String?) -> Void) -> Void = {
      _, done in done("{\"edited\":false}")
    }
    let sleep: @MainActor (UUID, String, @MainActor (Bool) -> Void) -> Void = { id, _, done in
      slept.append(id)
      done(true)
    }

    scheduler.consider(
      candidates, now: now, sleeping: [], urgent: true, pressure: .critical, probe: probe,
      evaluate: evaluate, sleep: sleep, fresh: { candidates }, onSlept: { _ in })
    scheduler.consider(
      candidates, now: now.addingTimeInterval(1), sleeping: [], urgent: true, pressure: .warning,
      probe: probe, evaluate: evaluate, sleep: sleep, fresh: { candidates }, onSlept: { _ in })
    #expect(slept.isEmpty)

    heldProbe?(true)
    #expect(slept == background.map(\.id))
  }

  @Test func prunedPendingSleepAndFreezeCompletionsStillRecordResults() {
    let sleepID = UUID()
    let freezeID = UUID()
    let sleepCandidate = SleepingTabScheduler.Candidate(
      id: sleepID, host: "sleep.example", isPinned: false, keepAlive: false,
      isVisible: false, isPrivateActive: false, isPlaying: false, isCapturing: false,
      hasInspector: false, hasDeveloperTools: false, hasAgentConnection: false,
      profileIsDownloading: false, isLive: true)
    let freezeCandidate = SleepingTabScheduler.Candidate(
      id: freezeID, host: "freeze.example", isPinned: false, keepAlive: false,
      isVisible: false, isPrivateActive: false, isPlaying: false, isCapturing: false,
      hasInspector: false, hasDeveloperTools: false, hasAgentConnection: false,
      profileIsDownloading: false, isLive: true)
    let scheduler = SleepingTabScheduler()
    scheduler.capability = .capable
    scheduler.policy = { SleepingTabsPolicy(timeout: 10) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var heldSleep: (@MainActor (Bool) -> Void)?
    var heldFreeze: (@MainActor (Bool) -> Void)?
    var sleptCallbacks: [UUID] = []
    let probe: @MainActor (UUID, @MainActor (Bool) -> Void) -> Void = { _, done in done(true) }
    let evaluate: @MainActor (UUID, @MainActor (String?) -> Void) -> Void = {
      _, done in done("{\"edited\":false}")
    }

    scheduler.consider(
      [sleepCandidate], now: now, sleeping: [], urgent: true, pressure: .warning, probe: probe,
      evaluate: evaluate,
      sleep: { _, _, done in heldSleep = done },
      fresh: { [sleepCandidate] },
      onSlept: { sleptCallbacks.append($0) })
    #expect(heldSleep != nil)

    // Advance beyond pendingTimeout so the in-flight token is pruned before completion arrives.
    scheduler.consider(
      [sleepCandidate], now: now.addingTimeInterval(SleepingTabScheduler.pendingTimeout + 1),
      sleeping: [sleepID], urgent: false, probe: probe, evaluate: evaluate,
      sleep: { _, _, _ in }, fresh: { [sleepCandidate] }, onSlept: { _ in })
    heldSleep?(true)
    #expect(sleptCallbacks == [sleepID])

    _ = scheduler.freezableCandidates([freezeCandidate], now: now, sleeping: [])
    let freezeAt = now.addingTimeInterval(SleepingTabsPolicy.defaultFreezeTimeout + 1)
    scheduler.freeze(
      [freezeCandidate], now: freezeAt, sleeping: [], evaluate: evaluate,
      freeze: { _, done in heldFreeze = done },
      fresh: { [freezeCandidate] })
    #expect(heldFreeze != nil)

    let afterPrune = freezeAt.addingTimeInterval(SleepingTabScheduler.pendingTimeout + 1)
    _ = scheduler.freezableCandidates([freezeCandidate], now: afterPrune, sleeping: [freezeID])
    heldFreeze?(true)
    #expect(
      scheduler.freezableCandidates(
        [freezeCandidate], now: afterPrune.addingTimeInterval(1), sleeping: []
      ).isEmpty)
  }
}
