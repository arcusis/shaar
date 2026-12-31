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

    struct FallbackMuteCall: Equatable {
      let tabID: UUID
      let muted: Bool
    }

    var snapshots: [UUID: DuckableTabSnapshot] = [:]
    var currentMultipliers: [UUID: Double] = [:]
    var currentFallbackMutes: [UUID: Bool] = [:]
    var multiplierCalls: [MultiplierCall] = []
    var fallbackMuteCalls: [FallbackMuteCall] = []
    /// Tabs where `setMediaDuckingMultiplier` returns `false` (simulating unavailable/unsupported).
    var failMultiplierForTabs: Set<UUID> = []

    func allLiveTabSnapshots() -> [DuckableTabSnapshot] {
      Array(snapshots.values)
    }

    func setMediaDuckingMultiplier(_ multiplier: Double, for tabID: UUID) -> Bool {
      multiplierCalls.append(MultiplierCall(tabID: tabID, multiplier: multiplier))
      guard !failMultiplierForTabs.contains(tabID) else { return false }
      currentMultipliers[tabID] = multiplier
      return true
    }

    func setFallbackMute(_ muted: Bool, for tabID: UUID) -> Bool {
      fallbackMuteCalls.append(FallbackMuteCall(tabID: tabID, muted: muted))
      currentFallbackMutes[tabID] = muted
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
    func zermDictationStart(connectionID: Int) throws { ducker.start(connectionID: connectionID) }
    func zermDictationPing(connectionID: Int) throws { ducker.ping(connectionID: connectionID) }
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

      engine.snapshots[regularTab] = DuckableTabSnapshot(
        tabID: regularTab, isPrivate: false, isAudible: true, isUserMuted: false,
        isCapturingCall: false, supportsGainDucking: true, userVolume: 0.8)
      engine.snapshots[privateTab] = DuckableTabSnapshot(
        tabID: privateTab, isPrivate: true, isAudible: true, isUserMuted: false,
        isCapturingCall: false, supportsGainDucking: true, userVolume: 1.0)
      engine.snapshots[silentTab] = DuckableTabSnapshot(
        tabID: silentTab, isPrivate: false, isAudible: false, isUserMuted: false,
        isCapturingCall: false, supportsGainDucking: true, userVolume: 1.0)

      let ducker = ZermAudioDucker(engine: engine)
      ducker.start(connectionID: 1)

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

    @Test @MainActor func preservesUserMutedTabsBeforeAndDuringDictation() {
      let engine = FakeAudioDuckingEngine()
      let preMutedTab = UUID()
      let mutedMidDictationTab = UUID()

      engine.snapshots[preMutedTab] = DuckableTabSnapshot(
        tabID: preMutedTab, isPrivate: false, isAudible: false, isUserMuted: true,
        isCapturingCall: false, supportsGainDucking: false, userVolume: nil)
      engine.snapshots[mutedMidDictationTab] = DuckableTabSnapshot(
        tabID: mutedMidDictationTab, isPrivate: false, isAudible: true, isUserMuted: false,
        isCapturingCall: false, supportsGainDucking: false, userVolume: nil)

      let ducker = ZermAudioDucker(engine: engine)
      ducker.start(connectionID: 1)

      #expect(engine.currentFallbackMutes[preMutedTab] == nil)
      #expect(engine.currentFallbackMutes[mutedMidDictationTab] == true)

      // User mutes the second tab during dictation.
      engine.snapshots[mutedMidDictationTab] = DuckableTabSnapshot(
        tabID: mutedMidDictationTab, isPrivate: false, isAudible: false, isUserMuted: true,
        isCapturingCall: false, supportsGainDucking: false, userVolume: nil)
      ducker.noteUserChangedMute(for: mutedMidDictationTab, muted: true)

      let muteCallsBeforeStop = engine.fallbackMuteCalls.count
      ducker.stop(connectionID: 1)

      // Restore MUST NOT unmute either user-muted tab.
      #expect(engine.fallbackMuteCalls.count == muteCallsBeforeStop)
      #expect(engine.currentFallbackMutes[preMutedTab] == nil)
    }

    @Test @MainActor func preservesUserVolumeChangeDuringDictation() {
      let engine = FakeAudioDuckingEngine()
      let musicTab = UUID()
      engine.snapshots[musicTab] = DuckableTabSnapshot(
        tabID: musicTab, isPrivate: false, isAudible: true, isUserMuted: false,
        isCapturingCall: false, supportsGainDucking: true, userVolume: 0.7)

      let ducker = ZermAudioDucker(engine: engine)
      ducker.start(connectionID: 1)
      #expect(engine.currentMultipliers[musicTab] == 0.10)

      // User adjusts volume to 0.4 during dictation -> user wins.
      engine.snapshots[musicTab] = DuckableTabSnapshot(
        tabID: musicTab, isPrivate: false, isAudible: true, isUserMuted: false,
        isCapturingCall: false, supportsGainDucking: true, userVolume: 0.4)
      ducker.noteTabAudioStateChanged(engine.snapshots[musicTab]!)

      #expect(engine.currentMultipliers[musicTab] == 1.0)
      #expect(!ducker.duckedTabIDs.contains(musicTab))

      // Subsequent ping must NOT re-duck the user-overridden tab.
      ducker.ping(connectionID: 1)
      #expect(engine.currentMultipliers[musicTab] == 1.0)

      ducker.stop(connectionID: 1)
      #expect(engine.currentMultipliers[musicTab] == 1.0)
    }

    @Test @MainActor func protectsActiveCameraAndMicrophoneCalls() {
      let engine = FakeAudioDuckingEngine()
      let activeCallTab = UUID()
      let lateCallTab = UUID()

      engine.snapshots[activeCallTab] = DuckableTabSnapshot(
        tabID: activeCallTab, isPrivate: false, isAudible: true, isUserMuted: false,
        isCapturingCall: true, supportsGainDucking: true, userVolume: 1.0)
      engine.snapshots[lateCallTab] = DuckableTabSnapshot(
        tabID: lateCallTab, isPrivate: false, isAudible: true, isUserMuted: false,
        isCapturingCall: false, supportsGainDucking: true, userVolume: 1.0)

      let ducker = ZermAudioDucker(engine: engine)
      ducker.start(connectionID: 1)

      #expect(engine.currentMultipliers[activeCallTab] == nil)
      #expect(engine.currentMultipliers[lateCallTab] == 0.10)

      // Call starts mid-dictation on `lateCallTab` -> immediately restored.
      engine.snapshots[lateCallTab] = DuckableTabSnapshot(
        tabID: lateCallTab, isPrivate: false, isAudible: true, isUserMuted: false,
        isCapturingCall: true, supportsGainDucking: true, userVolume: 1.0)
      ducker.noteTabAudioStateChanged(engine.snapshots[lateCallTab]!)

      #expect(engine.currentMultipliers[lateCallTab] == 1.0)
      #expect(!ducker.duckedTabIDs.contains(lateCallTab))
    }

    @Test @MainActor func ducksTabThatStartsPlayingMidDictation() {
      let engine = FakeAudioDuckingEngine()
      let lateTab = UUID()
      engine.snapshots[lateTab] = DuckableTabSnapshot(
        tabID: lateTab, isPrivate: false, isAudible: false, isUserMuted: false,
        isCapturingCall: false, supportsGainDucking: true, userVolume: 1.0)

      let ducker = ZermAudioDucker(engine: engine)
      ducker.start(connectionID: 1)
      #expect(engine.currentMultipliers[lateTab] == nil)

      engine.snapshots[lateTab] = DuckableTabSnapshot(
        tabID: lateTab, isPrivate: false, isAudible: true, isUserMuted: false,
        isCapturingCall: false, supportsGainDucking: true, userVolume: 1.0)
      ducker.noteTabAudioStateChanged(engine.snapshots[lateTab]!)

      #expect(engine.currentMultipliers[lateTab] == 0.10)

      ducker.stop(connectionID: 1)
      #expect(engine.currentMultipliers[lateTab] == 1.0)
    }

    @Test @MainActor func fallsBackToTransientMuteWhenMultiplierUnavailable() {
      let engine = FakeAudioDuckingEngine()
      let fallbackTab = UUID()
      engine.failMultiplierForTabs.insert(fallbackTab)
      engine.snapshots[fallbackTab] = DuckableTabSnapshot(
        tabID: fallbackTab, isPrivate: false, isAudible: true, isUserMuted: false,
        isCapturingCall: false, supportsGainDucking: true, userVolume: nil)

      let ducker = ZermAudioDucker(engine: engine)
      ducker.start(connectionID: 1)

      #expect(engine.currentFallbackMutes[fallbackTab] == true)
      #expect(engine.currentMultipliers[fallbackTab] == nil)

      ducker.stop(connectionID: 1)
      #expect(engine.currentFallbackMutes[fallbackTab] == false)
    }

    @Test @MainActor func closedAndSleepingTabsLeaveNothingBehind() {
      let engine = FakeAudioDuckingEngine()
      let closingTab = UUID()
      engine.snapshots[closingTab] = DuckableTabSnapshot(
        tabID: closingTab, isPrivate: false, isAudible: true, isUserMuted: false,
        isCapturingCall: false, supportsGainDucking: true, userVolume: 1.0)

      let ducker = ZermAudioDucker(engine: engine)
      ducker.start(connectionID: 1)
      #expect(ducker.duckedTabIDs.contains(closingTab))

      engine.snapshots.removeValue(forKey: closingTab)
      ducker.noteTabClosedOrSlept(closingTab)
      #expect(ducker.duckedTabIDs.isEmpty)

      let callsBeforeStop = engine.multiplierCalls.count
      ducker.stop(connectionID: 1)
      #expect(engine.multiplierCalls.count == callsBeforeStop)
    }

    @Test @MainActor func failsafeAutoRestoresWhenPingsStopAndPingExtendsLifetime() async throws {
      let engine = FakeAudioDuckingEngine()
      let musicTab = UUID()
      engine.snapshots[musicTab] = DuckableTabSnapshot(
        tabID: musicTab, isPrivate: false, isAudible: true, isUserMuted: false,
        isCapturingCall: false, supportsGainDucking: true, userVolume: 1.0)

      let ducker = ZermAudioDucker(engine: engine, failsafeTimeout: .milliseconds(120))
      ducker.start(connectionID: 1)
      #expect(engine.currentMultipliers[musicTab] == 0.10)

      // Keep alive past initial 120ms via ping at 70ms.
      try await Task.sleep(for: .milliseconds(70))
      ducker.ping(connectionID: 1)
      try await Task.sleep(for: .milliseconds(70))
      #expect(ducker.isDuckingActive)
      #expect(engine.currentMultipliers[musicTab] == 0.10)

      // Stop pinging -> failsafe restores automatically.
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
        engine.snapshots[musicTab] = DuckableTabSnapshot(
          tabID: musicTab, isPrivate: false, isAudible: true, isUserMuted: false,
          isCapturingCall: false, supportsGainDucking: true, userVolume: 1.0)
        let ducker = ZermAudioDucker(engine: engine)
        let host = DuckingTestHost(ducker: ducker)
        let control = ZermLinkControl(
          path: socketPath, verifier: ZermPeerVerifier(debugCheck: { _ in .allowed }))
        control.start(host: host, ducker: ducker)
        return (engine, ducker, control)
      }
      defer { Task { @MainActor in control.stop() } }

      // Connect raw Unix socket simulating Zerm.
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

      // Read reply line.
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
