// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import ChromiumBridgeVerification

@testable import ArcusisBrowser

/// Candidate-only loopback test. The PCM track contains only zero samples.
@MainActor
struct MusicSessionProbe {
  static let route = "/account/music"
  let runtime: ARCShaarRuntime
  let engine: BrowserEngine
  let store: BrowserStore
  let fixture: URL

  static func prepare() throws -> HiddenWindowOrderGuard {
    guard Bundle.main.bundleIdentifier == "com.arcusis.browser.verification",
      ProcessInfo.processInfo.environment["SHAAR_ENGINE_TESTING"] == "1",
      let resources = Bundle.main.resourceURL,
      let pin = try JSONSerialization.jsonObject(
        with: Data(contentsOf: resources.appending(path: "ChromiumEngine/pin.json"))
      ) as? [String: Any],
      let tag = pin["releaseTag"] as? String
    else { throw Failure("Expected a pinned music verification engine.") }
    let appStoreProbe =
      DistributionChannel.current == .appStore
      && tag.hasPrefix("engine-157.0.8103.51-mas.")
      && Bundle.main.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool == true
      && Bundle.main.object(forInfoDictionaryKey: "LSUIElement") as? Bool == true
    guard tag == "engine-157.0.8103.51-shaar.64" || appStoreProbe
    else { throw Failure("Expected engine 64 or the background App Store verification build.") }
    return try HiddenWindowOrderGuard.install()
  }

  func run() async throws -> [String] {
    let url = fixture.appending(path: "players")
    store.perform(.open(url))
    guard let tab = store.session.selectedPage?.tab.id else { throw Failure("Missing music tab.") }
    try await wait(tab, "authored players and blocked PiP") { page, _ in
      page.stage == "ready" && page.blocked
    }
    try await startNextPlayer(tab)
    try await wait(tab, "music instead of muted previews") {
      $0.playingAttached($1)
    }

    try await verifyAttachedControls(tab)

    try await startNextPlayer(tab)
    try await wait(tab, "music over unmuted video-only loops") {
      $0.playingOverPreviews($1)
    }
    try await verifyAttachedControls(tab)

    // The server denies PiP by policy and both videos disable it independently.
    guard await snapshot(tab)?.blocked == true else { throw Failure("PiP policy missing.") }
    let requested: Bool = await withCheckedContinuation { continuation in
      runtime.enterPictureInPicture(inTabID: tab.uuidString) {
        continuation.resume(returning: $0)
      }
    }
    guard !requested, await snapshot(tab)?.blocked == true else {
      throw Failure("Blocked PiP request reported success.")
    }

    try await startNextPlayer(tab)
    try await wait(tab, "detached playback and native actions") {
      $0.playingDetached($1)
    }
    try send(.perform(.pause), to: tab)
    try await wait(tab, "detached player paused") {
      $0.pausedMusic($1, expectedVolume: nil)
    }
    try send(.perform(.seekTo, seconds: 42), to: tab)
    try await wait(tab, "paused detached seek to 42 seconds") { page, _ in
      page.paused == true && page.previewsIntact && abs((page.position ?? 0) - 42) < 0.1
    }
    try send(.perform(.play), to: tab)
    try await wait(tab, "detached player resumed") {
      $0.resumed($1, after: 42)
    }

    let previewURL = fixture.appending(path: "preview")
    store.perform(.open(previewURL))
    guard let preview = store.session.selectedPage?.tab.id, preview != tab else {
      throw Failure("Missing competing video tab.")
    }
    try await wait(preview, "second tab ready", url: previewURL) { page, _ in
      page.stage == "ready" && page.blocked
    }
    try await startNextPlayer(preview)
    try await wait(preview, "unmuted video-only tab", url: previewURL) {
      $0.playingPreview($1)
    }
    store.perform(.open(fixture))
    guard let selected = store.session.selectedPage?.tab.id, selected != tab, selected != preview,
      store.media.sessions[preview]?.isPlaying == true, store.miniPlayerItem?.tabID == tab,
      engine.autoPictureInPicture.openPages.isEmpty,
      NSApp.windows.allSatisfy({ !$0.isVisible })
    else { throw Failure("Music did not keep hidden sidebar ownership.") }
    return [
      "Music retained zero-volume recovery and paused seek over muted and unmuted video-only loops in two frames",
      "Music page with PiP disabled rejected entry without opening a window",
      "Detached audio paused, sought to 42 seconds and resumed without changing the old track",
      "Hidden audio kept sidebar ownership over a newer video-only tab without PiP",
    ]
  }

  private func verifyAttachedControls(_ tab: UUID) async throws {
    try send(.setVolume(0), to: tab)
    try await wait(tab, "zero volume retained music ownership") {
      $0.zeroVolume($1)
    }
    try send(.setVolume(0.375), to: tab)
    try await wait(tab, "volume restored only on music") {
      $0.volumeRestored($1)
    }
    try send(.perform(.pause), to: tab)
    try await wait(tab, "attached song paused") {
      $0.pausedMusic($1, expectedVolume: 0.375)
    }
    guard let before = await snapshot(tab), let position = before.position else {
      throw Failure("Missing paused position.")
    }
    try send(.perform(.seekForward, seconds: 10), to: tab)
    try await wait(tab, "paused song advanced by ten seconds") { page, _ in
      page.advanced(from: before)
    }
    try send(.perform(.play), to: tab)
    try await wait(tab, "attached song resumed") {
      $0.resumed($1, after: position + 10)
    }
  }

