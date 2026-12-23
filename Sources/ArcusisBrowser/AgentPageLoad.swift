// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import Foundation
  import ShaarAgentProtocol

  extension AgentRequest {
    /// How long to wait for a page at most.
    var patience: Duration {
      .milliseconds(min(max(number("timeout") ?? 30_000, 0), 600_000))
    }
  }

  @MainActor
  enum AgentPatience {
    /// Looks until something is so. False if the time is up.
    static func wait(
      _ patience: Duration, until isSo: @MainActor () throws -> Bool
    ) async throws -> Bool {
      let end = ContinuousClock.now + patience
      while !(try isSo()) {
        guard .now < end else { return false }
        try await Task.sleep(for: .milliseconds(50))
      }
      return true
    }
  }

  /// One loading of a page, from before it begins.
  @MainActor
  struct AgentPageLoad {
    /// A jump inside a page loads nothing. After this time nothing will begin any more.
    private static let beginning = Duration.seconds(1)

    private let engine: BrowserEngine
    private let tab: UUID
    private let documentBefore: UUID?
    private let crashBefore: UUID?

    init(of tab: UUID, in engine: BrowserEngine) {
      self.engine = engine
      self.tab = tab
      documentBefore = engine.pages[tab]?.documentID
      crashBefore = engine.store?.rendererFailures[tab]?.id
    }

    /// For a tab that was just opened and may have begun already.
    init(ofNew tab: UUID, in engine: BrowserEngine) {
      self.engine = engine
      self.tab = tab
      documentBefore = nil
      crashBefore = nil
    }

    /// Waits until the page is loaded or the tab leaves the window. After the time is up it may
    /// still load.
    func wait(_ patience: Duration) async throws {
      let start = ContinuousClock.now
      var hasBegun = false
      _ = try await AgentPatience.wait(patience) {
        if hasCrashed || !engine.holds(tab) { return true }
        guard let page = engine.pages[tab] else { return false }
        if page.loading { hasBegun = true }
        guard !page.loading else { return false }
        return hasBegun || page.documentID != documentBefore || .now > start + Self.beginning
      }
    }

    private var hasCrashed: Bool {
      engine.store?.rendererFailures[tab].map { $0.id != crashBefore } ?? false
    }
  }
#endif
