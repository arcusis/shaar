// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import ChromiumBridgeVerification
import Foundation
import SwiftUI

@testable import ArcusisBrowser

/// Plays a silent canvas video with an authored Media Session on the loopback fixture and
/// drives it through the bridge and the sidebar player model. Audio is muted by the engine.
@MainActor
final class MediaSessionProbe {
  private static let spaceName = "Media session probe"
  let runtime: ARCChromiumRuntime
  let engine: BrowserEngine
  let store: BrowserStore
  let root: URL
  let fixture: URL
  let phase: String
  private var checks: [String] = []

  init(
    runtime: ARCChromiumRuntime, engine: BrowserEngine, store: BrowserStore, root: URL,
    fixture: URL, phase: String
  ) {
    self.runtime = runtime
    self.engine = engine
    self.store = store
    self.root = root
    self.fixture = fixture
    self.phase = phase
  }

  func run() async throws -> [String] {
    let home = store.session.spaces[0]
    let (space, media) = try await mediaTab(sharingProfileOf: home)
    try await startPlayback(media)
    // A decoded frame can arrive before Chromium publishes the authored
    // Media Session. Wait for both channels before inspecting their values.
    let state = try await waitForSession(media, Self.isAuthoredPlaybackReady)
    try expect(
      state.title == "Fixture Song" && state.artist == "Fixture Artist"
        && state.album == "Fixture Album",
      "Media Session metadata reaches the app")
    try expect(
      state.artwork?.path == "/favicon-initial.png", "artwork resolves to an absolute web URL")
    try expect(
      state.actions == [.play, .pause, .previousTrack, .nextTrack],
      "supported actions are the page's handlers; a live stream offers no seeking")
    try expect(state.hasVideo && !state.canSeek, "video without a seekable duration")
    try expect(store.miniPlayerItem == nil, "no player while the playing tab is on screen")
    try expect(
      state.pictureInPicture == nil && !engine.autoPictureInPicture.openPages.contains(media),
      "the fixture starts in its tab without a picture-in-picture window")

    let expectsWindow =
      state.prefersPlaybackControls && store.automaticPictureInPictureAllowed(forTab: media)
    store.perform(.space(home.id))
    if expectsWindow {
      try await waitForPictureInPicture(media, .video, open: true, after: "mini player departure")
      checks.append("leaving the video for the mini player opens its automatic window")
    }
    try await waitUntil("player for a hidden playing tab") {
      self.store.miniPlayerItem?.tabID == media
    }
    try await capture(name: "\(phase)-media-player.png")
    try await expectHandled(.nextTrack, "nexttrack", in: media)
    try await expectHandled(.previousTrack, "previoustrack", in: media)
    try await expectHandled(.pause, "pause", in: media)
    _ = try await waitForSession(media) { $0.playbackState == .paused }
    try expect(store.miniPlayerItem?.tabID == media, "a paused tab keeps its player to resume")
    try await expectHandled(.play, "play", in: media)
    _ = try await waitForSession(media) { $0.isPlaying }
    try expect(
      !store.performMedia(.perform(.seekTo, seconds: 5), tabID: media),
      "an unsupported action is not sent")

    try expect(store.performMedia(.setMuted(true), tabID: media), "mute is delivered")
    _ = try await waitForSession(media) { $0.muted }
    try expect(store.performMedia(.setMuted(false), tabID: media), "unmute is delivered")
    _ = try await waitForSession(media) { !$0.muted }
    checks.append("mute toggles the engine's tab audio")
    try await checkVolume(media)
    try await checkDucking(media)

    store.selectPage(media)
    try expect(
      store.session.selectedSpaceID == space && store.session.selectedPage?.tab.id == media,
      "the player's site icon returns to the playing tab's Space")
    try expect(store.miniPlayerItem == nil, "the player hides when its tab is selected")
    try await checkAutomaticPictureInPicture(home: home, space: space, media: media)

    _ = await evaluate(media, "(()=>{location.reload();return {};})()")
    try await waitUntil("a new document clears the old session") {
      self.store.media.sessions[media] == nil
    }
    try await removeMediaSpace(space, returningTo: home.id)
    return checks
  }

  nonisolated static func isPlaybackReady(_ state: MediaSessionState) -> Bool {
    state.isPlaying && state.hasVideo
  }

