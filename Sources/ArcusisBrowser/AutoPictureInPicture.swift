// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Opens Chromium's video picture-in-picture window when a page with a playing, audible video
/// leaves the screen, and closes that window when the page returns.
@MainActor
final class AutoPictureInPicture {
  struct Engine {
    /// Asks the page to open picture-in-picture for its playing video.
    var enter: (UUID, @escaping @MainActor @Sendable (Bool) -> Void) -> Void
    var exit: (UUID) -> Void
    /// Chromium opens its own automatic picture-in-picture for this page.
    var handlesAutomatically: (UUID) -> Bool
  }

  private struct Departure {
    let deadline: ContinuousClock.Instant
    var awaitingPlayback = true
  }

  private enum AutomaticRequest: Equatable {
    case pending(group: UUID, count: Int)
    case awaitingWindow(until: ContinuousClock.Instant)
    case confirmed
    case chromium
  }

  private let engine: Engine
  /// Pages with an open picture-in-picture window, as reported by the engine.
  private(set) var openPages: Set<UUID> = []
  /// One opportunity per departure, including a late media or capture report.
  private var awaitingMedia: [UUID: Departure] = [:]
  /// Overlapping enters for one document compete for the same PiP window.
  private var automaticRequests: [UUID: AutomaticRequest] = [:]
  private(set) var visiblePages: Set<UUID> = []

  init(engine: Engine) {
    self.engine = engine
  }

  /// Whether Shaar's automatic floating video flow requested PiP for `page`.
  func isAutomaticRequest(for page: UUID) -> Bool {
    automaticRequests[page] != nil
  }

  /// Called with the pages on screen after every selection change.
  func visiblePagesChanged(
    to visible: Set<UUID>, sessions: [UUID: MediaSessionState],
    capturingPages: Set<UUID> = [], now: ContinuousClock.Instant = .now,
    allowed: (UUID) -> Bool
  ) {
    let hidden = visiblePages.subtracting(visible)
    let shown = visible.subtracting(visiblePages)
    visiblePages = visible
    // Reports can trail a switch. Only accept them during that switch's
    // activation budget, without keeping a timer alive for every hidden tab.
    // Another pane can change or the window can reappear on a different tab
    // while the departing page is still hidden.
    for page in shown { awaitingMedia[page] = nil }
    for page in hidden.subtracting(openPages) {
      awaitingMedia[page] = Departure(
        deadline: now.advanced(by: .seconds(PictureInPictureEnterGate.activationTimeout)))
    }
    for page in shown {
      if automaticRequests[page] == .chromium && !openPages.contains(page) {
        automaticRequests[page] = nil
      }
      closeAutomaticWindowIfVisible(page)
    }
    for page in awaitingMedia.keys {
      // Entering for another pane can synchronously change the selection.
      guard let departure = awaitingMedia[page] else { continue }
      guard now < departure.deadline, allowed(page) else {
        awaitingMedia[page] = nil
        continue
      }
      guard
        capturingPages.contains(page)
          || (departure.awaitingPlayback && canAutomaticallyPopOut(sessions[page]))
      else {
        // A known paused, muted or audio-only session cannot become eligible
        // through a later background start. Capture reports arrive separately.
        if sessions[page] != nil { awaitingMedia[page]?.awaitingPlayback = false }
        continue
      }
      // Closing PiP itself changes the media report. Do not let that report reopen it.
      awaitingMedia[page] = nil
      if case .awaitingWindow(let deadline) = automaticRequests[page], now < deadline {
        continue
      }
      if engine.handlesAutomatically(page) {
        automaticRequests[page] = .chromium
        continue
      }
      requestAutomaticWindow(page)
    }
  }

  private func requestAutomaticWindow(_ page: UUID) {
    // A second departure can race the reply to the first. One success owns the
    // window, but a rejection only settles its own attempt.
    let group: UUID
    if case .pending(let current, let count) = automaticRequests[page] {
      group = current
      automaticRequests[page] = .pending(group: group, count: count + 1)
    } else {
      group = UUID()
      automaticRequests[page] = .pending(group: group, count: 1)
    }
    engine.enter(page) { [weak self] accepted in
      guard let self, case .pending(let current, let count) = automaticRequests[page],
        current == group
      else { return }
      if !accepted {
        automaticRequests[page] = count > 1 ? .pending(group: group, count: count - 1) : nil
      } else if openPages.contains(page) {
        automaticRequests[page] = .confirmed
        closeAutomaticWindowIfVisible(page)
      } else {
        // If the opening event is delayed, a paused player can take ten
        // seconds plus a 250 ms sample to report its window. Bound this
        // fallback so a later manual opening cannot inherit the request.
        automaticRequests[page] = .awaitingWindow(until: .now.advanced(by: .seconds(11)))
      }
    }
  }

