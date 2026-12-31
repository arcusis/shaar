// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import BrowserCore
  import ChromiumBridge
  import Foundation
  import os

  /// Snapshot of one live tab used to decide audio ducking eligibility and detect user overrides.
  struct DuckableTabSnapshot: Equatable, Sendable {
    let tabID: UUID
    let isPrivate: Bool
    let isAudible: Bool
    let isUserMuted: Bool
    /// True when the tab is using the camera or microphone (e.g. an active voice/video call).
    let isCapturingCall: Bool
    /// True when the underlying engine supports per-tab transient gain ducking (Engine 82+).
    /// When false, the ducker falls back to transient tab mute without changing UI mute state.
    let supportsGainDucking: Bool
    /// Page-reported volume (0...1) when available, used to detect user volume edits mid-dictation.
    let userVolume: Double?

    var isEligibleForDucking: Bool {
      isAudible && !isUserMuted && !isCapturingCall
    }
  }

  /// How a tab was attenuated during a Zerm dictation session.
  enum TabDuckingMode: Equatable, Sendable {
    case gain(Double)
    case fallbackMute
  }

  /// Engine abstraction for per-tab audio ducking (#4632).
  ///
  /// Matches Engine 82 `ChromiumBridge` ObjC++ signature 1:1:
  /// ```objc
  /// - (BOOL)setMediaDuckingMultiplier:(double)multiplier tabID:(NSString *)tabID;
  /// ```
  /// - `multiplier < 1.0` (e.g. `0.10`): ducks immediately via `MediaSession::StartDucking()`
  ///   (regular and private tabs, leaves page JS volume and tab mute UI untouched).
  /// - `multiplier == 1.0`: runs a 250ms ease-out soft return ramp and calls `StopDucking()`.
  @MainActor
  protocol AudioDuckingEngine: AnyObject {
    /// Returns snapshots for all live tabs across regular, mini, and private windows.
    func allLiveTabSnapshots() -> [DuckableTabSnapshot]
    /// Applies transient ducking multiplier (0.0...1.0; 1.0 restores with soft ramp).
    /// Returns `false` if ducking is unavailable for this tab (caller falls back to tab mute).
    func setMediaDuckingMultiplier(_ multiplier: Double, for tabID: UUID) -> Bool
    /// Applies or clears transient fallback mute WITHOUT changing Shaar's user-visible mute state.
    func setFallbackMute(_ muted: Bool, for tabID: UUID) -> Bool
  }

  /// Coordinates lowering audible tabs while Zerm dictates on speakers (#4632).
  ///
  /// Ownership is tracked per verified `ZermLinkServer` connection ID:
  /// - `start(connectionID:)` lowers all eligible audible tabs (regular and private) to 10%.
  /// - `ping(connectionID:)` refreshes the 5-second failsafe timer and ducks newly-audible tabs.
  /// - `stop(connectionID:)` and `disconnect(connectionID:)` restore immediately when the last
  ///   active dictation connection ends or drops.
  /// - If pings stop (e.g. Zerm hangs), the 5-second failsafe timer restores automatically.
  @MainActor
  final class ZermAudioDucker {
    static let defaultDuckGain: Double = 0.10
    static let defaultFailsafeTimeout: Duration = .seconds(5)

    private struct DuckedTabRecord: Equatable {
      let mode: TabDuckingMode
      let initialUserVolume: Double?
    }

    private let engine: any AudioDuckingEngine
    private let duckGain: Double
    private let failsafeTimeout: Duration

    private var activeConnections: [Int: ContinuousClock.Instant] = [:]
    private var duckedTabs: [UUID: DuckedTabRecord] = [:]
    /// Tabs where the user explicitly changed volume or mute during the current dictation session;
    /// their manual choice wins for the remainder of this session.
    private var userOverriddenTabs: Set<UUID> = []
    private var failsafeTask: Task<Void, Never>?

    private static let log = Logger(subsystem: "com.arcusis.browser", category: "zerm-ducking")

    init(
      engine: any AudioDuckingEngine,
      duckGain: Double = ZermAudioDucker.defaultDuckGain,
      failsafeTimeout: Duration = ZermAudioDucker.defaultFailsafeTimeout
    ) {
      self.engine = engine
      self.duckGain = max(0.0, min(1.0, duckGain))
      self.failsafeTimeout = failsafeTimeout
    }

    var isDuckingActive: Bool { !activeConnections.isEmpty }
    var duckedTabIDs: Set<UUID> { Set(duckedTabs.keys) }

    func start(connectionID: Int) {
      activeConnections[connectionID] = .now
      sweepAndDuckEligibleTabs()
      rescheduleFailsafeTimer()
    }

    func ping(connectionID: Int) {
      activeConnections[connectionID] = .now
      sweepAndDuckEligibleTabs()
      rescheduleFailsafeTimer()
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
    }

    /// Called when a tab's media playback, mute, volume, or call-capture state changes.
    func noteTabAudioStateChanged(_ snapshot: DuckableTabSnapshot) {
      guard isDuckingActive else { return }
      let tabID = snapshot.tabID

      if let record = duckedTabs[tabID] {
        // Active call started mid-dictation: immediately restore and protect the call.
        if snapshot.isCapturingCall {
          duckedTabs.removeValue(forKey: tabID)
          restoreSingleTab(tabID, record: record, isCurrentlyUserMuted: snapshot.isUserMuted)
          return
        }
        // User muted the tab mid-dictation: preserve their mute (never unmute on restore).
        if snapshot.isUserMuted {
          duckedTabs.removeValue(forKey: tabID)
          userOverriddenTabs.insert(tabID)
          if case .gain = record.mode {
            _ = engine.setMediaDuckingMultiplier(1.0, for: tabID)
          }
          return
        }
        // User changed volume mid-dictation: user's volume wins.
        if let initial = record.initialUserVolume,
          let current = snapshot.userVolume,
          abs(current - initial) > 0.0001
        {
          duckedTabs.removeValue(forKey: tabID)
          userOverriddenTabs.insert(tabID)
          restoreSingleTab(tabID, record: record, isCurrentlyUserMuted: false)
          return
        }
        return
      }

      guard !userOverriddenTabs.contains(tabID), snapshot.isEligibleForDucking else { return }
      duckTab(snapshot)
    }

    /// Called when the user explicitly changes a tab's volume during dictation.
    func noteUserChangedVolume(for tabID: UUID) {
      guard isDuckingActive else { return }
      userOverriddenTabs.insert(tabID)
      guard let record = duckedTabs.removeValue(forKey: tabID) else { return }
      restoreSingleTab(tabID, record: record, isCurrentlyUserMuted: false)
    }

    /// Called when the user explicitly mutes or unmutes a tab during dictation.
    func noteUserChangedMute(for tabID: UUID, muted: Bool) {
      guard isDuckingActive else { return }
      userOverriddenTabs.insert(tabID)
      guard let record = duckedTabs.removeValue(forKey: tabID) else { return }
      if muted {
        // User muted it: clear any gain multiplier cleanly, never unmute.
        if case .gain = record.mode {
          _ = engine.setMediaDuckingMultiplier(1.0, for: tabID)
        }
      } else {
        // User explicitly unmuted: ensure ducking does not keep it attenuated.
        restoreSingleTab(tabID, record: record, isCurrentlyUserMuted: false)
      }
    }

    /// Called when a tab closes or goes to sleep so no stale record remains.
    func noteTabClosedOrSlept(_ tabID: UUID) {
      duckedTabs.removeValue(forKey: tabID)
      userOverriddenTabs.remove(tabID)
    }

    /// Called when a tab moves between windows; keeps tracking if still live, drops if gone.
    func noteTabMoved(_ tabID: UUID) {
      guard isDuckingActive else { return }
      let liveIDs = Set(engine.allLiveTabSnapshots().map(\.tabID))
      if !liveIDs.contains(tabID) {
        duckedTabs.removeValue(forKey: tabID)
        userOverriddenTabs.remove(tabID)
      }
    }

    // MARK: - Private

    private func sweepAndDuckEligibleTabs() {
      let snapshots = engine.allLiveTabSnapshots()
      let liveIDs = Set(snapshots.map(\.tabID))

      // Prune closed/slept tabs that disappeared without an explicit notification.
      duckedTabs = duckedTabs.filter { liveIDs.contains($0.key) }
      userOverriddenTabs = userOverriddenTabs.intersection(liveIDs)

      for snapshot in snapshots {
        noteTabAudioStateChanged(snapshot)
      }
    }

    private func duckTab(_ snapshot: DuckableTabSnapshot) {
      if snapshot.supportsGainDucking, engine.setMediaDuckingMultiplier(duckGain, for: snapshot.tabID) {
        duckedTabs[snapshot.tabID] = DuckedTabRecord(
          mode: .gain(duckGain), initialUserVolume: snapshot.userVolume)
        return
      }
      if engine.setFallbackMute(true, for: snapshot.tabID) {
        duckedTabs[snapshot.tabID] = DuckedTabRecord(
          mode: .fallbackMute, initialUserVolume: snapshot.userVolume)
      }
    }

    private func restoreSingleTab(
      _ tabID: UUID, record: DuckedTabRecord, isCurrentlyUserMuted: Bool
    ) {
      switch record.mode {
      case .gain:
        _ = engine.setMediaDuckingMultiplier(1.0, for: tabID)
      case .fallbackMute:
        // Never unmute a tab the user muted.
        guard !isCurrentlyUserMuted else { return }
        _ = engine.setFallbackMute(false, for: tabID)
      }
    }

    private func restoreAll() {
      failsafeTask?.cancel()
      failsafeTask = nil

      let currentSnapshots = Dictionary(
        uniqueKeysWithValues: engine.allLiveTabSnapshots().map { ($0.tabID, $0) })
      let toRestore = duckedTabs
      duckedTabs.removeAll()
      userOverriddenTabs.removeAll()

      for (tabID, record) in toRestore {
        guard let snapshot = currentSnapshots[tabID] else { continue }
        restoreSingleTab(tabID, record: record, isCurrentlyUserMuted: snapshot.isUserMuted)
      }
    }

    private func rescheduleFailsafeTimer() {
      failsafeTask?.cancel()
      guard !activeConnections.isEmpty else {
        failsafeTask = nil
        return
      }
      let now = ContinuousClock.Instant.now
      let earliestExpiry = activeConnections.values
        .map { $0.advanced(by: failsafeTimeout) }
        .min() ?? now.advanced(by: failsafeTimeout)
      let delay = max(Duration.zero, now.duration(to: earliestExpiry))

      failsafeTask = Task { @MainActor [weak self] in
        do {
          try await Task.sleep(for: delay)
        } catch {
          return
        }
        guard let self, !Task.isCancelled else { return }
        self.evictExpiredConnections()
      }
    }

    private func evictExpiredConnections() {
      let now = ContinuousClock.Instant.now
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
  /// Pre-Engine-82 stub: `setDuckGain` returns `false` until Engine 82 lands
  /// `ARCChromiumRuntime.setMediaDuckingMultiplier(_:tabID:)`, so the ducker cleanly falls back to
  /// transient engine-level tab mute without modifying Shaar's user-visible mute state.
  @MainActor
  final class NativeBrowserHostAudioDuckingEngine: AudioDuckingEngine {
    private weak var host: NativeBrowserHost?

    init(host: NativeBrowserHost) {
      self.host = host
    }

    func allLiveTabSnapshots() -> [DuckableTabSnapshot] {
      guard let host else { return [] }
      var result: [DuckableTabSnapshot] = []

      let regularEngines =
        host.contexts.values.map(\.engine) + host.miniWindows.values.map(\.engine)
      for engine in regularEngines where !engine.isClosed {
        guard let store = engine.store else { continue }
        for tabID in engine.liveTabs {
          let session = store.media.sessions[tabID]
          let access = engine.mediaAccess[tabID]
          let isUserMuted = engine.tabsMutedByUser.contains(tabID)
          let isAudible = session?.isPlayingUnmuted == true
          let isCapturingCall = (access?.camera == true) || (access?.microphone == true)
          let supportsGain = engine.webKitTabs.page(tabID) == nil
          result.append(
            DuckableTabSnapshot(
              tabID: tabID,
              isPrivate: false,
              isAudible: isAudible,
              isUserMuted: isUserMuted,
              isCapturingCall: isCapturingCall,
              supportsGainDucking: supportsGain,
              userVolume: session?.volume))
        }
      }

      for owner in host.privateWindowOwners where !owner.page.isClosed {
        let store = owner.store
        for tabID in owner.page.liveTabs {
          let session = store.media.sessions[tabID]
          let access = owner.page.mediaAccess[tabID]
          let isAudible = session?.isPlayingUnmuted == true
          let isUserMuted = session?.muted == true
          let isCapturingCall = (access?.camera == true) || (access?.microphone == true)
          let supportsGain = true
          result.append(
            DuckableTabSnapshot(
              tabID: tabID,
              isPrivate: true,
              isAudible: isAudible,
              isUserMuted: isUserMuted,
              isCapturingCall: isCapturingCall,
              supportsGainDucking: supportsGain,
              userVolume: session?.volume))
        }
      }

      return result
    }

    func setMediaDuckingMultiplier(_ multiplier: Double, for tabID: UUID) -> Bool {
      // TODO(Engine 82): wire to `runtime.setMediaDuckingMultiplier(multiplier, tabID: tabID.uuidString)`
      // across regular, mini, and private windows once Engine 82 lands in ChromiumBridge.h.
      _ = multiplier
      _ = tabID
      return false
    }

    func setFallbackMute(_ muted: Bool, for tabID: UUID) -> Bool {
      guard let host else { return false }
      let regularEngines =
        host.contexts.values.map(\.engine) + host.miniWindows.values.map(\.engine)
      for engine in regularEngines where !engine.isClosed && engine.liveTabs.contains(tabID) {
        if let page = engine.webKitTabs.page(tabID) {
          guard engine.webKitTabs.canMute else { return false }
          // Transient mute: intentionally does NOT modify `engine.tabsMutedByUser`.
          page.setMuted(muted)
          return true
        }
        // Transient mute: intentionally does NOT modify `engine.tabsMutedByUser`.
        return engine.runtime.setMuted(muted, tabID: tabID.uuidString)
      }
      for owner in host.privateWindowOwners
      where !owner.page.isClosed && owner.page.liveTabs.contains(tabID) {
        return owner.page.runtime.setMuted(muted, tabID: tabID.uuidString)
      }
      return false
    }
  }
#endif
