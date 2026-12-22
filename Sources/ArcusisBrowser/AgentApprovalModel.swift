// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import Observation
  import ShaarAgentProtocol

  /// One question and its one answer.
  ///
  /// "Allow" is ready only after the question was in front of the user without a break for a short
  /// time, so a click or a key that was meant for something else cannot say yes.
  @MainActor @Observable
  final class AgentApprovalModel {
    /// Why the user cannot have read the question.
    enum Obstacle: Equatable {
      /// A yes would cover more than what can be shown, by so many letters.
      case tooLong(Int)
      case notInFront
      case notInFullView
      case covered(AgentQuestionCover)
      case endNotSeen
      case pageNotSeen
      /// "Show Page" could not place the question beside the page. The user has to do it.
      case pageHidden
    }

    static let readingTime = Duration.seconds(AgentProtocolConstants.approvalArmingDelaySeconds)
    static let lifetime = Duration.seconds(AgentProtocolConstants.confirmationTTLSeconds)

    let request: AgentApprovalRequest
    var level = AgentPermissionLevel.defaultForNewAgent
    var lifetime = AgentApprovalLifetime.untilQuit
    private(set) var obstacle: Obstacle?
    /// For the button. `allow()` looks at the clock itself.
    private(set) var isReady = false
    private(set) var decision: AgentApprovalDecision?

    @ObservationIgnored private let now: @Sendable () -> ContinuousClock.Instant
    @ObservationIgnored private var readyAt: ContinuousClock.Instant?
    @ObservationIgnored private var expiresAt: ContinuousClock.Instant?
    @ObservationIgnored private var readyTask: Task<Void, Never>?
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    @ObservationIgnored var onDecision: ((AgentApprovalDecision) -> Void)?
    /// Called right before "Allow" gets ready. Something may lie over the question by now.
    @ObservationIgnored var lookAgain: () -> Void = {}

    init(
      request: AgentApprovalRequest,
      now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) {
      self.request = request
      self.now = now
      obstacle = Self.length(of: request) ?? .notInFront
    }

    private static func length(of request: AgentApprovalRequest) -> Obstacle? {
      request.missing > 0 ? .tooLong(request.missing) : nil
    }

    /// Whether a yes is possible at all.
    var canBeAllowed: Bool { request.missing == 0 }

    /// The time to answer runs from the first call.
    func start() {
      guard decision == nil, expiresAt == nil else { return }
      let end = now() + Self.lifetime
      expiresAt = end
      expiryTask = wake(at: end)
    }

    // MARK: - Reading

    /// Says what keeps the user from reading. The time to read starts when nothing does any more.
    func update(_ obstacle: Obstacle?) {
      guard decision == nil else { return }
      let obstacle = Self.length(of: request) ?? obstacle
      let wasReading = self.obstacle == nil && readyAt != nil
      self.obstacle = obstacle
      if obstacle != nil {
        stopReading()
      } else if !wasReading {
        startReading()
      }
    }

    /// The button is at another place now, or the question says something new.
    func readAgain() {
      guard decision == nil else { return }
      stopReading()
      if obstacle == nil { startReading() }
    }

    private func startReading() {
      let ready = now() + Self.readingTime
      readyAt = ready
      readyTask = wake(at: ready)
    }

    private func stopReading() {
      readyTask?.cancel()
      readyTask = nil
      readyAt = nil
      isReady = false
    }

    /// Looks at the clock. Called by the timers, and by tests.
    func refresh() {
      guard decision == nil else { return }
      if hasExpired { return finish(.expired) }
      isReady = isReadyNow
    }

    private var hasExpired: Bool { expiresAt.map { now() >= $0 } ?? false }
    private var isReadyNow: Bool { obstacle == nil && readyAt.map { now() >= $0 } ?? false }

    private func wake(at instant: ContinuousClock.Instant) -> Task<Void, Never> {
      Task { [weak self] in
        try? await Task.sleep(until: instant, clock: .continuous)
        guard !Task.isCancelled else { return }
        self?.lookAgain()
        self?.refresh()
      }
    }

    // MARK: - Answers

    func allow() {
      refresh()
      guard decision == nil, isReady else { return }
      switch request {
      case .initial(let request):
        let lifetime = request.lifetimes.contains(lifetime) ? lifetime : .untilQuit
        finish(.approvedInitial(level: level, lifetime: lifetime))
      case .action:
        finish(.allowedOnce)
      }
    }

    func deny() { finish(.denied) }
    /// Not an answer of the user, so it is no yes, and it does not count as a no either.
    func withdraw() { finish(.withdrawn) }
    func endBecausePageChanged() { finish(.pageChanged) }

    func takeOver() {
      guard case .action(let request) = request, request.allowsTakeOver else { return }
      finish(.takeOver)
    }

    private func finish(_ decision: AgentApprovalDecision) {
      guard self.decision == nil else { return }
      self.decision = decision
      stopReading()
      expiryTask?.cancel()
      let onDecision = onDecision
      self.onDecision = nil
      onDecision?(decision)
    }
  }
#endif