  nonisolated static func isAuthoredPlaybackReady(_ state: MediaSessionState) -> Bool {
    isPlaybackReady(state) && !state.artist.isEmpty && !state.album.isEmpty
  }

  private func checkVolume(_ media: UUID) async throws {
    _ = await evaluate(media, "(()=>{document.getElementById('video').volume=0.6;return {};})()")
    _ = try await waitForSession(media) { $0.volume == 0.6 }
    try expect(store.performMedia(.setMuted(true), tabID: media), "mute before changing volume")
    _ = await evaluate(media, "(()=>{document.getElementById('video').muted=true;return {};})()")
    try expect(store.performMedia(.setVolume(0.35), tabID: media), "volume reaches the media frame")
    _ = try await waitForSession(media) { $0.volume == 0.35 && !$0.muted && !$0.silent }
    let element = await evaluate(
      media,
      "({volume:document.getElementById('video').volume,muted:document.getElementById('video').muted})"
    )
    try expect(
      element?["volume"] as? Double == 0.35 && element?["muted"] as? Bool == false,
      "positive volume changes the page element and unmutes both page and tab")
    try expect(store.performMedia(.setVolume(0), tabID: media), "zero volume is delivered")
    _ = try await waitForSession(media) { $0.volume == 0 && $0.silent }
    for value in [-0.1, 1.1, Double.nan, Double.infinity] {
      try expect(!store.performMedia(.setVolume(value), tabID: media), "invalid volume is rejected")
    }
    _ = await evaluate(
      media,
      "(()=>{for(const action of ['previoustrack','nexttrack'])navigator.mediaSession.setActionHandler(action,null);return {};})()"
    )
    _ = try await waitForSession(media) { $0.actions == [.play, .pause] }
    try expect(
      store.performMedia(.setVolume(0.7), tabID: media), "play/pause-only volume is delivered")
    _ = try await waitForSession(media) { $0.volume == 0.7 && !$0.silent }
    try expect(store.performMedia(.setVolume(1), tabID: media), "full volume is delivered")
    _ = try await waitForSession(media) { $0.volume == 1 }
    checks.append("page volume changes report back, including sites with only play/pause")
  }

  /// Exercises the bridge round-trip (0.10 -> 1.0) and confirms page `video.volume` and `muted`
  /// remain untouched. Does not measure audio output level (the verification engine runs muted).
  private func checkDucking(_ media: UUID) async throws {
    let tabID = media.uuidString
    for invalid in [-0.1, 1.1, Double.nan, Double.infinity] {
      try expect(
        !runtime.setMediaDuckingMultiplier(invalid, tabID: tabID),
        "invalid ducking multiplier is rejected")
    }
    try expect(
      runtime.setMediaDuckingMultiplier(0.10, tabID: tabID),
      "ducking multiplier 0.10 is delivered to the engine")
    let ducked = await evaluate(
      media,
      "({volume:document.getElementById('video').volume,muted:document.getElementById('video').muted})"
    )
    try expect(
      ducked?["volume"] as? Double == 1 && ducked?["muted"] as? Bool == false,
      "ducking leaves page element volume and mute state untouched")
    _ = try await waitForSession(media) { $0.isPlaying && !$0.muted && $0.volume == 1 }
    try expect(
      runtime.setMediaDuckingMultiplier(1.0, tabID: tabID),
      "unducking multiplier 1.0 is delivered to the engine")
    try await Task.sleep(for: .milliseconds(350))
    let restored = await evaluate(
      media,
      "({volume:document.getElementById('video').volume,muted:document.getElementById('video').muted})"
    )
    try expect(
      restored?["volume"] as? Double == 1 && restored?["muted"] as? Bool == false,
      "unducking soft-ramp completes with page volume and mute untouched")
    _ = try await waitForSession(media) { $0.isPlaying && !$0.muted && $0.volume == 1 }
    checks.append(
      "ducking bridge 0.10 -> 1.0 keeps page video.volume=1 and muted=false (not audio level)")
  }

  /// The fixture page keeps painting its canvas while live. Removing the Space closes its
  /// tabs, so later stages and the restart phase run without that load; each phase opens
  /// the Space again.
  private func removeMediaSpace(_ space: UUID, returningTo home: UUID) async throws {
    let tabs = Set(store.session.spaces.first { $0.id == space }?.tabs.map(\.id) ?? [])
    store.perform(.space(home))
    try expect(store.removeSpace(space), "the media Space can be removed")
    try await waitUntil("the media Space's tabs close") {
      self.engine.liveTabs.isDisjoint(with: tabs)
    }
    checks.append("removing the media Space closes its live tabs")
  }