  private func startNextPlayer(_ tab: UUID) async throws {
    let submitted: Bool = await withCheckedContinuation { continuation in
      runtime.submitTrustedProbeClick(inTabID: tab.uuidString, elementID: "parity-action") {
        continuation.resume(returning: $0)
      }
    }
    guard submitted else { throw Failure("Owned renderer rejected the music gesture.") }
  }

  private func send(_ command: MediaCommand, to tab: UUID) throws {
    guard store.performMedia(command, tabID: tab) else {
      throw Failure("Music command rejected: \(command)")
    }
  }

  struct Snapshot: Decodable {
    struct Preview: Decodable {
      let paused, muted, blocked: Bool
      let volume, position: Double
      let width, ready, error: Int

      var summary: String {
        "paused=\(paused) muted=\(muted) volume=\(volume) blocked=\(blocked)"
          + " width=\(width) ready=\(ready) time=\(position) error=\(error)"
      }
    }

    let stage: String
    let failure: String
    let attached: Bool?
    let paused: Bool?
    let songSeeks: Int
    let previewSeeks: Int
    let position: Double?
    let volume: Double?
    let blocked: Bool
    let previewsIntact: Bool
    let retiredIntact: Bool
    let hidden: Bool
    let previewStates: [Preview]

    func playingAttached(_ state: MediaSessionState?) -> Bool {
      stage == "attached" && attached == true && previewsIntact
        && (position ?? 0) > 0 && state?.title == "Attached song"
        && state?.isPlayingUnmuted == true && state?.hasVideo == false
        && state?.volume == 0.5 && state?.supports(.seekForward) == true
    }

    func playingOverPreviews(_ state: MediaSessionState?) -> Bool {
      stage == "video-only" && attached == true && previewsIntact
        && previewStates.allSatisfy { !$0.muted }
        && volume == 0.625 && state?.volume == 0.625
        && state?.isPlayingUnmuted == true && state?.hasVideo == false
    }

    func playingDetached(_ state: MediaSessionState?) -> Bool {
      stage == "detached" && attached == false && paused == false
        && previewsIntact
        && (position ?? 0) > 0 && state?.title == "Detached song"
        && state?.isPlayingUnmuted == true && state?.hasVideo == false
        && state?.volume == nil && state?.supports(.seekTo) == true
    }

    func zeroVolume(_ state: MediaSessionState?) -> Bool {
      volume == 0 && previewsIntact && state?.volume == 0
        && state?.silent == true && state?.hasVideo == false
    }

    func volumeRestored(_ state: MediaSessionState?) -> Bool {
      volume == 0.375 && previewsIntact && state?.volume == 0.375
        && state?.isPlayingUnmuted == true
    }

    func advanced(from before: Snapshot) -> Bool {
      guard let start = before.position else { return false }
      return paused == true && previewsIntact && previewSeeks == before.previewSeeks
        && songSeeks > before.songSeeks && abs((position ?? 0) - start - 10) < 0.1
    }

    func playingPreview(_ state: MediaSessionState?) -> Bool {
      stage == "preview" && state?.videoOnlyClip == true
        && state?.isPlayingUnmuted == true && state?.volume == 0.75
    }

    func pausedMusic(_ state: MediaSessionState?, expectedVolume: Double?) -> Bool {
      paused == true && previewsIntact && state?.playbackState == .paused
        && state?.hasVideo == false && state?.volume == expectedVolume
        && state?.supports(.play) == true
    }

    func resumed(_ state: MediaSessionState?, after start: Double) -> Bool {
      paused == false && previewsIntact && (position ?? 0) > start
        && state?.isPlayingUnmuted == true && state?.hasVideo == false
    }

    func validate(_ name: String) throws {
      guard retiredIntact else { throw Failure("Old audio changed during native controls.") }
      guard failure.isEmpty else { throw Failure("\(name): \(failure)") }
    }

    func summary(_ state: MediaSessionState?) -> String {
      "page=\(stage) previews=\(previewsIntact) policy=\(blocked)"
        + " hidden=\(hidden) songTime=\(position ?? -1)"
        + " songSeeks=\(songSeeks) previewSeeks=\(previewSeeks)"
        + " main/iframe=\(previewStates.map(\.summary))"
        + " playback=\(state?.playbackState.rawValue ?? "missing")"
        + " video=\(state?.hasVideo == true) seek=\(state?.canSeek == true)"
    }
  }

  private func snapshot(_ tab: UUID, url: URL? = nil) async -> Snapshot? {
    guard engine.siteControlTarget?.tabID == tab,
      engine.siteControlTarget?.url == (url ?? fixture.appending(path: "players"))
    else { return nil }
    let json: String? = await withCheckedContinuation { continuation in
      runtime.evaluate(inTabID: tab.uuidString, script: "window.musicState?.()") {
        continuation.resume(returning: $0)
      }
    }
    guard let json else { return nil }
    return try? JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
  }

  private func wait(
    _ tab: UUID, _ name: String, url: URL? = nil,
    until ready: (Snapshot, MediaSessionState?) -> Bool
  ) async throws {
    var last = "no fixture response"
    for _ in 0..<120 {
      guard NSApp.windows.allSatisfy({ !$0.isVisible }),
        engine.autoPictureInPicture.openPages.isEmpty
      else { throw Failure("Unexpected visible window or PiP.") }
      if let page = await snapshot(tab, url: url) {
        try page.validate(name)
        let state = store.media.sessions[tab]
        if ready(page, state) { return }
        last = page.summary(state)
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw Failure("Timed out waiting for \(name). \(last)")
  }

  private struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
  }
}
