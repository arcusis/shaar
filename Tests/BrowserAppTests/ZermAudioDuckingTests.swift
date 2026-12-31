// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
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
    func zermDictationDisconnect(connectionID: Int) { ducker.disconnect(connectionID: connectionID) }
  }

  @Suite("Zerm Audio Ducking (#4632)")
  struct ZermAudioDuckingTests {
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

    @Test @MainActor func failsafeAutoRestoresWhenPingsStopAndPingExtendsLifetime() async throws {
      let engine = FakeAudioDuckingEngine()
      let musicTab = UUID()
      engine.setSnapshot(
        DuckableTabSnapshot(
          tabID: musicTab, isPrivate: false, isAudible: true, isUserMuted: false,
          isCapturingCall: false))

      let ducker = ZermAudioDucker(engine: engine, failsafeTimeout: .milliseconds(120))
      #expect(ducker.start(connectionID: 1))
      #expect(engine.currentMultipliers[musicTab] == 0.10)

      try await Task.sleep(for: .milliseconds(70))
      ducker.ping(connectionID: 1)
      try await Task.sleep(for: .milliseconds(70))
      #expect(ducker.isDuckingActive)
      #expect(engine.currentMultipliers[musicTab] == 0.10)

      try await Task.sleep(for: .milliseconds(180))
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
      let (engine, ducker, control) = await MainActor.run {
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
        return (engine, ducker, control)
      }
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
  }
#endif
