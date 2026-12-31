// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

/// Decides which live tabs to discard. One scheduler per window, including a private window.
@MainActor
final class SleepingTabScheduler {
  enum Capability {
    case unknown
    case probing
    case capable
  }

  struct Debugging {
    let inspector: Bool
    let tools: Bool
    let agent: Bool
    let developmentModeEnabled: Bool

    init(
      inspector: Bool, tools: Bool, agent: Bool,
      developmentModeEnabled: Bool = DevelopmentModePreference.isEnabled
    ) {
      self.inspector = inspector
      self.tools = tools
      self.agent = agent
      self.developmentModeEnabled = developmentModeEnabled
    }

    func keepsAwake(_ tab: BrowserTab) -> Bool {
      inspector || tools || agent || NavigationInput.isDevToolsFrontendURL(tab.url)
        || (developmentModeEnabled && DevelopmentPage.detect(url: tab.url).isDevelopmentPage)
    }
  }

  enum MemoryPressureLevel: Equatable, Sendable {
    case warning
    case critical
  }

  private struct PendingOperation {
    var token: UInt64
    var startedAt: Date
  }

  static let pendingTimeout: TimeInterval = 60

  struct Candidate: Equatable, Sendable {
    var id: UUID
    var host: String
    var isPinned: Bool
    var keepAlive: Bool
    var isVisible: Bool
    var isPrivateActive: Bool
    var isPlaying: Bool
    var isCapturing: Bool
    var hasInspector: Bool
    var hasDeveloperTools: Bool
    var hasAgentConnection: Bool
    var profileIsDownloading: Bool
    var isLive: Bool
  }

  var capability: Capability = .unknown
  var hardware: @MainActor () -> HardwarePerformanceProfile = { .current }
  var policy: @MainActor () -> SleepingTabsPolicy = { SleepingTabPreferences.policy() }
  var automaticTimeout: @MainActor () -> Bool = {
    UserDefaults.standard.object(forKey: SleepingTabPreferences.timeoutMinutesKey) == nil
  }

  private func effectivePolicy() -> SleepingTabsPolicy {
    var rules = policy()
    if rules.timeout == SleepingTabsPolicy.defaultTimeout && automaticTimeout() {
      rules.timeout = hardware().discardTimeout
    }
    return rules
  }

  private var inactiveSince: [UUID: Date] = [:]
  private var freezeInactiveSince: [UUID: Date] = [:]
  private var frozen: Set<UUID> = []
  private var pending: [UUID: PendingOperation] = [:]
  private var nextPendingToken: UInt64 = 0
  private var audible: [UUID: Bool] = [:]
  private var capturing: [UUID: Bool] = [:]
  private var urgentPendingLevel: MemoryPressureLevel?
  private var deferredProbeCandidates: [Candidate]?
  private var deferredProbeNow: Date?

  func forgetAll() {
    inactiveSince.removeAll()
    freezeInactiveSince.removeAll()
    frozen.removeAll()
    pending.removeAll()
    audible.removeAll()
    capturing.removeAll()
    clearDeferredProbeRequest()
  }

  func forget(_ id: UUID) {
    inactiveSince[id] = nil
    freezeInactiveSince[id] = nil
    frozen.remove(id)
    pending.removeValue(forKey: id)
    audible[id] = nil
    capturing[id] = nil
  }

  func isAudible(_ id: UUID) -> Bool {
    audible[id] == true
  }

  func noteSignal(_ id: UUID, audible isAudible: Bool, capturing isCapturing: Bool) {
    audible[id] = isAudible
    capturing[id] = isCapturing
  }

