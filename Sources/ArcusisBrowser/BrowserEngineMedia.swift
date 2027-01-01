// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Foundation

extension BrowserEngine {
  func receiveMediaSession(_ identity: String, payload: [String: Any]?) {
    guard let id = ownedLiveTab(identity) else { return }
    let state = payload.flatMap(MediaSessionState.init(payload:))
    store?.media.update(id, state: state)
    #if !SHAAR_APPSTORE
      if let ducker = ZermLinkControl.shared.ducker, ducker.isDuckingActive {
        ducker.noteTabAudioStateChanged(duckableTabSnapshot(for: id))
      }
    #endif
    handOffPictureInPicture()
    if pictureInPictureControls.tabID == id {
      pictureInPictureControls.update(state?.pictureInPicture)
    }
  }

  func performMedia(_ command: MediaCommand, tabID: UUID) -> Bool {
    if let page = webKitTabs.page(tabID) {
      if case .setMuted(let muted) = command { return setMuted(muted, page: page) }
      return webKitTabs.playback.perform(command, on: page)
    }
    if nativeFileTabs.page(tabID) != nil { return false }
    guard let identity = ownedLiveTab(tabID.uuidString).map(\.uuidString) else { return false }
    switch command {
    case .perform(let action, let seconds):
      return runtime.sendMediaSessionAction(action.bridgeAction, seconds: seconds, tabID: identity)
    case .setMuted(let muted):
      guard runtime.setMuted(muted, tabID: identity) else { return false }
      if muted { tabsMutedByUser.insert(tabID) } else { tabsMutedByUser.remove(tabID) }
      #if !SHAAR_APPSTORE
        ZermLinkControl.shared.ducker?.noteUserChangedMute(for: tabID, muted: muted)
      #endif
      return true
    case .setVolume(let volume):
      let ok = runtime.setMediaVolume(volume, tabID: identity)
      #if !SHAAR_APPSTORE
        if ok { ZermLinkControl.shared.ducker?.noteUserChangedVolume(for: tabID) }
      #endif
      return ok
    }
  }

  func setMediaDuckingMultiplier(_ multiplier: Double, for tabID: UUID) -> Bool {
    if webKitTabs.page(tabID) != nil || nativeFileTabs.page(tabID) != nil { return false }
    guard let identity = ownedLiveTab(tabID.uuidString)?.uuidString else { return false }
    return runtime.setMediaDuckingMultiplier(multiplier, tabID: identity)
  }

  private func setMuted(_ muted: Bool, page: WebKitPage) -> Bool {
    let id = page.tabID
    guard webKitTabs.canMute else { return false }
    page.setMuted(muted)
    if muted { tabsMutedByUser.insert(id) } else { tabsMutedByUser.remove(id) }
    #if !SHAAR_APPSTORE
      ZermLinkControl.shared.ducker?.noteUserChangedMute(for: id, muted: muted)
    #endif
    store?.setSoundNeedsPress(muted, for: id)
    webKitTabs.playback.muteChanged(id)
    return true
  }

  /// Mutes the new native document of a tab that the user muted. Runs in the same turn that
  /// opened it, so its page cannot be heard before.
  func restoreUserMute(_ tabID: UUID) {
    guard tabsMutedByUser.contains(tabID) else { return }
    _ = runtime.setMuted(true, tabID: tabID.uuidString)
  }

  /// The user's mute goes along when a tab moves to this window.
  func takeOverUserMute(of tabID: UUID, from source: BrowserEngine?) {
    source?.forgetOverriddenMute(tabID)
    guard source?.tabsMutedByUser.remove(tabID) != nil else { return }
    tabsMutedByUser.insert(tabID)
  }

  /// An extension can unmute the tab after the user. The next document then stays audible. Only the
  /// user unmutes a WebKit page, and that is noted at once.
  func forgetOverriddenMute(_ tabID: UUID) {
    guard webKitTabs.page(tabID) == nil, nativeFileTabs.page(tabID) == nil,
      store?.media.sessions[tabID]?.muted == false
    else {
      return
    }
    tabsMutedByUser.remove(tabID)
  }