  func pictureInPictureChanged(
    _ page: UUID, active: Bool, now: ContinuousClock.Instant = .now
  ) {
    awaitingMedia[page] = nil
    if active {
      openPages.insert(page)
      if case .awaitingWindow(let deadline) = automaticRequests[page] {
        automaticRequests[page] = now < deadline ? .confirmed : nil
      }
      closeAutomaticWindowIfVisible(page)
    } else {
      openPages.remove(page)
      automaticRequests[page] = nil
    }
  }

  private func closeAutomaticWindowIfVisible(_ page: UUID) {
    // A manual window can race an automatic request that ultimately fails.
    guard visiblePages.contains(page), openPages.contains(page),
      automaticRequests[page] == .confirmed || automaticRequests[page] == .chromium
    else { return }
    automaticRequests[page] = nil
    engine.exit(page)
  }

  func documentCommitted(_ page: UUID) {
    awaitingMedia[page] = nil
    // BrowserEngine calls this only when the document changes. The bridge
    // remains authoritative for whether a window is still open.
    automaticRequests[page] = nil
  }

  func forget(_ page: UUID) {
    openPages.remove(page)
    automaticRequests[page] = nil
    awaitingMedia[page] = nil
    visiblePages.remove(page)
  }

  func forgetAll() {
    openPages.removeAll()
    automaticRequests.removeAll()
    awaitingMedia.removeAll()
    visiblePages.removeAll()
  }

  private func canAutomaticallyPopOut(_ state: MediaSessionState?) -> Bool {
    guard let state, state.pictureInPicture == nil else { return false }
    return state.prefersPlaybackControls && state.hasVideo
  }
}

/// Holds tab activation until picture-in-picture opens (or enter fails), without pumping the run
/// loop. Confirmation, failure, or a 400 millisecond fallback runs activation once. A switch to a
/// different target drops that work; a re-entrant reconcile for the same target preserves the wait.
/// The engine may answer off the main thread; the lock covers the reply.
final class PictureInPictureEnterGate: @unchecked Sendable {
  static let activationTimeout: TimeInterval = 0.4
  private let lock = NSLock()
  private var nextSwitch = 0
  private var openSwitch: Int?
  private var openTarget: Set<UUID> = []
  private var pendingPagesBySwitch: [Int: Set<UUID>] = [:]
  private var pendingAnonymousBySwitch: [Int: Int] = [:]
  private var armed: ArmedSwitch?

  deinit {
    armed?.timeout.cancel()
  }

  /// If a PiP-enter wait is already armed for the same target selection, or for a different
  /// target that does not bring any pending PiP page back on screen, updates the armed target and
  /// deferred activation closure (e.g. to the latest reconciliation generation) and returns true
  /// so the caller does not disarm the gate or hide the leaving tab prematurely.
  @MainActor
  func updatePendingSwitch(
    for target: Set<UUID>,
    perform: @escaping @MainActor () -> Void
  ) -> Bool {
    let action = MainActorOnce(perform)
    return lock.withLock {
      guard var current = armed else { return false }
      let pendingPages = pendingPagesBySwitch[current.switchID] ?? []
      let preservesPendingWait =
        current.target == target
        || (!pendingPages.isEmpty && pendingPages.isDisjoint(with: target))
      guard preservesPendingWait else { return false }
      current.target = target
      current.perform = { action.run() }
      armed = current
      return true
    }
  }

  /// Enters requested after this belong to the switch being reconciled.
  /// An activation still waiting from the previous switch is dropped.
  func startSwitch(target: Set<UUID> = []) {
    lock.lock()
    openSwitch = nil
    openTarget = target
    pendingPagesBySwitch.removeAll()
    pendingAnonymousBySwitch.removeAll()
    disarmLocked()
    lock.unlock()
  }

  /// One picture-in-picture enter posted for the current switch.
  func begin(for page: UUID? = nil) -> Int {
    lock.lock()
    defer { lock.unlock() }
    let switchID: Int
    if let openSwitch {
      switchID = openSwitch
    } else {
      switchID = nextSwitch
      nextSwitch += 1
      openSwitch = switchID
    }
    if let page {
      pendingPagesBySwitch[switchID, default: []].insert(page)
    } else {
      pendingAnonymousBySwitch[switchID, default: 0] += 1
    }
    return switchID
  }

