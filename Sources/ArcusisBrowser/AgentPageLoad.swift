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

    /// Navigation has observable state and one grace period. Other callers also check things
    /// like native window ownership and liveTabs, which do not publish changes.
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
        if let beginning {
          if beginning < end {
            try await Task.sleep(until: beginning)
            signal.yield(.timer)
          }
        } else {
          var backoff = AgentPageWait.Backoff()
          while true {
            let next = ContinuousClock.now + backoff.next()
            guard next < end else { break }
            try await Task.sleep(until: next)
            signal.yield(.timer)
          }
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

    /// For a tab that was just opened and may have begun already.
    init(ofNew tab: UUID, in engine: BrowserEngine) {
      self.engine = engine
      self.tab = tab
      documentBefore = nil
      crashBefore = nil
      urlBefore = nil
    }

    /// A timeout returns the current state, even if the tab is still loading.
    func wait(_ options: AgentLoadOptions) async throws {
      guard options.until != .none, options.timeout > .zero else { return }
      let beginning = ContinuousClock.now + .seconds(1)
      var hasBegun = false
      let dom = DOMReadiness(deadline: .now + options.timeout)
      defer { dom.task?.cancel() }
      _ = try await AgentPatience.wait(options.timeout, beginning: beginning) {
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

  /// Ask once per committed Chromium document. If scripting is unavailable, the normal
  /// load, crash, tab removal and timeout signals still end the wait.
  @MainActor @Observable
  private final class DOMReadiness {
    @ObservationIgnored var task: Task<Void, Never>?
    @ObservationIgnored private var watching: UUID?
    private var ready: UUID?
    private let deadline: ContinuousClock.Instant

    init(deadline: ContinuousClock.Instant) { self.deadline = deadline }

    func isReady(_ document: UUID, in engine: BrowserEngine, tab: UUID) -> Bool {
      if watching != document, engine.webKitTabs.page(tab) == nil,
        let profile = engine.store?.session.profileID(forTabID: tab)
      {
        watching = document
        task?.cancel()
        let target = AgentEngineTarget(
          tabID: tab.uuidString, profileID: profile.uuidString, windowID: engine.windowID)
        let page = AgentPageInput(
          engine: ChromiumAgentEngine(runtime: engine.runtime), target: target)
        let remaining = max(1, Int((deadline - .now) / .milliseconds(1)))
        task = Task { [weak self] in
          if (try? await page.run(Self.script(timeout: remaining))) == true, !Task.isCancelled {
            self?.ready = document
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