  /// The probe's own Space shares the first profile so no extra profile loads.
  private func mediaTab(sharingProfileOf home: BrowserSpace) async throws -> (UUID, UUID) {
    if store.session.spaces.first(where: { $0.name == Self.spaceName }) == nil {
      guard
        store.createSpace(name: Self.spaceName, sharingProfile: home.profileID, tint: .ocean)
      else { throw MediaSessionProbeFailure("Could not create the media Space.") }
      store.perform(.open(fixture))
      store.perform(.open(mediaURL))
    }
    guard let space = store.session.spaces.first(where: { $0.name == Self.spaceName }),
      let tab = space.tabs.first(where: { $0.url.path == "/media" })
    else { throw MediaSessionProbeFailure("The media Space has no media tab.") }
    store.perform(.tab(space: space.id, tab: tab.id))
    try await waitUntil("media fixture DOM, handlers and live canvas stream") {
      await self.fixturePlayback(tab.id).readyForGesture
    }
    return (space.id, tab.id)
  }

  /// Chromium's overlay window is kept transparent and click-through by the engine's
  /// background mode, which the fixture sets; nothing appears on screen.
  private func checkAutomaticPictureInPicture(home: BrowserSpace, space: UUID, media: UUID)
    async throws
  {
    guard
      let other = store.session.spaces.first(where: { $0.id == space })?.tabs
        .first(where: { $0.url.path != "/media" })?.id
    else { throw MediaSessionProbeFailure("The media Space has no second tab.") }
    // The mini player steps hid this tab; that window must close before measuring.
    try await waitForPictureInPicture(media, .video, open: false, after: "mini player return")
    store.perform(.tab(space: space, tab: other))
    try await waitForPictureInPicture(media, .video, open: true, after: "switching tabs")
    checks.append("switching tabs away from a playing video opens Chromium's video window")
    try await checkLiveVideoControls(media)
    try await press(.backToTab)
    try await waitForPictureInPicture(media, .video, open: false, after: "Back to Tab")
    try expect(
      store.session.selectedPage?.tab.id == media && !engine.pictureInPictureControls.isAttached,
      "Back to Tab returns to the tab and closes the window")

    store.perform(.space(home.id))
    try await waitForPictureInPicture(media, .video, open: true, after: "leaving the Space")
    checks.append("switching Space away from a playing video opens the window")
    store.perform(.tab(space: space, tab: media))
    try await waitForPictureInPicture(media, .video, open: false, after: "returning to the Space")
    checks.append("returning to the Space closes the window")

    // Do not yield between selections. The first enter can still be in flight on departure two.
    store.perform(.tab(space: space, tab: other))
    store.perform(.tab(space: space, tab: media))
    store.perform(.tab(space: space, tab: other))
    try await waitForPictureInPicture(media, .video, open: true, after: "rapid tab switches")
    try expect(store.session.selectedPage?.tab.id == other, "rapid switches leave the video tab")
    store.perform(.tab(space: space, tab: media))
    try await waitForPictureInPicture(media, .video, open: false, after: "rapid switch return")
    try expect(
      store.session.selectedPage?.tab.id == media,
      "returning after rapid switches closes the automatic video window")

    store.setAutomaticPictureInPicture(false, for: mediaURL, profileID: home.profileID)
    store.perform(.tab(space: space, tab: other))
    try await Task.sleep(for: .milliseconds(1500))
    let disabled = await pictureInPictureObservation(media, .video, open: false)
    try expect(
      disabled.matches, "a site turned off stays in its tab when left", detail: disabled.detail)
    store.perform(.tab(space: space, tab: media))
    store.setAutomaticPictureInPicture(true, for: mediaURL, profileID: home.profileID)
    _ = try await waitForSession(media) { $0.isPlaying }
    // Chromium holds back the video of a hidden page. A user has this tab on screen.
    try await ProfileOnboardingProbe.withRendererVisible(runtime, tabID: media.uuidString) { _ in
      try await checkSkipControls(media)
    }
  }