  /// Drops a tab's playback and picture-in-picture state.
  func forgetMedia(_ tabID: UUID) {
    #if !SHAAR_APPSTORE
      ZermLinkControl.shared.ducker?.noteTabMediaForgotten(tabID)
    #endif
    store?.media.remove(tabID)
    autoPictureInPicture.forget(tabID)
    store?.separateFullscreen?.cancelPictureInPicture(for: tabID)
    pictureInPictureEnterGate.cancelPending(for: tabID)
    pictureInPictureControls.detach(from: tabID)
  }

  /// Opens picture-in-picture for pages that leave the screen and closes it for pages that
  /// return. Runs before native selection changes and after every window report.
  func handOffPictureInPicture() {
    _ = evaluateWindowPresence()
  }

  @discardableResult
  private func evaluateWindowPresence() -> Bool {
    guard !isClosed, let store else {
      cancelFrontWindowRecheck()
      return false
    }
    let visibleLive = store.visiblePageIDs.intersection(liveTabs)
    let capturing = Set(mediaAccess.compactMap { $0.value.isCapturing ? $0.key : nil })
    let checkFrontWindow = needsFrontWindowCheck(visibleLive: visibleLive, capturing: capturing)
    let window = pageWindow
    let report =
      windowReport?(window) ?? WindowReport(window, checkFrontWindow: checkFrontWindow)
    windowPresence.update(report, isTransitioning: store.isFullscreenTransitioning)
    scheduleWindowPresenceRecheck()
    if windowPresence.isOnScreen {
      spaceReturnRecheck?.cancel()
      spaceReturnRecheck = nil
    }
    let canContinueRecheck = shouldContinueFrontWindowRecheck(
      after: report, visibleLive: visibleLive, capturing: capturing)
    if !canContinueRecheck {
      cancelFrontWindowRecheck()
    }
    autoPictureInPicture.visiblePagesChanged(
      to: windowPresence.isOnScreen ? visibleLive : [],
      sessions: store.media.sessions, capturingPages: capturing,
      allowed: { store.automaticPictureInPictureAllowed(forTab: $0) })
    return canContinueRecheck
  }

  /// The window that shows the selected page: its own one in fullscreen, or the browser window.
  private var pageWindow: NSWindow? {
    store?.fullscreenPageWindow ?? runtime.window(forID: windowID)
  }

  func cancelFrontWindowRecheck() {
    frontWindowRecheckGeneration &+= 1
    frontWindowRecheck?.cancel()
    frontWindowRecheck = nil
  }

  private func shouldContinueFrontWindowRecheck(
    after report: WindowReport, visibleLive: Set<UUID>, capturing: Set<UUID>
  ) -> Bool {
    guard !isClosed, windowPresence.isOnScreen,
      report.isOrderedIn, !report.isMiniaturized, !report.isKey,
      report.isDrawn, report.isOnActiveSpace,
      !report.hasOtherDisplays, !report.hasNormalWindowInFront
    else { return false }
    return needsFrontWindowCheck(visibleLive: visibleLive, capturing: capturing)
  }

  /// Only inspect WindowServer z-order when picture-in-picture is open or a currently visible
  /// live page is eligible to enter it.
  func needsFrontWindowCheck(visibleLive: Set<UUID>, capturing: Set<UUID>) -> Bool {
    guard let store else { return false }
    if !autoPictureInPicture.openPages.isEmpty { return true }
    if !capturing.isDisjoint(with: visibleLive) { return true }
    return visibleLive.contains { hasVideoToFloat($0, in: store) }
  }

  /// Leaving this page would open picture-in-picture by itself.
  func wouldFloat(_ tabID: UUID) -> Bool {
    guard let store, store.automaticPictureInPictureAllowed(forTab: tabID) else { return false }
    return mediaAccess[tabID]?.isCapturing == true || hasVideoToFloat(tabID, in: store)
  }

