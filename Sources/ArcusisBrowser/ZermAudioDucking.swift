// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import BrowserCore
  import ChromiumBridge
  import Foundation
  import os

  /// Snapshot of one live tab used to decide audio ducking eligibility (#4632).
  struct DuckableTabSnapshot: Equatable, Sendable {
    let tabID: UUID
    let isPrivate: Bool
    /// True when the engine reports the tab is audible (including Web Audio `AudioContext`)
    /// or its media session is actively playing unmuted.
    let isAudible: Bool
    /// True when the tab has an active media session player that `SetEmbedderVolumeMultiplier`
    /// can lower. False for pure Web Audio `AudioContext` tabs without a media session player.
    let hasMediaSessionPlayer: Bool
    let isUserMuted: Bool
    /// True when the tab is using the camera or microphone (e.g. an active voice/video call).
    let isCapturingCall: Bool

    init(
      tabID: UUID,
      isPrivate: Bool,
      isAudible: Bool,
      hasMediaSessionPlayer: Bool = true,
      isUserMuted: Bool,
      isCapturingCall: Bool
    ) {
      self.tabID = tabID
      self.isPrivate = isPrivate
      self.isAudible = isAudible
      self.hasMediaSessionPlayer = hasMediaSessionPlayer
      self.isUserMuted = isUserMuted
      self.isCapturingCall = isCapturingCall
    }

    /// The private bridge checks for a playing media session inside its own scope.
    var canAttemptDucking: Bool { hasMediaSessionPlayer || isPrivate }

    var isEligibleForDucking: Bool {
      isAudible && !isUserMuted && !isCapturingCall
    }

    /// Single shared snapshot builder used by window sweeps, lifecycle hooks, and media updates.
    static func make(
      tabID: UUID,
      isPrivate: Bool,
      engineAudible: Bool,
      mediaSession: MediaSessionState?,
      isUserMuted: Bool,
      mediaAccess: MediaAccessState?
    ) -> DuckableTabSnapshot {
      let hasMediaPlayer = mediaSession?.isPlayingUnmuted == true
      let isAudible = engineAudible || hasMediaPlayer
      let isCapturingCall = (mediaAccess?.camera == true) || (mediaAccess?.microphone == true)
      return DuckableTabSnapshot(
        tabID: tabID,
        isPrivate: isPrivate,
        isAudible: isAudible,
        hasMediaSessionPlayer: hasMediaPlayer,
        isUserMuted: isUserMuted,
        isCapturingCall: isCapturingCall)
    }

    /// Merges duplicate snapshots when a tab is briefly present in two windows during a move.
    func merged(with other: DuckableTabSnapshot) -> DuckableTabSnapshot {
      DuckableTabSnapshot(
        tabID: tabID,
        isPrivate: isPrivate || other.isPrivate,
        isAudible: isAudible || other.isAudible,
        hasMediaSessionPlayer: hasMediaSessionPlayer || other.hasMediaSessionPlayer,
        isUserMuted: isUserMuted || other.isUserMuted,
        isCapturingCall: isCapturingCall || other.isCapturingCall)
    }
  }

  /// Engine abstraction for per-tab audio ducking (#4632).
  ///
  /// Matches Engine 82 `ChromiumBridge` ObjC++ signature 1:1:
  /// ```objc
  /// - (BOOL)setMediaDuckingMultiplier:(double)multiplier tabID:(NSString *)tabID;
  /// ```
  /// - `multiplier < 1.0` (e.g. `0.10`): lowers tab output to 10% via
  ///   `SetEmbedderVolumeMultiplier` (regular and private tabs, leaves page JS volume and tab
  ///   mute UI untouched).
  /// - `multiplier == 1.0`: runs a 250ms ease-out soft return ramp back to `1.0` via
  ///   `SetEmbedderVolumeMultiplier`.
  /// - Returns `false` if the tab cannot be lowered (e.g. WebKit or older engine). Shaar does
  ///   not substitute tab mute; instead it restores any lowered tabs and replies `unavailable`
  ///   so Zerm mutes system audio as today.
  @MainActor
  protocol AudioDuckingEngine: AnyObject {
    /// Returns snapshots for all live tabs across regular, mini, and private windows.
    func allLiveTabSnapshots() -> [DuckableTabSnapshot]
    /// Applies transient volume multiplier (0.0...1.0; 1.0 restores with soft ramp) via
    /// `SetEmbedderVolumeMultiplier`. Returns `false` if unavailable for this tab.
    func setMediaDuckingMultiplier(_ multiplier: Double, for tabID: UUID) -> Bool
  }

  @MainActor
  protocol DuckingClock {
    var now: ContinuousClock.Instant { get }
    func schedule(after delay: Duration, fire: @escaping @MainActor () -> Void) -> Task<
      Void, Never
    >?
  }

  struct ContinuousDuckingClock: DuckingClock {
    var now: ContinuousClock.Instant { .now }

    func schedule(after delay: Duration, fire: @escaping @MainActor () -> Void) -> Task<
      Void, Never
    >? {
      Task { @MainActor in
        try? await Task.sleep(for: delay)
        guard !Task.isCancelled else { return }
        fire()
      }
    }
  }

  /// Coordinates lowering audible tabs while Zerm dictates on speakers (#4632).
  ///
  /// Ownership is tracked per verified `ZermLinkServer` connection ID:
  /// - `start(connectionID:)` lowers all eligible audible tabs (regular and private) to 10%
  ///   (`0.10`). Succeeds only if every eligible audible tab was actually lowered; otherwise
  ///   rolls back and returns `false` so Shaar replies `unavailable`.
  /// - `ping(connectionID:)` refreshes the 5-second failsafe timer ONLY for an already-active
  ///   connection and ducks tabs that started playing mid-dictation. A late ping after
  ///   `dictation_end` is a no-op.
  /// - `stop(connectionID:)` and `disconnect(connectionID:)` restore `1.0` to every tab ever
  ///   lowered in this session that still lives, even if `forgetMedia()` ran or the tab moved
  ///   between windows.
  /// - If pings stop, the 5-second failsafe timer restores automatically.
  @MainActor
  final class ZermAudioDucker {
    static let defaultDuckGain: Double = 0.10
    static let defaultFailsafeTimeout: Duration = .seconds(5)

    private let engine: any AudioDuckingEngine
    private let duckGain: Double
    private let failsafeTimeout: Duration
    private let clock: any DuckingClock

    private var activeConnections: [Int: ContinuousClock.Instant] = [:]
    /// Tabs currently attenuated by this dictation session.
    private var currentlyDuckedTabs: Set<UUID> = []
    /// Every tab that was ever lowered during this dictation session; NEVER cleared by
    /// `forgetMedia()` or window moves so every still-living tab receives `1.0` on restore.
    private var loweredTabsThisSession: Set<UUID> = []
    /// Tabs where the user explicitly changed volume or mute via Shaar's UI during this
    /// dictation session; the user's manual choice wins for the remainder of the session.
    private var userOverriddenTabs: Set<UUID> = []
    private var pendingResets: Set<UUID> = []
    private var resetTasks: [UUID: Task<Void, Never>] = [:]
    private static let retryDelays: [Duration] = [
      .milliseconds(100), .milliseconds(500), .seconds(2),
    ]
    private var failsafeTask: Task<Void, Never>?

    private static let log = Logger(subsystem: "com.arcusis.browser", category: "zerm-ducking")

    init(
      engine: any AudioDuckingEngine,
      duckGain: Double = ZermAudioDucker.defaultDuckGain,
      failsafeTimeout: Duration = ZermAudioDucker.defaultFailsafeTimeout,
      clock: any DuckingClock = ContinuousDuckingClock()
    ) {
      self.engine = engine
      self.duckGain = max(0.0, min(1.0, duckGain))
      self.failsafeTimeout = failsafeTimeout
      self.clock = clock
    }

    var isDuckingActive: Bool { !activeConnections.isEmpty }
    var duckedTabIDs: Set<UUID> { currentlyDuckedTabs }

    /// Attempts to start (or refresh) dictation ducking for `connectionID`.
    /// Returns `true` only if every eligible audible tab outside an active call was lowered.
    /// If any eligible audible tab cannot be lowered, rolls back any tabs lowered during this
    /// attempt and returns `false` so Shaar replies `unavailable` and Zerm mutes the Mac.
    @discardableResult
    func start(connectionID: Int) -> Bool {
      let wasAlreadyActive = !activeConnections.isEmpty
      guard tryDuckAllEligibleTabs(rollbackAllOnFailure: !wasAlreadyActive) else {
        return false
      }
      retryPendingResets()
      activeConnections[connectionID] = clock.now
      rescheduleFailsafeTimer()
      return true
    }

    /// Refreshes the failsafe timer for an ALREADY-ACTIVE dictation connection.
    /// Returns `false` (`unavailable`) for an unknown/inactive connection (e.g. a late ping
    /// after `dictation_end`) OR if a newly audible tab cannot be lowered (in which case any
    /// lowered tabs are rolled back so Zerm falls back to system mute).
    @discardableResult
    func ping(connectionID: Int) -> Bool {
      guard activeConnections[connectionID] != nil else { return false }
      let snapshots = deduplicatedSnapshots()
      for snapshot in snapshots.values where currentlyDuckedTabs.contains(snapshot.tabID) {
        noteTabAudioStateChanged(snapshot)
      }
      guard tryDuckAllEligibleTabs(rollbackAllOnFailure: false) else {
        activeConnections.removeValue(forKey: connectionID)
        if activeConnections.isEmpty {
          restoreAll()
        } else {
          rescheduleFailsafeTimer()
        }
        return false
      }
      activeConnections[connectionID] = clock.now
      rescheduleFailsafeTimer()
      return true
    }

    func stop(connectionID: Int) {
      activeConnections.removeValue(forKey: connectionID)
      if activeConnections.isEmpty {
        restoreAll()
      } else {
        rescheduleFailsafeTimer()
      }
    }

    func disconnect(connectionID: Int) {
      guard activeConnections.removeValue(forKey: connectionID) != nil else { return }
      if activeConnections.isEmpty {
        restoreAll()
      } else {
        rescheduleFailsafeTimer()
      }
    }

    func stopAll() {
      activeConnections.removeAll()
      restoreAll()
      for task in resetTasks.values { task.cancel() }
      resetTasks.removeAll()
    }

    /// Called when a tab's engine audible state, mute state, or call-capture state changes.
    /// Page-initiated volume changes (fades, ads) are NOT treated as user overrides.
    func noteTabAudioStateChanged(_ snapshot: DuckableTabSnapshot) {
      guard isDuckingActive else { return }
      let tabID = snapshot.tabID

      if snapshot.isUserMuted || snapshot.isCapturingCall {
        if snapshot.isUserMuted && loweredTabsThisSession.contains(tabID) {
          userOverriddenTabs.insert(tabID)
        }
        restoreIfLowered(tabID)
        return
      }
      guard !currentlyDuckedTabs.contains(tabID) else { return }
      guard !userOverriddenTabs.contains(tabID), snapshot.isEligibleForDucking,
        snapshot.canAttemptDucking
      else { return }
      if engine.setMediaDuckingMultiplier(duckGain, for: tabID) {
        recordLowered(tabID)
      }
    }

    /// Called ONLY when the user explicitly changes a tab's volume via Shaar's own UI.
    func noteUserChangedVolume(for tabID: UUID) {
      guard isDuckingActive else { return }
      userOverriddenTabs.insert(tabID)
      restoreIfLowered(tabID)
    }

    /// Called ONLY when the user explicitly mutes or unmutes a tab via Shaar's own UI.
    func noteUserChangedMute(for tabID: UUID, muted: Bool) {
      guard isDuckingActive else { return }
      userOverriddenTabs.insert(tabID)
      restoreIfLowered(tabID)
    }

    /// Called when `forgetMedia()` runs (tab close, sleep, or navigation/move teardown).
    /// Intentionally keeps `tabID` in `loweredTabsThisSession` so that if the tab is still alive
    /// at restore time (e.g. after a window move or media reset), it still receives `1.0`.
    func noteTabMediaForgotten(_ tabID: UUID) {
      currentlyDuckedTabs.remove(tabID)
    }

    // MARK: - Private

    private func deduplicatedSnapshots() -> [UUID: DuckableTabSnapshot] {
      Dictionary(
        engine.allLiveTabSnapshots().map { ($0.tabID, $0) },
        uniquingKeysWith: { first, second in first.merged(with: second) })
    }

    private func tryDuckAllEligibleTabs(rollbackAllOnFailure: Bool) -> Bool {
      let snapshots = deduplicatedSnapshots()
      var newlyLowered: [UUID] = []

      for snapshot in snapshots.values {
        guard !userOverriddenTabs.contains(snapshot.tabID) else { continue }
        guard snapshot.isEligibleForDucking else { continue }
        if currentlyDuckedTabs.contains(snapshot.tabID) { continue }

        // Pure Web Audio `AudioContext` without a media session player cannot be lowered.
        let lowered =
          snapshot.canAttemptDucking
          && engine.setMediaDuckingMultiplier(duckGain, for: snapshot.tabID)
        if lowered {
          recordLowered(snapshot.tabID)
          newlyLowered.append(snapshot.tabID)
        } else {
          if rollbackAllOnFailure {
            restoreAll()
          } else {
            for tabID in newlyLowered { restoreIfLowered(tabID) }
          }
          return false
        }
      }
      return true
    }

    private func recordLowered(_ tabID: UUID) {
      resetTasks.removeValue(forKey: tabID)?.cancel()
      currentlyDuckedTabs.insert(tabID)
      loweredTabsThisSession.insert(tabID)
    }

    /// Only a native close ends the lifetime of the multiplier. Losing a media
    /// record or disappearing from a window's live list is not sufficient.
    func noteTabClosed(_ tabID: UUID) {
      currentlyDuckedTabs.remove(tabID)
      loweredTabsThisSession.remove(tabID)
      pendingResets.remove(tabID)
      resetTasks.removeValue(forKey: tabID)?.cancel()
    }

    func noteTabOwnerAvailable(_ tabID: UUID) {
      guard pendingResets.contains(tabID) else { return }
      attemptReset(tabID)
    }

    private func restoreIfLowered(_ tabID: UUID) {
      guard loweredTabsThisSession.remove(tabID) != nil else { return }
      currentlyDuckedTabs.remove(tabID)
      pendingResets.insert(tabID)
      attemptReset(tabID)
      scheduleRetry(for: tabID, index: 0)
    }

    private func restoreAll() {
      failsafeTask?.cancel()
      failsafeTask = nil
      pendingResets.formUnion(loweredTabsThisSession)
      currentlyDuckedTabs.removeAll()
      loweredTabsThisSession.removeAll()
      userOverriddenTabs.removeAll()
      retryPendingResets()
      for id in pendingResets { scheduleRetry(for: id, index: 0) }
    }

    private func attemptReset(_ tabID: UUID) {
      guard !loweredTabsThisSession.contains(tabID),
        engine.setMediaDuckingMultiplier(1.0, for: tabID)
      else { return }
      pendingResets.remove(tabID)
      resetTasks.removeValue(forKey: tabID)?.cancel()
    }

    private func retryPendingResets() {
      guard !pendingResets.isEmpty else { return }
      let live = deduplicatedSnapshots()
      for id in pendingResets where live[id] != nil { attemptReset(id) }
    }

    private func scheduleRetry(for tabID: UUID, index: Int) {
      resetTasks.removeValue(forKey: tabID)?.cancel()
      guard pendingResets.contains(tabID), index < Self.retryDelays.count else { return }
      resetTasks[tabID] = clock.schedule(after: Self.retryDelays[index]) { [weak self] in
        guard let self, !self.loweredTabsThisSession.contains(tabID) else { return }
        if self.deduplicatedSnapshots()[tabID] != nil { self.attemptReset(tabID) }
        self.scheduleRetry(for: tabID, index: index + 1)
      }
    }

    private func rescheduleFailsafeTimer() {
      failsafeTask?.cancel()
      guard !activeConnections.isEmpty else {
        failsafeTask = nil
        return
      }
      let now = clock.now
      let earliestExpiry =
        activeConnections.values
        .map { $0.advanced(by: failsafeTimeout) }
        .min() ?? now.advanced(by: failsafeTimeout)
      let delay = max(Duration.zero, now.duration(to: earliestExpiry))

      failsafeTask = clock.schedule(after: delay) { [weak self] in
        self?.evictExpiredConnections()
      }
    }

    private func evictExpiredConnections() {
      let now = clock.now
      let expired = activeConnections.compactMap { id, lastSeen -> Int? in
        lastSeen.duration(to: now) >= failsafeTimeout ? id : nil
      }
      for id in expired {
        Self.log.notice("Zerm ducking failsafe expired for connection \(id, privacy: .public)")
        activeConnections.removeValue(forKey: id)
      }
      if activeConnections.isEmpty {
        restoreAll()
      } else {
        rescheduleFailsafeTimer()
      }
    }
  }

  /// Live `AudioDuckingEngine` backed by `NativeBrowserHost` (regular, mini, and private windows).
  ///
  /// Routes `setMediaDuckingMultiplier` to Engine 82's
  /// `ARCChromiumRuntime.setMediaDuckingMultiplier(_:tabID:)` for live Chromium tabs. WebKit,
  /// native-file, closed, and pure Web Audio `AudioContext` tabs (filtered by `ZermAudioDucker`)
  /// return `false` so Zerm falls back to system mute as `unavailable`.
  @MainActor
  final class NativeBrowserHostAudioDuckingEngine: AudioDuckingEngine {
    private let regularEngines: () -> [BrowserEngine]
    private let privateSessions: () -> [PrivatePageSession]

    convenience init(host: NativeBrowserHost) {
      self.init(
        regularEngines: { [weak host] in
          guard let host else { return [] }
          return host.contexts.values.map(\.engine) + host.miniWindows.values.map(\.engine)
        },
        privateSessions: { [weak host] in
          guard let host else { return [] }
          return host.privateWindowOwners.map(\.page)
        })
    }

    init(
      regularEngines: @escaping () -> [BrowserEngine],
      privateSessions: @escaping () -> [PrivatePageSession]
    ) {
      self.regularEngines = regularEngines
      self.privateSessions = privateSessions
    }

    func allLiveTabSnapshots() -> [DuckableTabSnapshot] {
      var result: [DuckableTabSnapshot] = []

      for engine in regularEngines() where !engine.isClosed {
        for tabID in engine.liveTabs {
          result.append(engine.duckableTabSnapshot(for: tabID))
        }
      }

      for session in privateSessions() where !session.isClosed {
        for tabID in session.liveTabs {
          result.append(session.duckableTabSnapshot(for: tabID))
        }
      }

      return result
    }

    func setMediaDuckingMultiplier(_ multiplier: Double, for tabID: UUID) -> Bool {
      for engine in regularEngines() where !engine.isClosed && engine.liveTabs.contains(tabID) {
        if engine.setMediaDuckingMultiplier(multiplier, for: tabID) {
          return true
        }
      }

      for session in privateSessions() where !session.isClosed && session.liveTabs.contains(tabID) {
        if session.setMediaDuckingMultiplier(multiplier, for: tabID) {
          return true
        }
      }

      return false
    }
  }

  extension BrowserEngine {
    func duckableTabSnapshot(for tabID: UUID) -> DuckableTabSnapshot {
      DuckableTabSnapshot.make(
        tabID: tabID,
        isPrivate: false,
        engineAudible: sleepingTabs.isAudible(tabID),
        mediaSession: store?.media.sessions[tabID],
        isUserMuted: tabsMutedByUser.contains(tabID),
        mediaAccess: mediaAccess[tabID])
    }
  }

  extension PrivatePageSession {
    func duckableTabSnapshot(for tabID: UUID) -> DuckableTabSnapshot {
      let session = store?.media.sessions[tabID]
      return DuckableTabSnapshot.make(
        tabID: tabID,
        isPrivate: true,
        engineAudible: sleepingTabs.isAudible(tabID),
        mediaSession: session,
        isUserMuted: session?.muted == true,
        mediaAccess: mediaAccess[tabID])
    }

    func setMediaDuckingMultiplier(_ multiplier: Double, for tabID: UUID) -> Bool {
      guard !isClosed, liveTabs.contains(tabID) else { return false }
      return runtime.setPrivateMediaDuckingMultiplier(
        multiplier, tabID: tabID.uuidString, windowID: windowID, contextID: contextID)
    }
  }
#endif
