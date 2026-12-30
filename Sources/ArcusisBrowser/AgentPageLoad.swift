// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import Foundation
  import Observation
  import ShaarAgentProtocol

  struct AgentLoadOptions {
    enum Milestone: String {
      case load
      case domContentLoaded = "domcontentloaded"
      case none
    }

    let timeout: Duration
    let until: Milestone
  }

  extension AgentRequest {
    var patience: AgentLoadOptions {
      AgentLoadOptions(
        timeout: .milliseconds(min(max(number("timeout") ?? 30_000, 0), 600_000)),
        until: text("waitUntil").flatMap(AgentLoadOptions.Milestone.init) ?? .load)
    }
  }

  @MainActor
  enum AgentPatience {
    private enum Wake {
      case change, timer
    }

    /// Wake on observable changes and at the navigation grace period. Keep checking
    /// native window ownership and closure, which do not publish changes.
    static func wait(
      _ patience: Duration, beginning: ContinuousClock.Instant? = nil,
      until isSo: @MainActor () throws -> Bool
    ) async throws -> Bool {
      try Task.checkCancellation()
      let end = ContinuousClock.now + patience
      // Most page commands find an already loaded tab. Avoid creating an observer for them.
      if beginning == nil, try isSo() { return true }
      let (changes, signal) = AsyncStream<Wake>.makeStream()
      defer { signal.finish() }

      // Observation fires before the write. Re-read on the main actor after the mutation.
      func observe() throws -> Bool {
        let result = withObservationTracking {
          Result { try isSo() }
        } onChange: {
          signal.yield(.change)
        }
        return try result.get()
      }

      if try observe() { return true }
      guard .now < end else { return false }
      let timer = Task {
        var backoff = AgentPageWait.Backoff()
        while true {
          let now = ContinuousClock.now
          var next = now + backoff.next()
          if let beginning, beginning > now { next = min(next, beginning) }
          guard next < end else { break }
          try await Task.sleep(until: next)
          signal.yield(.timer)
        }
        try await Task.sleep(until: end)
        signal.finish()
      }
      defer { timer.cancel() }
      for await wake in changes {
        try Task.checkCancellation()
        // Timer wakes leave the current registration in place.
        if try (wake == .change ? observe() : isSo()) { return true }
        if .now >= end { return false }
      }
      try Task.checkCancellation()
      return try isSo()
    }

    /// Shares one observation registration and one timer across all concurrent waiters on the same
    /// engine so 50 simultaneous reloads do not trigger an O(N^2) observation storm on MainActor.
    static func wait(
      _ patience: Duration, on engine: BrowserEngine, beginning: ContinuousClock.Instant? = nil,
      pollInterval: Duration? = nil, until isSo: @escaping @MainActor () throws -> Bool
    ) async throws -> Bool {
      try Task.checkCancellation()
      let end = ContinuousClock.now + patience
      if try isSo() { return true }
      guard .now < end else { return false }
      return try await AgentEngineWaiters.shared(for: engine).wait(
        until: end, beginning: beginning, pollInterval: pollInterval, predicate: isSo)
    }
  }

  /// Coalesces observation wakes and fallback timers for all agent waiters sharing one engine.
  @MainActor
  final class AgentEngineWaiters {
    static func shared(for engine: BrowserEngine) -> AgentEngineWaiters {
      if let existing = engine.agentWaiters { return existing }
      let hub = AgentEngineWaiters(engine: engine)
      engine.agentWaiters = hub
      return hub
    }

    static func poke(_ engine: BrowserEngine) {
      engine.agentWaiters?.scheduleFlush()
    }

    /// Exposed for tests to verify observation coalescing.
    static func activeObservationCount(for engine: BrowserEngine) -> Int {
      engine.agentWaiters?.observationArmed == true ? 1 : 0
    }

    private final class Entry {
      let deadline: ContinuousClock.Instant
      let beginning: ContinuousClock.Instant?
      let pollInterval: Duration?
      let predicate: @MainActor () throws -> Bool
      let continuation = CancellableContinuation<Bool, any Error>()
      var backoff = AgentPageWait.Backoff()
      var nextPoll: ContinuousClock.Instant

      init(
        deadline: ContinuousClock.Instant, beginning: ContinuousClock.Instant?,
        pollInterval: Duration?, predicate: @escaping @MainActor () throws -> Bool
      ) {
        self.deadline = deadline
        self.beginning = beginning
        self.pollInterval = pollInterval
        self.predicate = predicate
        var initialBackoff = AgentPageWait.Backoff()
        let initialDelay: Duration
        if let pollInterval {
          initialDelay = pollInterval
        } else {
          initialDelay = initialBackoff.next()
        }
        self.backoff = initialBackoff
        let first = ContinuousClock.now + initialDelay
        nextPoll = beginning.map { min(first, $0) } ?? first
      }
    }

    private weak var engine: BrowserEngine?
    private var entries: [UUID: Entry] = [:]
    private var observationArmed = false
    private var flushScheduled = false
    private var timer: Task<Void, Never>?
    private var timerTarget: ContinuousClock.Instant?

    private init(engine: BrowserEngine) {
      self.engine = engine
    }

    func wait(
      until deadline: ContinuousClock.Instant, beginning: ContinuousClock.Instant?,
      pollInterval: Duration? = nil, predicate: @escaping @MainActor () throws -> Bool
    ) async throws -> Bool {
      let id = UUID()
      let entry = Entry(
        deadline: deadline, beginning: beginning, pollInterval: pollInterval, predicate: predicate)
      let cancelable = entry.continuation
      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          cancelable.install(continuation)
          guard !Task.isCancelled else { return }
          entries[id] = entry
          armObservationIfNeeded()
          rescheduleTimer()
        }
      } onCancel: {
        cancelable.resume(throwing: CancellationError())
        Task { @MainActor [weak self] in
          self?.cancel(id)
        }
      }
    }

    private func cancel(_ id: UUID) {
      guard entries.removeValue(forKey: id) != nil else { return }
      tearDownIfEmpty()
    }

    private func armObservationIfNeeded() {
      guard !observationArmed, !entries.isEmpty, let engine else { return }
      observationArmed = true
      withObservationTracking {
        _ = engine.isClosed
        _ = engine.pages.isEmpty
        _ = engine.webKitTabs.ids.isEmpty
        _ = engine.store?.rendererFailures.isEmpty
        _ = engine.store?.session
      } onChange: { [weak self] in
        Task { @MainActor [weak self] in
          guard let self else { return }
          self.observationArmed = false
          self.flush()
        }
      }
    }

    func scheduleFlush() {
      guard !flushScheduled, !entries.isEmpty else { return }
      flushScheduled = true
      Task { @MainActor [weak self] in
        self?.flush()
      }
    }

    private func flush() {
      flushScheduled = false
      guard !entries.isEmpty else {
        tearDownIfEmpty()
        return
      }
      armObservationIfNeeded()
      let now = ContinuousClock.now
      var finished: [(UUID, Result<Bool, any Error>)] = []
      for (id, entry) in entries {
        do {
          if try entry.predicate() {
            finished.append((id, .success(true)))
          } else if now >= entry.deadline {
            finished.append((id, .success(false)))
          } else if now >= entry.nextPoll {
            var next = now + (entry.pollInterval ?? entry.backoff.next())
            if let beginning = entry.beginning, beginning > now { next = min(next, beginning) }
            entry.nextPoll = min(next, entry.deadline)
          }
        } catch {
          finished.append((id, .failure(error)))
        }
      }
      for (id, result) in finished {
        guard let entry = entries.removeValue(forKey: id) else { continue }
        switch result {
        case .success(let value): entry.continuation.resume(returning: value)
        case .failure(let error): entry.continuation.resume(throwing: error)
        }
      }
      if entries.isEmpty {
        tearDownIfEmpty()
      } else {
        rescheduleTimer()
      }
    }

    private func rescheduleTimer() {
      guard !entries.isEmpty else {
        timer?.cancel()
        timer = nil
        timerTarget = nil
        return
      }
      var earliest = ContinuousClock.Instant.now + .seconds(600)
      for entry in entries.values {
        earliest = min(earliest, min(entry.nextPoll, entry.deadline))
      }
      if timer != nil, let timerTarget, earliest >= timerTarget { return }
      timer?.cancel()
      timerTarget = earliest
      timer = Task { @MainActor [weak self] in
        do {
          try await Task.sleep(until: earliest)
        } catch {
          return
        }
        guard let self else { return }
        self.timer = nil
        self.timerTarget = nil
        self.flush()
      }
    }

    func invalidate() {
      timer?.cancel()
      timer = nil
      timerTarget = nil
      observationArmed = false
      flushScheduled = false
      let pending = entries
      entries.removeAll()
      for entry in pending.values {
        entry.continuation.resume(returning: false)
      }
    }

    private func tearDownIfEmpty() {
      guard entries.isEmpty else { return }
      timer?.cancel()
      timer = nil
      timerTarget = nil
      observationArmed = false
      flushScheduled = false
      if engine?.agentWaiters === self {
        engine?.agentWaiters = nil
      }
    }
  }

  /// One loading of a page, from before it begins.
  @MainActor
  struct AgentPageLoad {
    private let engine: BrowserEngine
    private let tab: UUID
    private let documentBefore: UUID?
    private let crashBefore: UUID?
    private let urlBefore: URL?

    init(of tab: UUID, in engine: BrowserEngine) {
      self.engine = engine
      self.tab = tab
      documentBefore = engine.pages[tab]?.documentID
      crashBefore = engine.store?.rendererFailures[tab]?.id
      urlBefore = engine.store?.session.page(forTabID: tab)?.tab.url
    }

    /// A timeout returns the current state, even if the tab is still loading.
    func wait(_ options: AgentLoadOptions, beginningGrace: Duration = .seconds(1)) async throws {
      guard options.until != .none, options.timeout > .zero else { return }
      let beginning = ContinuousClock.now + beginningGrace
      var hasBegun = false
      let dom = DOMReadiness(deadline: .now + options.timeout)
      defer { dom.task?.cancel() }
      _ = try await AgentPatience.wait(options.timeout, on: engine, beginning: beginning) {
        if hasCrashed || !engine.holds(tab) { return true }
        guard let page = engine.pages[tab] else { return false }
        if page.loading {
          hasBegun = true
          guard options.until == .domContentLoaded, let document = page.documentID,
            document != documentBefore
          else { return false }
          return dom.isReady(document, in: engine, tab: tab)
        }
        return hasBegun || page.documentID != documentBefore || fragmentChanged || .now >= beginning
      }
    }

    private var fragmentChanged: Bool {
      guard let urlBefore, let url = engine.store?.session.page(forTabID: tab)?.tab.url,
        url != urlBefore
      else { return false }
      return url.absoluteString.prefix { $0 != "#" }
        == urlBefore.absoluteString.prefix { $0 != "#" }
    }

    private var hasCrashed: Bool {
      engine.store?.rendererFailures[tab].map { $0.id != crashBefore } ?? false
    }
  }

  /// Watch the latest committed Chromium document. If scripting is unavailable, the normal
  /// load, crash, tab removal and timeout signals still end the wait.
  @MainActor
  private final class DOMReadiness {
    var task: Task<Void, Never>?
    private var watching: UUID?
    private var ready: UUID?
    private let deadline: ContinuousClock.Instant

    init(deadline: ContinuousClock.Instant) { self.deadline = deadline }

    func isReady(_ document: UUID, in engine: BrowserEngine, tab: UUID) -> Bool {
      if watching != document, engine.webKitTabs.page(tab) == nil,
        engine.nativeFileTabs.page(tab) == nil,
        let profile = engine.store?.session.profileID(forTabID: tab)
      {
        watching = document
        task?.cancel()
        let target = AgentEngineTarget(
          tabID: tab.uuidString, profileID: profile.uuidString, windowID: engine.windowID)
        let page = AgentPageInput(
          engine: ChromiumAgentEngine(runtime: engine.runtime), target: target)
        task = Task { [weak self, weak engine, deadline] in
          do {
            try await page.waitForScript(until: deadline, Self.script)
            try Task.checkCancellation()
            self?.ready = document
            if let engine { AgentEngineWaiters.poke(engine) }
          } catch {
            // Cancellation or a permanent scripting error leaves the normal load signals.
          }
        }
      }
      return ready == document
    }

    // "interactive" can precede deferred scripts and DOMContentLoaded.
    // Bound the renderer's listener too. Cancelling the Swift task only stops waiting for CDP.
    private static func script(timeout: Int) -> String {
      """
      document.readyState === 'complete' ||
        performance.getEntriesByType('navigation')[0]?.domContentLoadedEventStart > 0 ||
        new Promise(resolve => {
          const ready = () => { clearTimeout(timer); resolve(true); };
          const timer = setTimeout(() => {
            document.removeEventListener('DOMContentLoaded', ready);
            resolve(false);
          }, \(timeout));
          document.addEventListener('DOMContentLoaded', ready, {once: true});
        })
      """
    }
  }
#endif