  private func hasVideoToFloat(_ tabID: UUID, in store: BrowserStore) -> Bool {
    guard let session = store.media.sessions[tabID] else { return false }
    return session.prefersPlaybackControls && session.hasVideo && session.pictureInPicture == nil
  }

  /// Handles `NSWindow.didResignKeyNotification`, scheduling bounded short-step rechecks when a
  /// newly activated app's window may not yet be committed to WindowServer.
  func windowResignedKey() {
    if evaluateWindowPresence() { scheduleFrontWindowRecheck() }
  }

  /// Handles Space and active-application changes, with one bounded recheck when an automatic
  /// picture-in-picture window is open and macOS has not yet revealed this window's Space, or
  /// bounded short-step rechecks when another app just activated before committing its normal
  /// window to WindowServer.
  func spaceOrActivationChanged(appActivated: Bool = false) {
    let canContinueRecheck = evaluateWindowPresence()
    scheduleSpaceReturnRecheck()
    if appActivated, canContinueRecheck { scheduleFrontWindowRecheck() }
  }

  func fullscreenTransitionEnded() {
    windowPresence.transitionEnded()
    handOffPictureInPicture()
  }

  /// macOS does not report that a window is still covered, so ask again.
  private func scheduleWindowPresenceRecheck() {
    windowPresenceRecheck?.cancel()
    windowPresenceRecheck = nil
    guard windowPresence.needsRecheck else { return }
    windowPresenceRecheck = Task { [weak self] in
      do { try await Task.sleep(for: WindowPresence.settleTime) } catch { return }
      self?.handOffPictureInPicture()
    }
  }

  /// macOS can activate Finder or Shaar before it reveals this window's Space, so check once
  /// more after the transition settles without taking the keyboard from any other app.
  private func scheduleSpaceReturnRecheck() {
    spaceReturnRecheck?.cancel()
    spaceReturnRecheck = nil
    guard !isClosed, !windowPresence.isOnScreen, !autoPictureInPicture.openPages.isEmpty,
      let window = pageWindow, window.isVisible, !window.isMiniaturized
    else { return }
    spaceReturnRecheck = Task { [weak self] in
      do { try await Task.sleep(for: WindowPresence.spaceReturnRecheckDelay) } catch { return }
      self?.spaceReturnRecheck = nil
      self?.handOffPictureInPicture()
    }
  }

  /// macOS can deliver `didResignKeyNotification` and `didActivateApplicationNotification` before
  /// a newly launched app's normal window commits to WindowServer. Check on short 50 ms steps up
  /// to 600 ms (12 steps), stopping immediately as soon as a front window appears, the page is
  /// hidden, or this window regains key, departs or closes.
  private func scheduleFrontWindowRecheck() {
    cancelFrontWindowRecheck()
    let generation = frontWindowRecheckGeneration
    frontWindowRecheck = Task { [weak self] in
      for _ in 0..<WindowPresence.frontWindowRecheckMaxSteps {
        do { try await Task.sleep(for: WindowPresence.frontWindowRecheckInterval) } catch { return }
        guard let self, !Task.isCancelled, self.frontWindowRecheckGeneration == generation
        else { return }
        guard self.evaluateWindowPresence() else { break }
      }
      if let self, self.frontWindowRecheckGeneration == generation {
        self.frontWindowRecheck = nil
      }
    }
  }