  func apply(
    state: String, audible isAudible: Bool, capturing isCapturing: Bool, id: UUID,
    store: BrowserStore, wakeIfDebugging: (BrowserTab) -> Bool = { _ in false }
  ) {
    guard let tab = store.session.page(forTabID: id)?.tab else {
      forget(id)
      store.noteTabAwake(id)
      return
    }
    noteSignal(id, audible: isAudible, capturing: isCapturing)
    // Tools may attach while Chromium is processing an earlier request.
    let waking = (state == "discarded" || state == "frozen") && wakeIfDebugging(tab)
    if state == "active" || isAudible || isCapturing || waking {
      inactiveSince[id] = nil
      freezeInactiveSince[id] = nil
      frozen.remove(id)
      store.noteTabAwake(id)
      return
    }
    if state == "frozen" {
      noteFrozen(id, store: store)
    } else if state == "discarded" {
      noteDiscarded(id, store: store)
    }
  }

  /// A frozen tab still holds its memory, so it stays awake in the store and remains a
  /// discard candidate. Only the freeze bookkeeping changes.
  private func noteFrozen(_ id: UUID, store: BrowserStore) {
    frozen.insert(id)
    store.noteTabAwake(id)
  }

  private func noteDiscarded(_ id: UUID, store: BrowserStore) {
    frozen.remove(id)
    let onScreen =
      store.session.selectedPage?.tab.id == id || store.visiblePageIDs.contains(id)
    if onScreen {
      store.noteTabAwake(id)
      return
    }
    store.noteTabSleeping(id)
  }

  func consider(
    _ candidates: [Candidate], now: Date, sleeping: Set<UUID>, urgent: Bool,
    pressure: MemoryPressureLevel = .warning,
    probe: @escaping @MainActor (UUID, @escaping @MainActor (Bool) -> Void) -> Void,
    evaluate: @escaping @MainActor (UUID, @escaping @MainActor (String?) -> Void) -> Void,
    sleep: @escaping @MainActor (UUID, String, @escaping @MainActor (Bool) -> Void) -> Void,
    fresh: @escaping @MainActor () -> [Candidate],
    onSlept: @escaping @MainActor (UUID) -> Void
  ) {
    pruneStalePending(now: now)
    if urgent, urgentPendingLevel != .critical {
      urgentPendingLevel = pressure
    }
    let rules = effectivePolicy()
    if !rules.enabled {
      inactiveSince.removeAll()
      return
    }
    guard let sample = candidates.first(where: \.isLive)?.id else {
      inactiveSince.removeAll()
      return
    }
    switch capability {
    case .unknown:
      _ = stamped(candidates, now: now, rules: rules)
      rememberProbeRequest(candidates, now: now)
      capability = .probing
      probe(sample) { [weak self] capable in
        guard let self else { return }
        guard capable else {
          self.capability = .unknown
          self.clearDeferredProbeRequest()
          return
        }
        self.capability = .capable
        let deferred = self.takeDeferredProbeRequest(
          fallbackCandidates: candidates, fallbackNow: now)
        let pendingPressure = self.urgentPendingLevel
        self.urgentPendingLevel = nil
        if let pendingPressure {
          self.consider(
            deferred.candidates, now: deferred.now, sleeping: sleeping, urgent: true,
            pressure: pendingPressure, probe: probe, evaluate: evaluate, sleep: sleep,
            fresh: fresh, onSlept: onSlept)
        }
        self.consider(
          deferred.candidates, now: deferred.now, sleeping: sleeping, urgent: false, probe: probe,
          evaluate: evaluate, sleep: sleep, fresh: fresh, onSlept: onSlept)
      }
    case .probing:
      rememberProbeRequest(candidates, now: now)
      return
    case .capable:
      if urgent { urgentPendingLevel = nil }
      requestSleep(
        candidates, now: now, sleeping: sleeping, urgent: urgent, pressure: pressure, rules: rules,
        evaluate: evaluate, sleep: sleep, fresh: fresh, onSlept: onSlept)
    }
  }

  private func rememberProbeRequest(_ candidates: [Candidate], now: Date) {
    deferredProbeCandidates = candidates
    if deferredProbeNow.map({ now > $0 }) ?? true {
      deferredProbeNow = now
    }
  }