  /// Shaar's controls over Chromium's window, on the canvas stream, which is live.
  private func checkLiveVideoControls(_ media: UUID) async throws {
    let controls = engine.pictureInPictureControls
    try await waitUntil("controls attach to Chromium's window") {
      controls.tabID == media && controls.panel?.parent === controls.videoWindow
        && controls.videoWindow != nil
    }
    guard let window = controls.videoWindow, let panel = controls.panel else {
      throw MediaSessionProbeFailure("The controls lost Chromium's window.")
    }
    try expect(panel.frame == window.frame, "the controls cover Chromium's video window")
    try expect(
      panel.alphaValue == 0 && panel.ignoresMouseEvents,
      "the controls stay invisible while the engine hides its window")
    try await waitUntil("live video presentation") { controls.view.presentation.isLive }
    try expect(
      controls.view.availableControls == [.backToTab, .minimize, .enlarge, .close, .playPause],
      "a live stream offers window controls and play/pause without skipping")

    try await press(.playPause)
    try await waitUntil("play/pause pauses the video") {
      await self.videoPaused("video", in: media) == true && !controls.view.presentation.isPlaying
    }
    try await press(.playPause)
    try await waitUntil("play/pause resumes the video") {
      await self.videoPaused("video", in: media) == false && controls.view.presentation.isPlaying
    }
    checks.append("play/pause pauses and resumes the video in the window")

    try await checkMinimize(window, controls: controls, tab: media)
    try await checkMoveAndResize(window, panel: panel, controls: controls)
  }

  private func checkMinimize(
    _ window: NSWindow, controls: PictureInPictureControls, tab: UUID
  ) async throws {
    let original = window.frame
    guard let screen = (window.screen ?? NSScreen.main)?.visibleFrame else {
      throw MediaSessionProbeFailure("Chromium's window has no screen.")
    }
    try await press(.minimize)
    let tucked = PictureInPictureGeometry.tucked(original, in: screen)
    try await waitUntil("minimize tucks the window") { window.frame == tucked }
    try await Task.sleep(for: .milliseconds(300))
    try expect(
      window.frame.intersection(screen).width == PictureInPictureGeometry.tuckedWidth,
      "minimize tucks the window to the screen edge",
      detail: "frame \(window.frame), screen \(screen), original \(original)")
    try expect(
      controls.view.availableControls == [.restore], "a tucked window offers only restore",
      detail: "\(controls.view.availableControls)")
    let paused = await videoPaused("video", in: tab)
    try expect(
      paused == false && window.isVisible,
      "playback continues while the window is tucked")
    try await press(.restore)
    try await waitUntil("restore returns the window") { window.frame == original }
    checks.append("restore returns the window to its place with its controls")
  }

  private func checkMoveAndResize(
    _ window: NSWindow, panel: NSPanel, controls: PictureInPictureControls
  ) async throws {
    let original = window.frame
    drag(
      controls.view, panel: panel, from: CGPoint(x: original.midX, y: original.midY),
      by: CGSize(width: -40, height: -40))
    let moved = original.offsetBy(dx: -40, dy: -40)
    try await waitUntil("dragging moves the window") {
      window.frame == moved && panel.frame == moved
    }
    checks.append("dragging the video moves the window and its controls")

    drag(
      controls.view, panel: panel, from: CGPoint(x: moved.maxX - 2, y: moved.minY + 2),
      by: CGSize(width: 64, height: -64))
    try await waitUntil("dragging the corner resizes the window") {
      window.frame.width > moved.width && panel.frame == window.frame
    }
    let aspect = window.frame.width / window.frame.height
    try expect(
      abs(aspect - moved.width / moved.height) < 0.02 && abs(window.frame.maxY - moved.maxY) < 1
        && abs(window.frame.minX - moved.minX) < 1,
      "dragging a corner resizes the window, keeping its shape and opposite corner")
    window.setFrame(original, display: true)
  }