  func receivePictureInPicture(_ identity: String, active: Bool) {
    guard let id = ownedLiveTab(identity) else { return }
    // Never close automatic floating video for a tab the user was watching; only exit PiP when
    // an agent's own action opened it while the user is working somewhere else.
    if active && !autoPictureInPicture.isAutomaticRequest(for: id)
      && isLastInputByAgent(id) && !isTabVisibleInActiveKeyWindow(id)
    {
      runtime.exitPictureInPicture(inTabID: identity)
      return
    }
    autoPictureInPicture.pictureInPictureChanged(id, active: active)
    if active {
      pictureInPictureEnterGate.pictureInPictureOpened(for: id)
      let video =
        store?.pageWindowTabID == id
        ? (runtime as? ARCShaarRuntime)?.visiblePictureInPictureVideoWindow() : nil
      store?.presentFloatingVideo(video, for: id) { [weak self] in
        guard let self, autoPictureInPicture.openPages.contains(id) else { return }
        pictureInPictureControls.attach(
          tabID: id, siteURL: store?.session.page(forTabID: id)?.tab.url,
          finding: { [weak self] in self?.runtime.pictureInPictureVideoWindow(forTabID: identity) },
          video: { [weak self] in self?.store?.media.sessions[id]?.pictureInPicture })
      }
    } else {
      store?.separateFullscreen?.cancelPictureInPicture(for: id)
      pictureInPictureControls.detach(from: id)
    }
  }

  func performPictureInPicture(_ command: PictureInPictureControls.Command, tabID: UUID) {
    guard let identity = ownedLiveTab(tabID.uuidString)?.uuidString else { return }
    switch command {
    case .play:
      runtime.sendPictureInPictureCommand(.play, seconds: 0, tabID: identity)
    case .pause:
      runtime.sendPictureInPictureCommand(.pause, seconds: 0, tabID: identity)
    case .seek(let seconds):
      runtime.sendPictureInPictureCommand(.seek, seconds: seconds, tabID: identity)
    case .action(let action):
      switch action {
      case .previous, .next:
        let track: ARCMediaSessionAction = action == .previous ? .previousTrack : .nextTrack
        runtime.sendMediaSessionAction(track, seconds: 0, tabID: identity)
      case .microphone:
        runtime.sendPictureInPictureCommand(.microphone, seconds: 0, tabID: identity)
      case .camera:
        runtime.sendPictureInPictureCommand(.camera, seconds: 0, tabID: identity)
      case .hangUp:
        runtime.sendPictureInPictureCommand(.hangUp, seconds: 0, tabID: identity)
      }
    case .skip(let seconds):
      runtime.sendPictureInPictureCommand(.skip, seconds: seconds, tabID: identity)
    case .close:
      runtime.exitPictureInPicture(inTabID: identity)
    case .backToTab:
      runtime.exitPictureInPicture(inTabID: identity)
      showRequestedTab(identity)
    }
  }

  /// Engine-originated tab activation (window.focus, named window.open, opener.focus, or a
  /// notification click). Ignored when the last input in that tab came from an agent, unless the
  /// person just clicked a website notification.
  func handleTabActivationRequest(
    _ identity: String,
    hasRecentNotificationClick: Bool = ARCShaarActivationGuard()?.hasRecentNotificationClick == true
  ) {
    guard let id = ownedLiveTab(identity) else { return }
    if !hasRecentNotificationClick && shouldSuppressFocusForAgent(id) { return }
    showRequestedTab(identity)
  }

  /// Back to Tab in the picture-in-picture window, or a page that focuses itself.
  func showRequestedTab(_ identity: String) {
    guard let id = ownedLiveTab(identity), let store else { return }
    store.selectPage(id)
    runtime.window(forID: windowID)?.bringForward()
  }

  /// A new page starts with its handler registered; withhold it when the site is turned off.
  func withholdAutomaticPictureInPictureIfOff(_ tabID: UUID, url: URL) {
    guard ownedLiveTab(tabID.uuidString) != nil, let store,
      let profileID = store.session.profileID(forTabID: tabID),
      !store.automaticPictureInPictureAllowed(for: url, profileID: profileID)
    else { return }
    runtime.setAutoPictureInPictureAllowed(false, tabID: tabID.uuidString)
  }