  private func takeDeferredProbeRequest(
    fallbackCandidates: [Candidate], fallbackNow: Date
  ) -> (candidates: [Candidate], now: Date) {
    defer { clearDeferredProbeRequest() }
    return (
      deferredProbeCandidates ?? fallbackCandidates,
      deferredProbeNow ?? fallbackNow
    )
  }

  private func clearDeferredProbeRequest() {
    deferredProbeCandidates = nil
    deferredProbeNow = nil
  }

  private func requestSleep(
    _ candidates: [Candidate], now: Date, sleeping: Set<UUID>, urgent: Bool,
    pressure: MemoryPressureLevel, rules: SleepingTabsPolicy,
    evaluate: @escaping @MainActor (UUID, @escaping @MainActor (String?) -> Void) -> Void,
    sleep: @escaping @MainActor (UUID, String, @escaping @MainActor (Bool) -> Void) -> Void,
    fresh: @escaping @MainActor () -> [Candidate],
    onSlept: @escaping @MainActor (UUID) -> Void
  ) {
    let reason = urgent ? "urgent" : "proactive"
    let selected = choices(
      candidates, now: now, sleeping: sleeping, urgent: urgent, pressure: pressure, rules: rules)
    for id in selected {
      let evalToken = beginPending(id, now: now)
      evaluate(id) { [weak self] result in
        guard let self, self.finishPending(id, token: evalToken) else { return }
        guard SleepingFormSignal.edited(result) == false else { return }
        guard self.stillWants(id, now: now, urgent: urgent, sleeping: sleeping, fresh: fresh) else {
          return
        }
        let sleepToken = self.beginPending(id, now: now)
        sleep(id, reason) { [weak self] accepted in
          guard let self else { return }
          self.finishPending(id, token: sleepToken)
          // The tab can close while the discard is in flight. Marking it then
          // would put a dead id back into the sleeping set.
          guard accepted, fresh().contains(where: { $0.id == id }) else { return }
          self.inactiveSince[id] = nil
          onSlept(id)
        }
      }
    }
  }

  private func stillWants(
    _ id: UUID, now: Date, urgent: Bool, sleeping: Set<UUID>, fresh: @MainActor () -> [Candidate]
  ) -> Bool {
    let rules = effectivePolicy()
    let candidates = fresh()
    guard rules.enabled, let candidate = candidates.first(where: { $0.id == id && $0.isLive })
    else { return false }
    let facts = makeFacts(candidate, lastActive: inactiveSince[id] ?? now)
    if rules.isExempt(facts) { return false }
    if urgent || rules.isIdle(facts, now: now) { return true }
    let profile = hardware()
    return automaticTimeout() && now.timeIntervalSince(facts.lastActive) >= profile.freezeTimeout
      && candidates.lazy.filter { $0.isLive && !sleeping.contains($0.id) }.count
        > profile.liveTabLimit
  }

  private func choices(
    _ candidates: [Candidate], now: Date, sleeping: Set<UUID>, urgent: Bool,
    pressure: MemoryPressureLevel, rules: SleepingTabsPolicy
  ) -> [UUID] {
    let facts = stamped(candidates, now: now, rules: rules)
    let awake = facts.filter { !sleeping.contains($0.id) && pending[$0.id] == nil }
    if urgent {
      let available = rules.memoryPressureTabs(awake)
      switch pressure {
      case .critical:
        return available
      case .warning:
        let limit = max(SleepingTabsPolicy.memoryPressureLimit, facts.count / 4)
        return Array(available.prefix(limit))
      }
    }
    let idle = rules.idleTabs(awake, now: now)
    let profile = hardware()
    let excess = awake.count - idle.count - profile.liveTabLimit
    guard excess > 0, automaticTimeout() else { return idle }
    // Give recent tabs a grace period. Trim only the excess, oldest first, in bounded batches.
    let eligible = awake.filter {
      let age = now.timeIntervalSince($0.lastActive)
      return age >= profile.freezeTimeout && age < rules.timeout
    }
    return idle
      + rules.memoryPressureTabs(eligible).prefix(
        min(excess, SleepingTabsPolicy.memoryPressureLimit))
  }