  /// A clip with a duration in a window opened from the visible tab.
  private func checkSkipControls(_ media: UUID) async throws {
    let controls = engine.pictureInPictureControls
    try await waitUntil("the clip loads") {
      await self.evaluate(media, "({ready:document.getElementById('clip').readyState>1})")?[
        "ready"] as? Bool == true
    }
    let opened = await evaluate(
      media,
      "(()=>{const c=document.getElementById('clip');c.currentTime=5;"
        + "c.play().then(()=>c.requestPictureInPicture());return {opened:true};})()",
      userGesture: true)
    try expect(opened?["opened"] as? Bool == true, "the clip opens picture-in-picture")
    try await waitForPictureInPicture(media, .clip, open: true, after: "opening the clip")
    try await waitUntil("controls for the clip") {
      controls.tabID == media && !controls.view.presentation.isLive
    }
    try expect(
      controls.view.availableControls
        == [.backToTab, .minimize, .enlarge, .close, .skipBack, .playPause, .skipForward],
      "a video with a duration offers window controls, skipping and play/pause")

    if runtime.probeEngineABIMinor() >= 37 {
      try await checkFloatingBar(media)
    } else {
      try expect(controls.view.timeline.isHidden, "older engines omit the timeline")
    }
    try await press(.playPause)
    try await waitUntil("the clip pauses") { await self.videoPaused("clip", in: media) == true }
    let start = try await clipTime(media)
    try await press(.skipForward)
    try await waitUntil("skip forward") { await self.clipTime(media, near: start + 10) }
    checks.append("skip forward moves the video 10 seconds ahead")
    try await press(.skipBack)
    try await waitUntil("skip back") { await self.clipTime(media, near: start) }
    checks.append("skip back moves the video 10 seconds back")
    if runtime.probeEngineABIMinor() >= 37 {
      try await dragTimeline(media)
    }
    try await press(.playPause)
    try await waitUntil("the clip resumes") { await self.videoPaused("clip", in: media) == false }

    try await press(.close)
    try await waitForPictureInPicture(media, .clip, open: false, after: "clip Close button")
    try await Task.sleep(for: .milliseconds(300))
    let clipPaused = await videoPaused("clip", in: media)
    try expect(
      !controls.isAttached && clipPaused == false,
      "close removes the window and its controls and keeps the video playing in its tab")
    _ = await evaluate(media, "(()=>{document.getElementById('clip').pause();return {};})()")
  }

  private func checkFloatingBar(_ media: UUID) async throws {
    let controls = engine.pictureInPictureControls
    let view = controls.view
    try await waitUntil("the clip has a timeline") { !view.timeline.isHidden }
    guard let panel = controls.panel, panel.alphaValue == 0, panel.ignoresMouseEvents,
      let enter = NSEvent.enterExitEvent(
        with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0,
        userData: nil)
    else { throw MediaSessionProbeFailure("Expected an offscreen panel.") }
    view.mouseEntered(with: enter)
    let start = view.timeline.slider.doubleValue
    try await waitUntil("the hovered timeline advances") {
      view.timeline.slider.doubleValue > start + 0.2
    }
    checks.append("the hovered timeline advances")
    let actions: [(PictureInPictureControlsView.Control, String)] = [
      (.previous, "previoustrack"), (.next, "nexttrack"), (.microphone, "togglemicrophone"),
      (.camera, "togglecamera"), (.hangUp, "hangup"),
    ]
    _ = await evaluate(
      media,
      """
      (() => {
        const session = navigator.mediaSession;
        window.arcusisMediaLog = [];
        for (const name of ['previoustrack','nexttrack','togglemicrophone','togglecamera','hangup']) {
          session.setActionHandler(name, () => window.arcusisMediaLog.push(name));
        }
        session.setMicrophoneActive(false);
        session.setCameraActive(true);
        return {};
      })()
      """)
    try await waitUntil("registered controls and call states") {
      view.presentation.microphoneOn == false && view.presentation.cameraOn == true
        && actions.allSatisfy { view.availableControls.contains($0.0) }
    }
    for (control, name) in actions {
      try await press(control)
      try await waitForHandler(name, in: media)
    }
    _ = await evaluate(
      media,
      """
      (() => {
        for (const name of ['previoustrack','nexttrack','togglemicrophone','togglecamera','hangup'])
          navigator.mediaSession.setActionHandler(name, null);
        return {};
      })()
      """)
    try await waitUntil("unregistered controls disappear") { view.presentation.actions.isEmpty }
  }