  func applyAutomaticPictureInPicture(site: String, profileID: UUID) {
    guard !isClosed, let store else { return }
    for tabID in liveTabs where store.session.profileID(forTabID: tabID) == profileID {
      guard let url = store.session.page(forTabID: tabID)?.tab.url,
        SiteSettingKey.site(for: url) == site
      else { continue }
      runtime.setAutoPictureInPictureAllowed(
        store.automaticPictureInPictureAllowed(for: url, profileID: profileID),
        tabID: tabID.uuidString)
    }
  }

  /// A live tab that this window's engine owns.
  private func ownedLiveTab(_ identity: String) -> UUID? {
    guard !isClosed, runtime.windowID(forTabID: identity) == windowID,
      let id = UUID(uuidString: identity), liveTabs.contains(id)
    else { return nil }
    return id
  }
}

extension MediaSessionAction {
  var bridgeAction: ARCMediaSessionAction {
    switch self {
    case .play: .play
    case .pause: .pause
    case .previousTrack: .previousTrack
    case .nextTrack: .nextTrack
    case .seekBackward: .seekBackward
    case .seekForward: .seekForward
    case .seekTo: .seekTo
    }
  }
}

extension AutoPictureInPicture.Engine {
  @MainActor
  static func chromium(
    _ runtime: ARCChromiumRuntime, gate: PictureInPictureEnterGate, store: BrowserStore
  ) -> Self {
    Self(
      enter: { [weak store] page, completed in
        let started = gate.begin(for: page)
        let finish: @Sendable (Bool, (@MainActor @Sendable () -> Void)?) -> Void = {
          requested, after in
          let done: @MainActor () -> Void = {
            completed(requested)
            after?()
          }
          if Thread.isMainThread {
            MainActor.assumeIsolated(done)
          } else {
            DispatchQueue.main.async { MainActor.assumeIsolated(done) }
          }
          if !requested { gate.end(generation: started, page: page) }
        }
        let reply: @Sendable (Bool) -> Void = { finish($0, nil) }
        guard let controller = store?.separateFullscreen, controller.pageWindowTabID == page
        else {
          store?.separateFullscreen?.cancelPictureInPicture(for: page, keepingAlreadyOpen: true)
          return runtime.enterPictureInPicture(inTabID: page.uuidString, completion: reply)
        }
        guard controller.pageWindow?.isOnActiveSpace == true else {
          controller.cancelPictureInPicture(for: page)
          controller.holdPageWindowForFloatingVideo(for: page)
          return runtime.enterPictureInPicture(inTabID: page.uuidString) {
            [weak controller] requested in
            finish(requested) { controller?.dismissForFloatingVideo(for: page) }
          }
        }
        controller.preparePictureInPicture(for: page) { [weak store, weak controller] ready in
          guard ready else { return reply(false) }
          // The user may already be back, or the tab may have moved or stopped playing.
          guard let engine = store?.engine, !engine.isClosed,
            engine.liveTabs.contains(page), !engine.events.router.isWindowClosing(engine.windowID),
            !engine.autoPictureInPicture.visiblePages.contains(page), engine.wouldFloat(page)
          else {
            controller?.dismissForFloatingVideo(for: page)
            return reply(false)
          }
          runtime.enterPictureInPicture(inTabID: page.uuidString) { [weak controller] requested in
            finish(requested) { controller?.dismissForFloatingVideo(for: page) }
          }
        }
      },
      exit: { runtime.exitPictureInPicture(inTabID: $0.uuidString) },
      handlesAutomatically: { runtime.engineHandlesAutoPictureInPicture(forTabID: $0.uuidString) })
  }
}

extension NSWindow {
  /// Offscreen windows, such as verification hosts, are never ordered on screen.
  func bringForward(activateApp: () -> Void = { NSApp.activate() }) {
    guard isVisible || isMiniaturized else { return }
    if isMiniaturized { deminiaturize(nil) }
    activateApp()
    makeKeyAndOrderFront(nil)
  }
}