  static func candidates(
    in store: BrowserStore, liveTabs: Set<UUID>,
    isPlaying: (UUID) -> Bool, isCapturing: (UUID) -> Bool,
    debugging: (UUID) -> Debugging,
    profileIsDownloading: (UUID) -> Bool,
    liveOnly: Bool = false
  ) -> [Candidate] {
    if liveOnly && liveTabs.isEmpty { return [] }
    let visible = store.visiblePageIDs
    let selected = store.session.selectedPage?.tab.id
    var seen: Set<UUID> = []
    var candidates: [Candidate] = []
    if liveOnly {
      seen.reserveCapacity(liveTabs.count)
      candidates.reserveCapacity(liveTabs.count)
    }

    func appendIfNeeded(_ tab: BrowserTab) {
      let isLive = liveTabs.contains(tab.id)
      if liveOnly && !isLive { return }
      guard seen.insert(tab.id).inserted else { return }
      let debug = debugging(tab.id)
      candidates.append(
        Candidate(
          id: tab.id, host: tab.url.host() ?? "", isPinned: tab.isPinned,
          // Waking opens the address again, which a temporary page does not allow.
          keepAlive: tab.keepAlive || NavigationInput.isTemporaryPageURL(tab.url)
            || debug.keepsAwake(tab),
          isVisible: visible.contains(tab.id),
          isPrivateActive: store.isPrivate && tab.id == selected, isPlaying: isPlaying(tab.id),
          isCapturing: isCapturing(tab.id), hasInspector: debug.inspector,
          hasDeveloperTools: debug.tools, hasAgentConnection: debug.agent,
          profileIsDownloading: profileIsDownloading(tab.id),
          isLive: isLive))
    }

    for space in store.session.spaces {
      for tab in space.tabs {
        appendIfNeeded(tab)
        if liveOnly && seen.count == liveTabs.count { return candidates }
      }
    }
    for page in store.session.favoritePages {
      appendIfNeeded(page.tab)
      if liveOnly && seen.count == liveTabs.count { return candidates }
    }
    return candidates
  }

  /// Freezes idle tabs that Chromium may pause. A tab freezes only after its form check
  /// answers "not edited"; a missing answer keeps it running, like sleeping does.
  func freeze(
    _ candidates: [Candidate], now: Date, sleeping: Set<UUID>,
    evaluate: @escaping @MainActor (UUID, @escaping @MainActor (String?) -> Void) -> Void,
    freeze: @escaping @MainActor (UUID, @escaping @MainActor (Bool) -> Void) -> Void,
    fresh: @escaping @MainActor () -> [Candidate]
  ) {
    guard capability == .capable else { return }
    pruneStalePending(now: now)
    for id in freezableCandidates(candidates, now: now, sleeping: sleeping) {
      let evalToken = beginPending(id, now: now)
      evaluate(id) { [weak self] result in
        guard let self, self.finishPending(id, token: evalToken) else { return }
        guard SleepingFormSignal.edited(result) == false, self.stillFreezable(id, fresh: fresh)
        else { return }
        let freezeToken = self.beginPending(id, now: now)
        freeze(id) { [weak self] accepted in
          guard let self else { return }
          self.finishPending(id, token: freezeToken)
          guard accepted, fresh().contains(where: { $0.id == id && $0.isLive }) else { return }
          self.frozen.insert(id)
        }
      }
    }
  }