  private func dragTimeline(_ media: UUID) async throws {
    let controls = engine.pictureInPictureControls
    guard let panel = controls.panel, panel.alphaValue == 0 && panel.ignoresMouseEvents else {
      throw MediaSessionProbeFailure("Cannot track outside the hidden panel.")
    }
    let slider = controls.view.timeline.slider
    let knob = slider.knobThickness
    let fraction = slider.doubleValue / slider.maxValue
    let width = slider.bounds.width - knob
    let start = slider.convert(
      CGPoint(x: knob / 2 + width * fraction, y: slider.bounds.midY), to: nil)
    let end = slider.convert(CGPoint(x: slider.bounds.midX, y: slider.bounds.midY), to: nil)
    let target = panel.convertPoint(toScreen: end)
    panel.postEvent(mouseEvent(.leftMouseUp, at: target, panel: panel), atStart: true)
    panel.postEvent(mouseEvent(.leftMouseDragged, at: target, panel: panel), atStart: true)
    slider.mouseDown(
      with: mouseEvent(.leftMouseDown, at: panel.convertPoint(toScreen: start), panel: panel))
    try await waitUntil("seek the floating clip to its midpoint") {
      await self.clipTime(media, near: slider.maxValue / 2)
    }
    checks.append("a slider drag seeks the floating clip to its midpoint")
  }

  private func press(_ control: PictureInPictureControlsView.Control) async throws {
    guard let button = engine.pictureInPictureControls.view.button(control), !button.isHidden
    else { throw MediaSessionProbeFailure("No \(control.rawValue) button to press.") }
    button.performClick(nil)
    try await Task.sleep(for: .milliseconds(50))
  }

  /// Sends a pointer drag to the controls without moving the real pointer.
  private func drag(
    _ view: PictureInPictureControlsView, panel: NSPanel, from start: CGPoint, by offset: CGSize
  ) {
    view.mouseDown(with: mouseEvent(.leftMouseDown, at: start, panel: panel))
    let end = CGPoint(x: start.x + offset.width, y: start.y + offset.height)
    view.mouseDragged(with: mouseEvent(.leftMouseDragged, at: end, panel: panel))
    view.mouseUp(with: mouseEvent(.leftMouseUp, at: end, panel: panel))
  }

  private func mouseEvent(_ type: NSEvent.EventType, at screenPoint: CGPoint, panel: NSPanel)
    -> NSEvent
  {
    let point = CGPoint(
      x: screenPoint.x - panel.frame.minX, y: screenPoint.y - panel.frame.minY)
    return NSEvent.mouseEvent(
      with: type, location: point, modifierFlags: [], timestamp: 0,
      windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
      pressure: 1)!
  }

  private func videoPaused(_ id: String, in tab: UUID) async -> Bool? {
    await evaluate(tab, "({paused:document.getElementById('\(id)').paused})")?["paused"]
      as? Bool
  }

  private func clipTime(_ tab: UUID, near expected: Double) async -> Bool {
    guard let time = try? await clipTime(tab) else { return false }
    return abs(time - expected) < 0.5
  }

  private func clipTime(_ tab: UUID) async throws -> Double {
    guard
      let time = await evaluate(tab, "({time:document.getElementById('clip').currentTime})")?[
        "time"] as? Double
    else { throw MediaSessionProbeFailure("The clip has no position.") }
    return time
  }

  enum FixtureVideo: String { case video, clip }
  enum FixtureControls { case attached, detached, pending }

  nonisolated static func pictureInPictureMatches(
    _ page: [String: Any]?, element: FixtureVideo, open: Bool, reported: Bool,
    controls: FixtureControls
  ) -> Bool {
    page?["open"] as? Bool == open
      && page?["active"] as? String == (open ? element.rawValue : "none")
      && reported == open && controls == (open ? .attached : .detached)
  }

  private func waitForPictureInPicture(
    _ tab: UUID, _ element: FixtureVideo, open: Bool, after transition: String
  ) async throws {
    var detail = ""
    do {
      try await waitUntil("picture-in-picture \(open ? "opens" : "closes")") {
        let observation = await self.pictureInPictureObservation(tab, element, open: open)
        detail = observation.detail
        return observation.matches
      }
    } catch is MediaSessionProbeFailure {
      throw MediaSessionProbeFailure(
        "Picture-in-picture \(open ? "open" : "close") timed out after \(transition): \(detail)"
      )
    }
  }

