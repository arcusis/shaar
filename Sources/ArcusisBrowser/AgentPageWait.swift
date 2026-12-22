// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  /// What an agent can wait for in a tab.
  enum AgentWaitCondition: Equatable, Sendable {
    /// Exactly these words, as a snapshot would show them.
    case text(String)
    /// A part of the address, as a snapshot would show it.
    case address(String)
    case loaded
  }

  /// Waits until a page is as an agent wants it. It tells an agent no more than a snapshot does.
  /// Otherwise the agent could find out a secret by asking for one letter after the other.
  @MainActor
  struct AgentPageWait {
    struct Tab: Equatable, Sendable {
      let address: String
      let isLoading: Bool
    }

    static let pause = Duration.milliseconds(250)

    let condition: AgentWaitCondition
    let timeout: Duration

    init(for condition: AgentWaitCondition, milliseconds: Int = 10_000) throws(AgentControlError) {
      switch condition {
      case .text(let text) where AgentPage.clean(text).isEmpty,
        .address(let text) where text.isEmpty:
        throw AgentControlError(.invalidArgument, "There is nothing to wait for.")
      case .address(let part) where part.contains(where: { "?#".contains($0) }):
        throw AgentControlError(
          .invalidArgument, "Only the part of an address before ? and # can be waited for.")
      default: break
      }
      self.condition = condition
      timeout = .milliseconds(min(max(milliseconds, 0), AgentMethod.longestWaitMilliseconds))
    }

    /// Returns how long it took. `tab` and `read` have to refuse what the agent may not see.
    func run(
      clock: some Clock<Duration> = ContinuousClock(),
      tab: () async throws -> Tab, read: () async throws -> AgentPage
    ) async throws -> Duration {
      let start = clock.now
      while true {
        try Task.checkCancellation()
        if try await isMet(tab, read) { return start.duration(to: clock.now) }
        let rest = timeout - start.duration(to: clock.now)
        guard rest > .zero else {
          throw AgentControlError(.timeout, "The page did not get there in time.")
        }
        try await clock.sleep(for: min(rest, Self.pause))
      }
    }

    private func isMet(
      _ tab: () async throws -> Tab, _ read: () async throws -> AgentPage
    ) async throws -> Bool {
      do {
        let tab = try await tab()
        switch condition {
        case .loaded: return !tab.isLoading
        case .address(let part):
          return AgentURLPolicy.redactedHrefForSnapshot(tab.address).contains(part)
        case .text(let text):
          let page = try await read()
          return await AgentPageWork.run {
            page.text().lines.joined(separator: " ").contains(AgentPage.clean(text))
          }
        }
      } catch let error as AgentControlError where [.busy, .staleRef].contains(error.code) {
        // The page is not there yet, or it changed while Shaar read it.
        return false
      }
    }
  }
#endif