  func end(generation started: Int, page: UUID? = nil) {
    let ready = lock.withLock { () -> Bool in
      if let page {
        guard pendingPagesBySwitch[started]?.remove(page) != nil else { return false }
      } else {
        guard let count = pendingAnonymousBySwitch[started], count > 0 else { return false }
        let remaining = count - 1
        pendingAnonymousBySwitch[started] = remaining > 0 ? remaining : nil
      }
      if !hasPendingLocked(started) {
        clearPendingLocked(started)
        return armed?.switchID == started
      }
      return false
    }
    if ready { fireIfCurrent(started) }
  }

  /// Resolves a pending enter for `page` once Chromium confirms PiP actually opened.
  /// Releases the armed gate immediately when all pending pages finish.
  func pictureInPictureOpened(for page: UUID) {
    completePending(for: page)
  }

  /// Drops a pending enter for `page` when the tab is closed or forgotten.
  func cancelPending(for page: UUID) {
    completePending(for: page)
  }

  private func completePending(for page: UUID) {
    let readySwitchID: Int? = lock.withLock {
      if let openSwitch, pendingPagesBySwitch[openSwitch]?.remove(page) != nil {
        if !hasPendingLocked(openSwitch) {
          clearPendingLocked(openSwitch)
        }
      }
      guard let armedSwitchID = armed?.switchID,
        pendingPagesBySwitch[armedSwitchID]?.remove(page) != nil
      else { return nil }
      if !hasPendingLocked(armedSwitchID) {
        clearPendingLocked(armedSwitchID)
        return armedSwitchID
      }
      return nil
    }
    if let readySwitchID { fireIfCurrent(readySwitchID) }
  }

  /// Runs `perform` from the enter confirmation/failure or the timeout, whichever comes first.
  /// Returns false when this switch requested nothing, so the caller activates immediately.
  @MainActor
  func deferActivationIfRequested(
    timeout: TimeInterval = PictureInPictureEnterGate.activationTimeout,
    perform: @escaping @MainActor () -> Void
  ) -> Bool {
    let action = MainActorOnce(perform)
    return arm(timeout: timeout) { action.run() }
  }

  private func arm(timeout: TimeInterval, perform: @escaping @Sendable () -> Void) -> Bool {
    lock.lock()
    let requested = openSwitch
    let target = openTarget
    openSwitch = nil
    guard let switchID = requested, hasPendingLocked(switchID) else {
      disarmLocked()
      lock.unlock()
      return false
    }
    disarmLocked()
    let item = DispatchWorkItem { [weak self] in
      self?.fireIfCurrent(switchID)
    }
    armed = ArmedSwitch(switchID: switchID, target: target, timeout: item, perform: perform)
    lock.unlock()
    DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: item)
    return true
  }

  private func hasPendingLocked(_ switchID: Int) -> Bool {
    !(pendingPagesBySwitch[switchID]?.isEmpty ?? true)
      || (pendingAnonymousBySwitch[switchID] ?? 0) > 0
  }

  private func clearPendingLocked(_ switchID: Int) {
    pendingPagesBySwitch[switchID] = nil
    pendingAnonymousBySwitch[switchID] = nil
  }

  private func fireIfCurrent(_ switchID: Int) {
    if Thread.isMainThread {
      runIfCurrent(switchID)
      return
    }
    DispatchQueue.main.async { [weak self] in
      self?.runIfCurrent(switchID)
    }
  }

  private func runIfCurrent(_ switchID: Int) {
    let perform = lock.withLock { takePerformLocked(switchID) }
    perform?()
  }

  /// Caller holds `lock`.
  private func takePerformLocked(_ switchID: Int) -> (@Sendable () -> Void)? {
    guard let armed, armed.switchID == switchID else { return nil }
    disarmLocked()
    return armed.perform
  }

  /// Caller holds `lock`. Drops the waiting activation without running it.
  private func disarmLocked() {
    guard let armed else { return }
    armed.timeout.cancel()
    clearPendingLocked(armed.switchID)
    self.armed = nil
  }
}

private struct ArmedSwitch {
  let switchID: Int
  var target: Set<UUID>
  let timeout: DispatchWorkItem
  var perform: @Sendable () -> Void
}

/// Runs a main-actor activation once. The enter reply may arrive off the main thread.
private final class MainActorOnce: @unchecked Sendable {
  private let lock = NSLock()
  private var perform: (@MainActor () -> Void)?

  @MainActor
  init(_ perform: @escaping @MainActor () -> Void) {
    self.perform = perform
  }

  func run() {
    let perform: (@MainActor () -> Void)? = lock.withLock {
      let perform = self.perform
      self.perform = nil
      return perform
    }
    guard let perform else { return }
    dispatchPrecondition(condition: .onQueue(.main))
    MainActor.assumeIsolated(perform)
  }
}