  private func pictureInPictureObservation(
    _ tab: UUID, _ element: FixtureVideo, open: Bool
  ) async -> (matches: Bool, detail: String) {
    let page = await evaluate(
      tab,
      """
      (()=>{
        const video=document.getElementById('video'),clip=document.getElementById('clip');
        if(document.documentElement.dataset.arcusisFixture!=='media'||!video||!clip)return null;
        const target=\(element.rawValue),pip=document.pictureInPictureElement;
        return {open:pip!==null,active:pip===null?'none':pip===video?'video':pip===clip?'clip':'other',
          visibility:document.visibilityState,paused:target.paused,ready:target.readyState,
          enabled:document.pictureInPictureEnabled && !target.disablePictureInPicture,
          pipError:document.documentElement.hasAttribute('data-shaar-pip-error')};
      })()
      """)
    let reported = engine.autoPictureInPicture.openPages.contains(tab)
    let controls = engine.pictureInPictureControls
    let attachment: FixtureControls
    if controls.tabID == tab, let window = controls.videoWindow, window.isVisible,
      controls.panel?.parent === window
    {
      attachment = .attached
    } else if !controls.isAttached && controls.tabID == nil && controls.videoWindow == nil {
      attachment = .detached
    } else {
      attachment = .pending
    }
    let matches = Self.pictureInPictureMatches(
      page, element: element, open: open, reported: reported, controls: attachment)
    if matches { return (true, "") }
    let window = runtime.window(forID: engine.windowID)
    let detail =
      "expected=#\(element.rawValue), \(Self.pictureInPictureDetail(page)), reported=\(reported), "
      + "selected=\(store.session.selectedPage?.tab.id == tab), visible=\(store.visiblePageIDs.contains(tab)), "
      + "windowVisible=\(window?.isVisible == true), key=\(window?.isKeyWindow == true), "
      + "controls=\(attachment), controlsForTab=\(controls.tabID == tab)"
    return (false, detail)
  }

  nonisolated static func pictureInPictureDetail(_ page: [String: Any]?) -> String {
    guard let page else { return "page unavailable" }
    let active = page["active"] as? String ?? ""
    let target = ["video", "clip", "none"].contains(active) ? active : "other"
    return "active=\(target), ready=\(page["ready"] as? Int ?? -1), "
      + "paused=\(page["paused"] as? Bool == true), hidden=\(page["visibility"] as? String == "hidden"), "
      + "enabled=\(page["enabled"] as? Bool == true), pipError=\(page["pipError"] as? Bool == true)"
  }

  private var mediaURL: URL {
    var components = URLComponents(url: fixture, resolvingAgainstBaseURL: false)!
    components.path = "/media"
    return components.url!
  }

  struct FixturePlayback {
    let domReady: Bool
    let handlersReady: Bool
    let liveCanvas: Bool
    let playing: Bool
    let decoded: Bool

    init(_ sample: [String: Any]?) {
      domReady = sample?["domReady"] as? Bool == true
      handlersReady = sample?["handlersReady"] as? Bool == true
      liveCanvas = sample?["liveCanvas"] as? Bool == true
      playing = sample?["playing"] as? Bool == true
      decoded = sample?["decoded"] as? Bool == true
    }

    var readyForGesture: Bool { domReady && handlersReady && liveCanvas }
    var started: Bool { readyForGesture && playing && decoded }
    var detail: String {
      "dom=\(domReady), handlers=\(handlersReady), liveCanvas=\(liveCanvas), playing=\(playing), decoded=\(decoded)"
    }
  }

  private func fixturePlayback(_ tab: UUID) async -> FixturePlayback {
    let sample = await evaluate(
      tab,
      """
      (()=>{
        const video=document.getElementById('video'),canvas=document.getElementById('canvas');
        if(document.documentElement.dataset.arcusisFixture!=='media'||!video||!canvas)return null;
        const source=video.srcObject,track=source?.getVideoTracks?.()[0];
        return {domReady:document.readyState!=='loading',handlersReady:window.arcusisMediaReady===true,
          liveCanvas:source instanceof MediaStream && source.active && track?.canvas===canvas && track.readyState==='live',
          playing:!video.paused && !video.ended,
          decoded:video.readyState>=2 && video.videoWidth>0 && video.videoHeight>0};
      })()
      """)
    return FixturePlayback(sample)
  }