  func freezableCandidates(
    _ candidates: [Candidate], now: Date, sleeping: Set<UUID>
  ) -> [UUID] {
    pruneStalePending(now: now)
    let rules = effectivePolicy()
    if !rules.enabled {
      freezeInactiveSince.removeAll()
      frozen.removeAll()
      return []
    }
    var liveIDs: Set<UUID> = []
    liveIDs.reserveCapacity(candidates.count)
    var facts: [SleepingTabFacts] = []
    facts.reserveCapacity(candidates.count)
    for candidate in candidates where candidate.isLive {
      liveIDs.insert(candidate.id)
      let stamp = freezeInactiveSince[candidate.id] ?? now
      let item = makeFacts(candidate, lastActive: stamp)
      if rules.isExempt(item) {
        freezeInactiveSince[candidate.id] = nil
        frozen.remove(candidate.id)
      } else {
        freezeInactiveSince[candidate.id] = stamp
        facts.append(item)
      }
    }
    if !freezeInactiveSince.isEmpty {
      freezeInactiveSince = freezeInactiveSince.filter { liveIDs.contains($0.key) }
    }
    if !frozen.isEmpty {
      frozen.formIntersection(liveIDs)
    }
    let timeout = min(hardware().freezeTimeout, rules.timeout)
    return rules.freezableTabs(facts, now: now, freezeTimeout: timeout).filter {
      !sleeping.contains($0) && pending[$0] == nil && !frozen.contains($0)
    }
  }

  private func stillFreezable(_ id: UUID, fresh: @MainActor () -> [Candidate]) -> Bool {
    let rules = effectivePolicy()
    guard rules.enabled, let candidate = fresh().first(where: { $0.id == id && $0.isLive })
    else { return false }
    return !rules.isExempt(makeFacts(candidate, lastActive: .distantPast))
  }

  private func stamped(
    _ candidates: [Candidate], now: Date, rules: SleepingTabsPolicy
  ) -> [SleepingTabFacts] {
    var liveIDs: Set<UUID> = []
    liveIDs.reserveCapacity(candidates.count)
    var facts: [SleepingTabFacts] = []
    facts.reserveCapacity(candidates.count)
    for candidate in candidates where candidate.isLive {
      liveIDs.insert(candidate.id)
      let stamp = inactiveSince[candidate.id] ?? now
      let item = makeFacts(candidate, lastActive: stamp)
      if rules.isExempt(item) {
        inactiveSince[candidate.id] = nil
      } else {
        inactiveSince[candidate.id] = stamp
      }
      facts.append(item)
    }
    if !inactiveSince.isEmpty {
      inactiveSince = inactiveSince.filter { liveIDs.contains($0.key) }
    }
    return facts
  }

  private func beginPending(_ id: UUID, now: Date) -> UInt64 {
    nextPendingToken &+= 1
    let token = nextPendingToken
    pending[id] = PendingOperation(token: token, startedAt: now)
    return token
  }

  @discardableResult
  private func finishPending(_ id: UUID, token: UInt64) -> Bool {
    guard pending[id]?.token == token else { return false }
    pending.removeValue(forKey: id)
    return true
  }

  private func pruneStalePending(now: Date) {
    guard !pending.isEmpty else { return }
    pending = pending.filter { _, operation in
      abs(now.timeIntervalSince(operation.startedAt)) < Self.pendingTimeout
    }
  }

  private func makeFacts(_ candidate: Candidate, lastActive: Date) -> SleepingTabFacts {
    SleepingTabFacts(
      id: candidate.id, host: candidate.host, isPinned: candidate.isPinned,
      keepAlive: candidate.keepAlive, isVisible: candidate.isVisible,
      isPrivateActive: candidate.isPrivateActive,
      isPlaying: candidate.isPlaying || audible[candidate.id] == true,
      isCapturing: candidate.isCapturing || capturing[candidate.id] == true,
      formEdited: false, hasInspector: candidate.hasInspector,
      hasDeveloperTools: candidate.hasDeveloperTools,
      hasAgentConnection: candidate.hasAgentConnection,
      profileIsDownloading: candidate.profileIsDownloading, lastActive: lastActive)
  }
}
