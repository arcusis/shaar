// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import ArcusisBrowser
@testable import ShaarVerification

@Suite @MainActor struct MusicSessionProbeTests {
  typealias Snapshot = MusicSessionProbe.Snapshot

  private func snapshot(_ changes: [String: Any] = [:]) throws -> Snapshot {
    var fixture: [String: Any] = [
      "stage": "attached", "failure": "", "attached": true, "paused": false,
      "songSeeks": 0, "previewSeeks": 0, "position": 2, "volume": 0.5,
      "blocked": true, "previewsIntact": true, "retiredIntact": true, "hidden": false,
      "previewStates": [preview(muted: true), preview(muted: true)],
    ]
    fixture.merge(changes) { _, new in new }
    return try JSONDecoder().decode(
      Snapshot.self, from: JSONSerialization.data(withJSONObject: fixture))
  }

  private func preview(muted: Bool) -> [String: Any] {
    [
      "paused": false, "muted": muted, "blocked": true, "volume": 0.75,
      "position": 1, "width": 320, "ready": 4, "error": 0,
    ]
  }

  @Test func attachedPlaybackNeedsMusicOwnershipAndNativeSeek() throws {
    let page = try snapshot()
    var state = MediaSessionState(
      playbackState: .playing, title: "Attached song", actions: [.seekForward], volume: 0.5)
    #expect(page.playingAttached(state))
    #expect(!page.playingAttached(nil))
    state.hasVideo = true
    #expect(!page.playingAttached(state))
    state.hasVideo = false
    state.actions = [.seekTo]
    #expect(!page.playingAttached(state))
  }

  @Test func bothPreviewFramesMustUnmuteBeforeAcceptingFreshVolume() throws {
    let active = preview(muted: false)
    let page = try snapshot([
      "stage": "video-only", "volume": 0.625, "previewStates": [active, active],
    ])
    let staleFrame = try snapshot([
      "stage": "video-only", "volume": 0.625, "previewStates": [active, preview(muted: true)],
    ])
    var state = MediaSessionState(playbackState: .playing, volume: 0.5)
    #expect(!page.playingOverPreviews(state))
    state.volume = 0.625
    #expect(page.playingOverPreviews(state))
    #expect(!staleFrame.playingOverPreviews(state))
    let previewTab = try snapshot(["stage": "preview"])
    state.volume = 0.75
    state.hasVideo = true
    #expect(!previewTab.playingPreview(state))
    state.videoOnlyClip = true
    #expect(previewTab.playingPreview(state))
  }

  @Test func zeroVolumeAndRecoveryRequireMatchingNativeState() throws {
    let silent = try snapshot(["volume": 0])
    let restored = try snapshot(["volume": 0.375])
    var state = MediaSessionState(playbackState: .playing, volume: 0)
    #expect(!silent.zeroVolume(state))
    state.silent = true
    #expect(silent.zeroVolume(state))
    state.volume = 0.375
    #expect(!restored.volumeRestored(state))
    state.silent = false
    #expect(restored.volumeRestored(state))
    #expect(!silent.volumeRestored(state))
  }

  @Test func pausedSeekMustAdvanceSongWithoutSeekingEitherPreview() throws {
    let before = try snapshot(["paused": true, "volume": 0.375])
    let state = MediaSessionState(playbackState: .paused, actions: [.play], volume: 0.375)
    #expect(before.pausedMusic(state, expectedVolume: 0.375))
    #expect(!before.pausedMusic(state, expectedVolume: nil))
    var change: [String: Any] = ["paused": true, "position": 12.05, "songSeeks": 1]
    let after = try snapshot(change)
    #expect(after.advanced(from: before))
    let missing = try snapshot(["position": NSNull()])
    #expect(!after.advanced(from: missing))
    change["previewSeeks"] = 1
    let previewMoved = try snapshot(change)
    #expect(!previewMoved.advanced(from: before))
    change["previewSeeks"] = 0
    change["position"] = 12.2
    let overshoot = try snapshot(change)
    #expect(!overshoot.advanced(from: before))
  }

  @Test func detachedPlaybackHasNoNativeVolumeAndMustResumePastSeek() throws {
    let page = try snapshot(["stage": "detached", "attached": false, "position": 42.1])
    var state = MediaSessionState(
      playbackState: .playing, title: "Detached song", actions: [.play, .seekTo])
    #expect(page.playingDetached(state))
    #expect(page.resumed(state, after: 42))
    #expect(!page.resumed(state, after: 42.1))
    state.volume = 0.5
    #expect(!page.playingDetached(state))
    state.volume = nil
    state.playbackState = .paused
    let paused = try snapshot(["stage": "detached", "attached": false, "paused": true])
    #expect(paused.pausedMusic(state, expectedVolume: nil))
    #expect(!page.resumed(state, after: 42))
  }

  @Test func fixtureFailuresTakePrecedenceOverReadinessAndExposeFrameDiagnostics() throws {
    let page = try snapshot()
    try page.validate("play")
    #expect(page.summary(nil).contains("playback=missing"))
    let summary = page.summary(MediaSessionState(playbackState: .paused, canSeek: true))
    #expect(summary.contains("width=320 ready=4"))
    #expect(summary.contains("playback=paused video=false seek=true"))
    let retired = try snapshot(["retiredIntact": false])
    let failed = try snapshot(["failure": "preview stalled"])
    #expect(throws: (any Error).self) { try retired.validate("seek") }
    #expect(throws: (any Error).self) { try failed.validate("play") }
    #expect(throws: DecodingError.self) { try snapshot(["retiredIntact": 1]) }
  }
}