  private func startPlayback(_ tab: UUID) async throws {
    let reply = await evaluate(
      tab,
      "(()=>{document.getElementById('video').play();return {started:true};})()",
      userGesture: true)
    guard reply?["started"] as? Bool == true else {
      let sample = await fixturePlayback(tab)
      throw MediaSessionProbeFailure("Fixture play gesture was not acknowledged: \(sample.detail)")
    }
    try await waitUntil("fixture video plays a decoded frame after gesture acknowledgement") {
      await self.fixturePlayback(tab).started
    }
    checks.append("fixture video starts on a user gesture")
  }

  private func expectHandled(_ action: MediaSessionAction, _ name: String, in media: UUID)
    async throws
  {
    try expect(
      store.performMedia(.perform(action), tabID: media), "\(name) is sent to the page")
    try await waitForHandler(name, in: media)
  }

  private func waitForHandler(_ name: String, in media: UUID) async throws {
    try await waitUntil("\(name) reaches the page's handler") {
      let log = await self.evaluate(media, "({log:window.arcusisMediaLog})")?["log"] as? [String]
      return log?.last == name
    }
    checks.append("\(name) runs the page's Media Session handler")
  }

  private func waitForSession(
    _ tab: UUID, line: UInt = #line, _ predicate: @escaping (MediaSessionState) -> Bool
  ) async throws -> MediaSessionState {
    for _ in 0..<100 {
      if let state = store.media.sessions[tab], predicate(state) { return state }
      try await Task.sleep(for: .milliseconds(100))
    }
    let state = store.media.sessions[tab]
    let element =
      state == nil
      ? nil
      : await evaluate(
        tab,
        "({volume:document.getElementById('video')?.volume,muted:document.getElementById('video')?.muted})"
      )
    throw MediaSessionProbeFailure(Self.timeoutMessage(line: line, state: state, element: element))
  }

  static func timeoutMessage(
    line: UInt, state: MediaSessionState?, element: [String: Any]?
  ) -> String {
    guard let state else { return "Timed out waiting for a media session at line \(line)." }
    return "Media timeout at line \(line): \(state.playbackState.rawValue), "
      + "volume=\(String(describing: state.volume)), "
      + "element=\(String(describing: element)), "
      + "video=\(state.hasVideo), artist=\(!state.artist.isEmpty), album=\(!state.album.isEmpty), "
      + "artwork=\(state.artwork != nil), actions=\(state.actions.count), "
      + "muted=\(state.muted), silent=\(state.silent), pip=\(state.pictureInPicture != nil)."
  }

  private func waitUntil(_ name: String, _ condition: () async -> Bool) async throws {
    for _ in 0..<100 {
      if await condition() { return }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw MediaSessionProbeFailure("Timed out: \(name).")
  }

  private func evaluate(_ tab: UUID, _ expression: String, userGesture: Bool = false) async
    -> [String: Any]?
  {
    let json: String? = await withCheckedContinuation { continuation in
      if userGesture {
        runtime.evaluateProbeUserGesture(inTabID: tab.uuidString, script: expression) {
          continuation.resume(returning: $0)
        }
      } else {
        runtime.evaluate(inTabID: tab.uuidString, script: expression) {
          continuation.resume(returning: $0)
        }
      }
    }
    guard let data = json?.data(using: .utf8) else { return nil }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  }

  private func capture(name: String) async throws {
    let size = NSSize(width: 200, height: 520)
    let host = NSHostingView(
      rootView: BrowserSidebar(store: store).frame(width: size.width, height: size.height)
        .background(Color(nsColor: .windowBackgroundColor)))
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    try await Task.sleep(for: .milliseconds(100))
    host.layoutSubtreeIfNeeded()
    guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
      throw MediaSessionProbeFailure("Could not render the sidebar player.")
    }
    host.cacheDisplay(in: host.bounds, to: bitmap)
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
      throw MediaSessionProbeFailure("Could not encode the sidebar player.")
    }
    try png.write(to: root.appending(path: name), options: .atomic)
  }

  private func expect(
    _ condition: Bool, _ name: String, detail: @autoclosure () -> String = ""
  ) throws {
    guard condition else {
      let suffix = detail()
      throw MediaSessionProbeFailure(suffix.isEmpty ? name : "\(name): \(suffix)")
    }
    checks.append(name)
  }
}

private struct MediaSessionProbeFailure: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}
