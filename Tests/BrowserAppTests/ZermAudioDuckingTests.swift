// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import ChromiumBridge
  import Darwin
  import Foundation
  import Testing

  @testable import ArcusisBrowser

  @MainActor
  private final class FakeAudioDuckingEngine: AudioDuckingEngine {
    struct MultiplierCall: Equatable {
      let tabID: UUID
      let multiplier: Double
    }

    /// Returned verbatim by `allLiveTabSnapshots()` so tests can also simulate duplicate
    /// snapshots when a tab is briefly present in two windows during a move.
    var snapshotList: [DuckableTabSnapshot] = []
    var currentMultipliers: [UUID: Double] = [:]
    var multiplierCalls: [MultiplierCall] = []
    /// Tabs where `setMediaDuckingMultiplier` returns `false` (e.g. WebKit / older engine).
    var failMultiplierForTabs: Set<UUID> = []

    func setSnapshot(_ snapshot: DuckableTabSnapshot) {
      snapshotList.removeAll { $0.tabID == snapshot.tabID }
      snapshotList.append(snapshot)
    }

    func removeSnapshot(_ tabID: UUID) {
      snapshotList.removeAll { $0.tabID == tabID }
    }

    func allLiveTabSnapshots() -> [DuckableTabSnapshot] {
      snapshotList
    }

    func setMediaDuckingMultiplier(_ multiplier: Double, for tabID: UUID) -> Bool {
      multiplierCalls.append(MultiplierCall(tabID: tabID, multiplier: multiplier))
      guard !failMultiplierForTabs.contains(tabID) else { return false }
      currentMultipliers[tabID] = multiplier
      return true
    }
  }

  @MainActor
  private final class DuckingTestHost: ZermLinkHost {
    let ducker: ZermAudioDucker

    init(ducker: ZermAudioDucker) {
      self.ducker = ducker
    }

    func zermCurrentPage() -> ZermLinkPage? { nil }
    func zermListSpaces() throws -> [ZermLinkSpace] { [] }
    func zermSwitchSpace(_ id: UUID) throws {}
    func zermOpenURL(_ url: URL) throws -> UUID { UUID() }
    func zermNewTab() throws {}
    func zermDictationStart(connectionID: Int) throws {
      guard ducker.start(connectionID: connectionID) else {
        throw ZermLinkServiceError.unavailable
      }
    }
    func zermDictationPing(connectionID: Int) throws {
      guard ducker.ping(connectionID: connectionID) else {
        throw ZermLinkServiceError.unavailable
      }
    }
    func zermDictationEnd(connectionID: Int) throws { ducker.stop(connectionID: connectionID) }
    func zermDictationDisconnect(connectionID: Int) {
      ducker.disconnect(connectionID: connectionID)
    }
  }

  @Suite("Zerm Audio Ducking (#4632)")
  struct ZermAudioDuckingTests {
    @MainActor
    private final class RestoreFixture {
      let tab = UUID()
      let clock = ManualDuckingClock()
      let engine = FakeAudioDuckingEngine()
      let ducker: ZermAudioDucker
      var level: Double? { engine.currentMultipliers[tab] }

      init() {
        ducker = ZermAudioDucker(engine: engine, clock: clock)
        attach()
        #expect(ducker.start(connectionID: 1))
        engine.failMultiplierForTabs = [tab]
      }

      func attach() {
        engine.setSnapshot(
          DuckableTabSnapshot(
            tabID: tab, isPrivate: false, isAudible: true, isUserMuted: false,
            isCapturingCall: false))
      }

      func recover() {
        engine.failMultiplierForTabs.removeAll()
        clock.advance(by: .seconds(1))
      }
    }

    @Test @MainActor func retriesRefusedRestoreAfterDisconnect() {
      let f = RestoreFixture()
      f.ducker.disconnect(connectionID: 1)
      #expect(f.level == 0.10)
      f.recover()
      #expect(f.level == 1)
      #expect(!f.clock.hasAlarm)
    }

    @Test @MainActor func stopsRetryingUntilOwnerReturns() {
      let f = RestoreFixture()
      f.ducker.stop(connectionID: 1)
      for _ in 0..<10 { f.clock.advance(by: .seconds(3)) }
      #expect(f.engine.multiplierCalls.count == 5)
      #expect(!f.clock.hasAlarm)
      f.recover()
      #expect(f.level == 0.10)
      f.ducker.noteTabOwnerAvailable(f.tab)
      #expect(f.level == 1)
    }

    @Test @MainActor func restoresTabMissingAtStop() {
      let f = RestoreFixture()
      f.engine.removeSnapshot(f.tab)
      f.ducker.stop(connectionID: 1)
      f.recover()
      #expect(f.engine.multiplierCalls.count == 1)
      f.attach()
      f.ducker.noteTabOwnerAvailable(f.tab)
      #expect(f.level == 1)
    }

    @Test @MainActor func definiteCloseCancelsPendingRestore() {
      let f = RestoreFixture()
      f.ducker.stop(connectionID: 1)
      #expect(f.clock.hasAlarm)
      f.ducker.noteTabClosed(f.tab)
      #expect(!f.clock.hasAlarm)
      f.recover()
      f.ducker.noteTabOwnerAvailable(f.tab)
      #expect(f.engine.multiplierCalls.count == 2)
    }

    @Test @MainActor func newDictationSupersedesPendingReset() {
      let f = RestoreFixture()
      f.ducker.stop(connectionID: 1)
      #expect(f.clock.hasAlarm)
      f.engine.failMultiplierForTabs.removeAll()
      #expect(f.ducker.start(connectionID: 2))
      f.clock.advance(by: .seconds(1))
      f.ducker.noteTabOwnerAvailable(f.tab)
      #expect(f.engine.multiplierCalls.map(\.multiplier) == [0.10, 1, 0.10])
      #expect(f.level == 0.10)
      f.ducker.stop(connectionID: 2)
      #expect(f.level == 1)
    }

    @Test @MainActor func userMuteDuringPendingResetPreventsReducking() {
      let f = RestoreFixture()
      f.ducker.noteUserChangedVolume(for: f.tab)
      f.ducker.noteUserChangedMute(for: f.tab, muted: true)
      f.recover()
      #expect(f.ducker.ping(connectionID: 1))
      #expect(f.level == 1)
      #expect(f.ducker.duckedTabIDs.isEmpty)
    }

    @Test @MainActor func quitFlushesPendingRestoreWithoutTimer() {
      let f = RestoreFixture()
      f.ducker.stop(connectionID: 1)
      f.engine.failMultiplierForTabs.removeAll()
      f.ducker.stopAll()
      #expect(f.level == 1)
      #expect(!f.clock.hasAlarm)
    }

    @Test @MainActor func ducksRegularAndPrivateAudibleTabsAndRestoresOnStop() {
      let engine = FakeAudioDuckingEngine()
      let regularTab = UUID()
      let privateTab = UUID()
      let silentTab = UUID()

      engine.setSnapshot(
        DuckableTabSnapshot(
          tabID: regularTab, isPrivate: false, isAudible: true, isUserMuted: false,
          isCapturingCall: false))
      engine.setSnapshot(
        DuckableTabSnapshot(
          tabID: privateTab, isPrivate: true, isAudible: true, isUserMuted: false,
          isCapturingCall: false))
      engine.setSnapshot(
        DuckableTabSnapshot(
          tabID: silentTab, isPrivate: false, isAudible: false, isUserMuted: false,
          isCapturingCall: false))

      let ducker = ZermAudioDucker(engine: engine)
      #expect(ducker.start(connectionID: 1))

      #expect(ducker.isDuckingActive)
      #expect(engine.currentMultipliers[regularTab] == 0.10)
      #expect(engine.currentMultipliers[privateTab] == 0.10)
      #expect(engine.currentMultipliers[silentTab] == nil)

      ducker.stop(connectionID: 1)

      #expect(!ducker.isDuckingActive)
      #expect(engine.currentMultipliers[regularTab] == 1.0)
      #expect(engine.currentMultipliers[privateTab] == 1.0)
      #expect(engine.currentMultipliers[silentTab] == nil)
    }

    @Test @MainActor func forgetMediaMidDictationStillRestoresLivingTabToOne() {
      let engine = FakeAudioDuckingEngine()
      let musicTab = UUID()
      engine.setSnapshot(
        DuckableTabSnapshot(
          tabID: musicTab, isPrivate: false, isAudible: true, isUserMuted: false,
          isCapturingCall: false))

      let ducker = ZermAudioDucker(engine: engine)
      #expect(ducker.start(connectionID: 1))
      #expect(engine.currentMultipliers[musicTab] == 0.10)

      // forgetMedia() fires mid-dictation (e.g. navigation or media reset) while tab still lives.
      ducker.noteTabMediaForgotten(musicTab)
      #expect(!ducker.duckedTabIDs.contains(musicTab))

      // Dictation ends -> still-living tab MUST receive 1.0 so it is never stuck quiet.
      ducker.stop(connectionID: 1)
      #expect(engine.currentMultipliers[musicTab] == 1.0)
    }

    @Test @MainActor func windowMoveWithDuplicateSnapshotsDoesNotTrapAndStillRestores() {
      let engine = FakeAudioDuckingEngine()
      let movingTab = UUID()
      let snap = DuckableTabSnapshot(
        tabID: movingTab, isPrivate: false, isAudible: true, isUserMuted: false,
        isCapturingCall: false)
      // Simulate tab briefly appearing in two windows at once during a move.
      engine.snapshotList = [snap, snap]

      let ducker = ZermAudioDucker(engine: engine)
      #expect(ducker.start(connectionID: 1))
      #expect(engine.currentMultipliers[movingTab] == 0.10)

      // Move drops media record on source window while tab stays live on destination window.
      ducker.noteTabMediaForgotten(movingTab)
      engine.snapshotList = [snap]

      ducker.stop(connectionID: 1)
      #expect(engine.currentMultipliers[movingTab] == 1.0)
    }

    @Test @MainActor func failureToLowerAnyAudibleTabRollsBackAndReturnsUnavailable() {
      let engine = FakeAudioDuckingEngine()
      let chromiumTab = UUID()
      let webKitTab = UUID()
      engine.failMultiplierForTabs.insert(webKitTab)

      engine.setSnapshot(
        DuckableTabSnapshot(
          tabID: chromiumTab, isPrivate: false, isAudible: true, isUserMuted: false,
          isCapturingCall: false))
      engine.setSnapshot(
        DuckableTabSnapshot(
          tabID: webKitTab, isPrivate: false, isAudible: true, isUserMuted: false,
          isCapturingCall: false))

      let ducker = ZermAudioDucker(engine: engine)
      let host = DuckingTestHost(ducker: ducker)
      let service = ZermLinkService(host: host)

      let response = service.handle(
        ZermLinkRequest(id: .integer(1), op: "dictation_start"), connectionID: 1)
      #expect(!response.ok)
      #expect(response.error?.code == .unavailable)
      #expect(!ducker.isDuckingActive)
      // If chromiumTab was lowered before webKitTab failed, it MUST have been rolled back to 1.0.
      if let mult = engine.currentMultipliers[chromiumTab] {
        #expect(mult == 1.0)
      }
    }

    @Test @MainActor func pureAudioContextTabWithoutMediaSessionRollsBackAndReturnsUnavailable() {
      let engine = FakeAudioDuckingEngine()
      let musicTab = UUID()
      let audioContextTab = UUID()

      engine.setSnapshot(
        DuckableTabSnapshot(
          tabID: musicTab, isPrivate: false, isAudible: true, hasMediaSessionPlayer: true,
          isUserMuted: false, isCapturingCall: false))
      let acSnap = DuckableTabSnapshot.make(
        tabID: audioContextTab,
        isPrivate: false,
        engineAudible: true,
        mediaSession: nil,
        isUserMuted: false,
        mediaAccess: nil)
      #expect(acSnap.isAudible)
      #expect(!acSnap.hasMediaSessionPlayer)
      engine.setSnapshot(acSnap)

      let ducker = ZermAudioDucker(engine: engine)
      let host = DuckingTestHost(ducker: ducker)
      let service = ZermLinkService(host: host)

      let response = service.handle(
        ZermLinkRequest(id: .integer(1), op: "dictation_start"), connectionID: 1)
      #expect(!response.ok)
      #expect(response.error?.code == .unavailable)
      #expect(!ducker.isDuckingActive)
      if let mult = engine.currentMultipliers[musicTab] {
        #expect(mult == 1.0)
      }
      #expect(engine.currentMultipliers[audioContextTab] == nil)
    }

    @Test @MainActor func preservesUserMutedTabsAndExplicitUserVolumeChangesOnly() {
      let engine = FakeAudioDuckingEngine()
      let preMutedTab = UUID()
      let musicTab = UUID()

      engine.setSnapshot(
        DuckableTabSnapshot(
          tabID: preMutedTab, isPrivate: false, isAudible: false, isUserMuted: true,
          isCapturingCall: false))
      engine.setSnapshot(
        DuckableTabSnapshot(
          tabID: musicTab, isPrivate: false, isAudible: true, isUserMuted: false,
          isCapturingCall: false))

      let ducker = ZermAudioDucker(engine: engine)
      #expect(ducker.start(connectionID: 1))
      #expect(engine.currentMultipliers[preMutedTab] == nil)
      #expect(engine.currentMultipliers[musicTab] == 0.10)

      // Page-initiated media update (e.g. song fade/ad) does NOT un-duck.
      ducker.noteTabAudioStateChanged(
        DuckableTabSnapshot(
          tabID: musicTab, isPrivate: false, isAudible: true, isUserMuted: false,
          isCapturingCall: false))
      #expect(engine.currentMultipliers[musicTab] == 0.10)

      // Explicit user volume change via Shaar UI wins and is not re-ducked on ping.
      ducker.noteUserChangedVolume(for: musicTab)
      #expect(engine.currentMultipliers[musicTab] == 1.0)
      ducker.ping(connectionID: 1)
      #expect(engine.currentMultipliers[musicTab] == 1.0)

      ducker.stop(connectionID: 1)
      #expect(engine.currentMultipliers[preMutedTab] == nil)
    }

    @Test @MainActor func lateOrUnknownDictationPingReturnsUnavailableAndDoesNotReDuck() {
      let engine = FakeAudioDuckingEngine()
      let musicTab = UUID()
      engine.setSnapshot(
        DuckableTabSnapshot(
          tabID: musicTab, isPrivate: false, isAudible: true, isUserMuted: false,
          isCapturingCall: false))

      let ducker = ZermAudioDucker(engine: engine)
      let host = DuckingTestHost(ducker: ducker)
      let service = ZermLinkService(host: host)

      // Ping for unknown connection -> unavailable.
      let unknownResp = service.handle(
        ZermLinkRequest(id: .integer(1), op: "dictation_ping"), connectionID: 99)
      #expect(!unknownResp.ok)
      #expect(unknownResp.error?.code == .unavailable)

      #expect(ducker.start(connectionID: 1))
      ducker.stop(connectionID: 1)
      #expect(!ducker.isDuckingActive)
      #expect(engine.currentMultipliers[musicTab] == 1.0)

      let callsAfterStop = engine.multiplierCalls.count
      // Late dictation_ping after dictation_end -> unavailable, does NOT re-lower tabs.
      let lateResp = service.handle(
        ZermLinkRequest(id: .integer(2), op: "dictation_ping"), connectionID: 1)
      #expect(!lateResp.ok)
      #expect(lateResp.error?.code == .unavailable)
      #expect(!ducker.isDuckingActive)
      #expect(engine.currentMultipliers[musicTab] == 1.0)
      #expect(engine.multiplierCalls.count == callsAfterStop)
    }

    @Test @MainActor func pingRollsBackAndReturnsUnavailableWhenMidDictationTabCannotBeLowered() {
      let engine = FakeAudioDuckingEngine()
      let musicTab = UUID()
      let audioContextTab = UUID()

      engine.setSnapshot(
        DuckableTabSnapshot(
          tabID: musicTab, isPrivate: false, isAudible: true, hasMediaSessionPlayer: true,
          isUserMuted: false, isCapturingCall: false))

      let ducker = ZermAudioDucker(engine: engine)
      let host = DuckingTestHost(ducker: ducker)
      let service = ZermLinkService(host: host)

      let startResp = service.handle(
        ZermLinkRequest(id: .integer(1), op: "dictation_start"), connectionID: 1)
      #expect(startResp.ok)
      #expect(engine.currentMultipliers[musicTab] == 0.10)

      // A pure AudioContext tab starts playing mid-dictation -> ping rolls back & returns unavailable.
      engine.setSnapshot(
        DuckableTabSnapshot.make(
          tabID: audioContextTab, isPrivate: false, engineAudible: true, mediaSession: nil,
          isUserMuted: false, mediaAccess: nil))

      let pingResp = service.handle(
        ZermLinkRequest(id: .integer(2), op: "dictation_ping"), connectionID: 1)
      #expect(!pingResp.ok)
      #expect(pingResp.error?.code == .unavailable)
      #expect(!ducker.isDuckingActive)
      #expect(engine.currentMultipliers[musicTab] == 1.0)
    }

    @Test @MainActor func protectsActiveCameraAndMicrophoneCalls() {
      let engine = FakeAudioDuckingEngine()
      let activeCallTab = UUID()
      let lateCallTab = UUID()

      engine.setSnapshot(
        DuckableTabSnapshot(
          tabID: activeCallTab, isPrivate: false, isAudible: true, isUserMuted: false,
          isCapturingCall: true))
      engine.setSnapshot(
        DuckableTabSnapshot(
          tabID: lateCallTab, isPrivate: false, isAudible: true, isUserMuted: false,
          isCapturingCall: false))

      let ducker = ZermAudioDucker(engine: engine)
      #expect(ducker.start(connectionID: 1))
      #expect(engine.currentMultipliers[activeCallTab] == nil)
      #expect(engine.currentMultipliers[lateCallTab] == 0.10)

      // Call starts mid-dictation on `lateCallTab` -> immediately restored.
      let callNow = DuckableTabSnapshot(
        tabID: lateCallTab, isPrivate: false, isAudible: true, isUserMuted: false,
        isCapturingCall: true)
      engine.setSnapshot(callNow)
      ducker.noteTabAudioStateChanged(callNow)
      #expect(engine.currentMultipliers[lateCallTab] == 1.0)
    }

    @Test @MainActor func ducksTabThatStartsPlayingMidDictation() {
      let engine = FakeAudioDuckingEngine()
      let lateTab = UUID()
      engine.setSnapshot(
        DuckableTabSnapshot(
          tabID: lateTab, isPrivate: false, isAudible: false, isUserMuted: false,
          isCapturingCall: false))

      let ducker = ZermAudioDucker(engine: engine)
      #expect(ducker.start(connectionID: 1))
      #expect(engine.currentMultipliers[lateTab] == nil)

      let playingNow = DuckableTabSnapshot(
        tabID: lateTab, isPrivate: false, isAudible: true, isUserMuted: false,
        isCapturingCall: false)
      engine.setSnapshot(playingNow)
      ducker.noteTabAudioStateChanged(playingNow)
      #expect(engine.currentMultipliers[lateTab] == 0.10)

      ducker.stop(connectionID: 1)
      #expect(engine.currentMultipliers[lateTab] == 1.0)
    }

    @Test @MainActor func closedTabSkippedCleanlyOnRestore() {
      let engine = FakeAudioDuckingEngine()
      let closingTab = UUID()
      engine.setSnapshot(
        DuckableTabSnapshot(
          tabID: closingTab, isPrivate: false, isAudible: true, isUserMuted: false,
          isCapturingCall: false))

      let ducker = ZermAudioDucker(engine: engine)
      #expect(ducker.start(connectionID: 1))
      engine.removeSnapshot(closingTab)

      let callsBeforeStop = engine.multiplierCalls.count
      ducker.stop(connectionID: 1)
      #expect(engine.multiplierCalls.count == callsBeforeStop)
    }

    @Test @MainActor func continuousDuckingClockFiresUnlessCancelled() async throws {
      let clock = ContinuousDuckingClock()
      var fired = 0
      let alarm = try #require(clock.schedule(after: .milliseconds(1)) { fired += 1 })
      await alarm.value
      #expect(fired == 1)

      let cancelled = try #require(clock.schedule(after: .milliseconds(1)) { fired += 1 })
      cancelled.cancel()
      await cancelled.value
      #expect(fired == 1)
    }

    @Test @MainActor func failsafeAutoRestoresWhenPingsStopAndPingExtendsLifetime() {
      let engine = FakeAudioDuckingEngine()
      let musicTab = UUID()
      engine.setSnapshot(
        DuckableTabSnapshot(
          tabID: musicTab, isPrivate: false, isAudible: true, isUserMuted: false,
          isCapturingCall: false))

      let clock = ManualDuckingClock()
      let ducker = ZermAudioDucker(engine: engine, clock: clock)
      #expect(ducker.start(connectionID: 1))
      #expect(engine.currentMultipliers[musicTab] == 0.10)

      clock.advance(by: .seconds(4))
      #expect(ducker.ping(connectionID: 1))
      clock.advance(by: .seconds(4))
      #expect(ducker.isDuckingActive)
      #expect(engine.currentMultipliers[musicTab] == 0.10)

      clock.advance(by: .seconds(1))
      #expect(!ducker.isDuckingActive)
      #expect(engine.currentMultipliers[musicTab] == 1.0)
    }

    @Test func socketDisconnectImmediatelyRestoresDuckedTabs() async throws {
      let dir = URL(filePath: "/tmp", directoryHint: .isDirectory)
        .appending(path: "zl-duck-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: dir) }
      let socketPath = dir.appending(path: "zerm-link.sock").path

      let musicTab = UUID()
      let (engine, ducker, host, control) = await MainActor.run {
        let engine = FakeAudioDuckingEngine()
        engine.setSnapshot(
          DuckableTabSnapshot(
            tabID: musicTab, isPrivate: false, isAudible: true, isUserMuted: false,
            isCapturingCall: false))
        let ducker = ZermAudioDucker(engine: engine)
        let host = DuckingTestHost(ducker: ducker)
        let control = ZermLinkControl(
          path: socketPath, verifier: ZermPeerVerifier(debugCheck: { _ in .allowed }))
        control.start(host: host, ducker: ducker)
        return (engine, ducker, host, control)
      }
      _ = host
      defer { Task { @MainActor in control.stop() } }

      let fd = socket(AF_UNIX, SOCK_STREAM, 0)
      try #require(fd >= 0)
      var address = sockaddr_un()
      address.sun_family = sa_family_t(AF_UNIX)
      let bytes = Array(socketPath.utf8) + [0]
      withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
      let connected = withUnsafePointer(to: &address) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
        }
      }
      try #require(connected)

      let startFrame = Data("{\"version\":1,\"id\":1,\"op\":\"dictation_start\"}\n".utf8)
      startFrame.withUnsafeBytes { raw in
        _ = Darwin.write(fd, raw.baseAddress!, startFrame.count)
      }

      var reply = Data()
      var byte: UInt8 = 0
      while true {
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&pfd, 1, 2000) > 0, Darwin.read(fd, &byte, 1) == 1 else { break }
        if byte == UInt8(ascii: "\n") { break }
        reply.append(byte)
      }
      let obj = try #require(
        try JSONSerialization.jsonObject(with: reply) as? [String: Any])
      #expect(obj["ok"] as? Bool == true)
      #expect(await MainActor.run { engine.currentMultipliers[musicTab] } == 0.10)

      // Simulate Zerm crash / abrupt disconnect without sending dictation_end.
      close(fd)

      let deadline = ContinuousClock.Instant.now + .seconds(2)
      while ContinuousClock.Instant.now < deadline {
        if await MainActor.run(body: { !ducker.isDuckingActive }) { break }
        try await Task.sleep(for: .milliseconds(20))
      }

      #expect(await MainActor.run { !ducker.isDuckingActive })
      #expect(await MainActor.run { engine.currentMultipliers[musicTab] } == 1.0)
    }

    @Test @MainActor func nativeHostEngineRoutesExactMultipliersToChromiumBridge() async throws {
      let runtime = DuckingBridgeProbeRuntime()
      let regularTab = BrowserTab(url: try #require(URL(string: "https://music.example/")))
      let regularProfile = BrowserProfile(name: "Test")
      let regularSpace = BrowserSpace(
        profileID: regularProfile.id, name: "Main", symbol: "globe", tint: .ocean,
        tabs: [regularTab], selectedTabID: regularTab.id)
      let regularStore = BrowserStore(
        session: try BrowserSession(
          profiles: [regularProfile], spaces: [regularSpace], selectedSpaceID: regularSpace.id))
      let browserEngine = try BrowserEngine(
        events: BrowserRuntimeEvents(runtime: runtime), windowID: "duck-win", store: regularStore,
        presentsNativePanels: false)
      defer {
        browserEngine.suspensionTask?.cancel()
        browserEngine.memoryPressureSource?.cancel()
        browserEngine.memoryPressureSource = nil
      }
      regularStore.library.onLoad = nil
      browserEngine.reconcile()
      try await waitUntil { browserEngine.liveTabs.contains(regularTab.id) }

      let privateTab = BrowserTab(url: try #require(URL(string: "https://private.example/")))
      let privateProfile = BrowserProfile(name: "Private")
      let privateSpace = BrowserSpace(
        profileID: privateProfile.id, name: "Private", symbol: "eye.slash", tint: .ocean,
        tabs: [privateTab], selectedTabID: privateTab.id)
      let privateStore = BrowserStore(
        session: try BrowserSession(
          profiles: [privateProfile], spaces: [privateSpace], selectedSpaceID: privateSpace.id))
      let privateSession = PrivatePageSession(
        runtime: runtime, contextID: "priv-ctx", windowID: "priv-win",
        firstTabID: privateTab.id, store: privateStore)
      defer {
        privateSession.suspensionTask?.cancel()
        privateSession.memoryPressureSource?.cancel()
        privateSession.memoryPressureSource = nil
      }

      regularStore.media.update(
        regularTab.id,
        state: MediaSessionState(playbackState: .playing, muted: false, silent: false))
      // Private tabs report audibility without publishing a regular media session.
      privateSession.sleepingTabs.noteSignal(privateTab.id, audible: true, capturing: false)

      let adapter = NativeBrowserHostAudioDuckingEngine(
        regularEngines: { [browserEngine] },
        privateSessions: { [privateSession] })

      // Verify baseline 1.0 reaches the bridge directly for both regular and private tabs.
      #expect(adapter.setMediaDuckingMultiplier(1.0, for: regularTab.id))
      #expect(adapter.setMediaDuckingMultiplier(1.0, for: privateTab.id))
      #expect(
        runtime.duckingCalls == [
          .init(tabID: regularTab.id.uuidString, multiplier: 1.0),
          .init(tabID: privateTab.id.uuidString, multiplier: 1.0),
        ])

      // Verify ZermAudioDucker lowers both tabs to exact 0.10 and restores both to exact 1.0.
      runtime.duckingCalls.removeAll()
      let clock = ManualDuckingClock()
      let ducker = ZermAudioDucker(engine: adapter, clock: clock)
      try #require(ducker.start(connectionID: 1))
      let startMultipliers = Dictionary(
        uniqueKeysWithValues: runtime.duckingCalls.map { ($0.tabID, $0.multiplier) })
      #expect(
        startMultipliers == [
          regularTab.id.uuidString: 0.10,
          privateTab.id.uuidString: 0.10,
        ])

      runtime.duckingCalls.removeAll()
      ducker.stop(connectionID: 1)
      let stopMultipliers = Dictionary(
        uniqueKeysWithValues: runtime.duckingCalls.map { ($0.tabID, $0.multiplier) })
      #expect(
        stopMultipliers == [
          regularTab.id.uuidString: 1.0,
          privateTab.id.uuidString: 1.0,
        ])

      #expect(runtime.privateGains == [1, 0.10, 1])
      runtime.privatePlayerAvailable = false
      #expect(!ducker.start(connectionID: 2))
      runtime.privatePlayerAvailable = true
      #expect(ducker.start(connectionID: 3))
      runtime.failTabIDs = [privateTab.id.uuidString]
      ducker.stop(connectionID: 3)
      runtime.failTabIDs.removeAll()
      runtime.privatePlayerAvailable = false
      clock.advance(by: .seconds(1))
      #expect(runtime.privateGains.suffix(3) == [0.10, 1, 1])
    }

    @Test @MainActor func nativeHostEngineRollsBackOnBridgeFailureAndRejectsAudioContext()
      async throws
    {
      let runtime = DuckingBridgeProbeRuntime()
      let mediaTab = BrowserTab(url: try #require(URL(string: "https://media.example/")))
      let audioContextTab = BrowserTab(url: try #require(URL(string: "https://synth.example/")))
      let profile = BrowserProfile(name: "Test")
      let space = BrowserSpace(
        profileID: profile.id, name: "Main", symbol: "globe", tint: .ocean,
        tabs: [mediaTab, audioContextTab], selectedTabID: mediaTab.id)
      let store = BrowserStore(
        session: try BrowserSession(
          profiles: [profile], spaces: [space], selectedSpaceID: space.id))
      let browserEngine = try BrowserEngine(
        events: BrowserRuntimeEvents(runtime: runtime), windowID: "duck-fail-win", store: store,
        presentsNativePanels: false)
      defer {
        browserEngine.suspensionTask?.cancel()
        browserEngine.memoryPressureSource?.cancel()
        browserEngine.memoryPressureSource = nil
      }
      store.library.onLoad = nil
      browserEngine.reconcile()
      try await waitUntil {
        browserEngine.liveTabs.contains(mediaTab.id)
          && browserEngine.liveTabs.contains(audioContextTab.id)
      }

      let adapter = NativeBrowserHostAudioDuckingEngine(
        regularEngines: { [browserEngine] },
        privateSessions: { [] })
      let ducker = ZermAudioDucker(engine: adapter)

      // 1. Unknown tab returns false without hitting the bridge.
      #expect(!adapter.setMediaDuckingMultiplier(0.10, for: UUID()))
      #expect(runtime.duckingCalls.isEmpty)

      // 2. Pure Web Audio `AudioContext` (audible without media session) stays unavailable for
      // 0.3.8: never sent to bridge, and rolls back any lowered sibling tab to 1.0.
      store.media.update(
        mediaTab.id, state: MediaSessionState(playbackState: .playing, muted: false, silent: false))
      browserEngine.sleepingTabs.noteSignal(audioContextTab.id, audible: true, capturing: false)
      #expect(!ducker.start(connectionID: 1))
      #expect(!ducker.isDuckingActive)
      #expect(!runtime.duckingCalls.contains { $0.tabID == audioContextTab.id.uuidString })
      let mediaCalls = runtime.duckingCalls.filter { $0.tabID == mediaTab.id.uuidString }
      if !mediaCalls.isEmpty {
        #expect(mediaCalls.map(\.multiplier) == [0.10, 1.0])
      }

      // 3. Bridge returning false on a media tab fails cleanly without activating ducking.
      browserEngine.sleepingTabs.noteSignal(audioContextTab.id, audible: false, capturing: false)
      runtime.duckingCalls.removeAll()
      runtime.failTabIDs = [mediaTab.id.uuidString]
      #expect(!ducker.start(connectionID: 2))
      #expect(!ducker.isDuckingActive)
      #expect(
        runtime.duckingCalls == [
          .init(tabID: mediaTab.id.uuidString, multiplier: 0.10)
        ])
    }
  }

  @MainActor
  private final class ManualDuckingClock: DuckingClock {
    private(set) var now = ContinuousClock.Instant.now
    private var alarms:
      [(deadline: ContinuousClock.Instant, token: Task<Void, Never>, fire: @MainActor () -> Void)] =
        []
    var hasAlarm: Bool { alarms.contains { !$0.token.isCancelled } }

    func schedule(after delay: Duration, fire: @escaping @MainActor () -> Void) -> Task<
      Void, Never
    >? {
      let token = Task<Void, Never> {}
      alarms.append((now.advanced(by: delay), token, fire))
      return token
    }

    func advance(by duration: Duration) {
      now = now.advanced(by: duration)
      let due = alarms.filter { $0.deadline <= now }
      alarms.removeAll { $0.deadline <= now }
      for alarm in due where !alarm.token.isCancelled { alarm.fire() }
    }
  }

  private final class DuckingBridgeProbeRuntime: ARCChromiumRuntime, @unchecked Sendable {
    struct Call: Equatable {
      let tabID: String
      let multiplier: Double
    }

    nonisolated(unsafe) var tabOwners: [String: (windowID: String, profileID: String)] = [:]
    nonisolated(unsafe) var duckingCalls: [Call] = []
    nonisolated(unsafe) var failTabIDs: Set<String> = []

    override func isWindowOpenID(_ windowID: String) -> Bool { true }

    override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
      completion(nil)
    }

    override func openTabID(
      _ tabID: String, profileID: String, windowID: String, url: String
    ) throws {
      tabOwners[tabID] = (windowID, profileID)
    }

    override func windowID(forTabID tabID: String) -> String? { tabOwners[tabID]?.windowID }

    override func profileID(forTabID tabID: String) -> String? { tabOwners[tabID]?.profileID }

    override func activateProfileID(_ profileID: String, windowID: String) {}

    override func activateTabID(_ tabID: String) {}

    override func extensions(forProfileID profileID: String) -> [[String: Any]] { [] }

    override func placeTabIDs(
      _ tabIDs: [String], pinnedIDs: [String], profileID: String, windowID: String
    ) -> Bool {
      true
    }

    override func refreshDownloads(forProfileID profileID: String) {}

    nonisolated(unsafe) var privateGains: [Double] = []
    nonisolated(unsafe) var privatePlayerAvailable = true

    override func setPrivateMediaDuckingMultiplier(
      _ multiplier: Double, tabID: String, windowID: String, contextID: String
    ) -> Bool {
      guard windowID == "priv-win", contextID == "priv-ctx" else { return false }
      guard multiplier == 1 || privatePlayerAvailable else { return false }
      privateGains.append(multiplier)
      duckingCalls.append(Call(tabID: tabID, multiplier: multiplier))
      return !failTabIDs.contains(tabID)
    }

    override func setMediaDuckingMultiplier(_ multiplier: Double, tabID: String) -> Bool {
      duckingCalls.append(Call(tabID: tabID, multiplier: multiplier))
      return !failTabIDs.contains(tabID)
    }
  }

  @MainActor
  private func waitUntil(
    timeout: Duration = .seconds(2),
    condition: @MainActor () -> Bool
  ) async throws {
    let deadline = ContinuousClock.Instant.now + timeout
    while !condition() {
      if ContinuousClock.Instant.now >= deadline {
        Issue.record("Timed out waiting for BrowserEngine liveTabs")
        return
      }
      try await Task.sleep(for: .milliseconds(10))
    }
  }
#endif
