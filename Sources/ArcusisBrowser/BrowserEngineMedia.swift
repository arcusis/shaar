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
    handOffPictureInPicture()
    if pictureInPictureControls.tabID == id {
      pictureInPictureControls.update(state?.pictureInPicture)
    }
  }

  func performMedia(_ command: MediaCommand, tabID: UUID) -> Bool {
    guard let identity = ownedLiveTab(tabID.uuidString).map(\.uuidString) else { return false }
    switch command {
    case .perform(let action, let seconds):
      return runtime.sendMediaSessionAction(action.bridgeAction, seconds: seconds, tabID: identity)
    case .setMuted(let muted):
      return runtime.setMuted(muted, tabID: identity)
    case .setVolume(let volume):
      return runtime.setMediaVolume(volume, tabID: identity)
    }
  }

  /// Drops a tab's playback and picture-in-picture state.
  func forgetMedia(_ tabID: UUID) {
    store?.media.remove(tabID)
    autoPictureInPicture.forget(tabID)
    pictureInPictureEnterGate.cancelPending(for: tabID)
    pictureInPictureControls.detach(from: tabID)
  }

  /// Opens picture-in-picture for pages that leave the screen and closes it for pages that
  /// return. Runs before native selection changes and after every window report.
  func handOffPictureInPicture() {
    _ = evaluateWindowPresence()
  }

  private func evaluateWindowPresence() -> WindowReport? {
    guard !isClosed, let store else { return nil }
    let visibleLive = store.visiblePageIDs.intersection(liveTabs)
    let capturing = Set(mediaAccess.compactMap { $0.value.isCapturing ? $0.key : nil })
    let checkFrontWindow = needsFrontWindowCheck(visibleLive: visibleLive, capturing: capturing)
    let window = runtime.window(forID: windowID)
    let report =
      windowReport?(window) ?? WindowReport(window, checkFrontWindow: checkFrontWindow)
    windowPresence.update(report, isTransitioning: store.isFullscreenTransitioning)
    scheduleWindowPresenceRecheck()
    if windowPresence.isOnScreen {
      spaceReturnRecheck?.cancel()
      spaceReturnRecheck = nil
    }
    if !windowPresence.isOnScreen || report.isKey || report.hasOtherDisplays {
      frontWindowRecheck?.cancel()
      frontWindowRecheck = nil
    }
    autoPictureInPicture.visiblePagesChanged(
      to: windowPresence.isOnScreen ? visibleLive : [],
      sessions: store.media.sessions, capturingPages: capturing,
      allowed: { store.automaticPictureInPictureAllowed(forTab: $0) })
    return report
  }

  /// Only inspect WindowServer z-order when picture-in-picture is open or a currently visible
  /// live page is eligible to enter it.
  func needsFrontWindowCheck(visibleLive: Set<UUID>, capturing: Set<UUID>) -> Bool {
    guard let store else { return false }
    if !autoPictureInPicture.openPages.isEmpty { return true }
    if !capturing.isDisjoint(with: visibleLive) { return true }
    return visibleLive.contains { id in
      guard let session = store.media.sessions[id] else { return false }
      return session.prefersPlaybackControls && session.hasVideo && session.pictureInPicture == nil
    }
  }

  /// Handles `NSWindow.didResignKeyNotification`, scheduling one bounded recheck when a newly
  /// activated app's window may not yet be committed to WindowServer.
  func windowResignedKey() {
    guard let report = evaluateWindowPresence() else { return }
    scheduleFrontWindowRecheck(after: report)
  }

  /// Handles Space and active-application changes, with one bounded recheck when an automatic
  /// picture-in-picture window is open and macOS has not yet revealed this window's Space, or
  /// when another app just activated before committing its normal window to WindowServer.
  func spaceOrActivationChanged(appActivated: Bool = false) {
    let report = evaluateWindowPresence()
    scheduleSpaceReturnRecheck()
    if appActivated, let report { scheduleFrontWindowRecheck(after: report) }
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
      let window = runtime.window(forID: windowID), window.isVisible, !window.isMiniaturized
    else { return }
    spaceReturnRecheck = Task { [weak self] in
      do { try await Task.sleep(for: WindowPresence.spaceReturnRecheckDelay) } catch { return }
      self?.spaceReturnRecheck = nil
      self?.handOffPictureInPicture()
    }
  }

  /// macOS can deliver `didResignKeyNotification` and `didActivateApplicationNotification` before
  /// a newly launched app's normal window commits to WindowServer. Check once more after
  /// `settleTime` while this single-display window is still on screen and inactive.
  private func scheduleFrontWindowRecheck(after report: WindowReport) {
    frontWindowRecheck?.cancel()
    frontWindowRecheck = nil
    guard !isClosed, let store, windowPresence.isOnScreen, report.isOrderedIn,
      !report.isMiniaturized, !report.isKey, !report.hasOtherDisplays
    else { return }
    let visibleLive = store.visiblePageIDs.intersection(liveTabs)
    let capturing = Set(mediaAccess.compactMap { $0.value.isCapturing ? $0.key : nil })
    guard needsFrontWindowCheck(visibleLive: visibleLive, capturing: capturing) else { return }
    frontWindowRecheck = Task { [weak self] in
      do { try await Task.sleep(for: WindowPresence.settleTime) } catch { return }
      self?.frontWindowRecheck = nil
      self?.handOffPictureInPicture()
    }
  }

  func receivePictureInPicture(_ identity: String, active: Bool) {
    guard let id = ownedLiveTab(identity) else { return }
    autoPictureInPicture.pictureInPictureChanged(id, active: active)
    if active {
      pictureInPictureEnterGate.pictureInPictureOpened(for: id)
      let identity = id.uuidString
      pictureInPictureControls.attach(
        tabID: id,
        finding: { [weak self] in self?.runtime.pictureInPictureVideoWindow(forTabID: identity) },
        video: { [weak self] in self?.store?.media.sessions[id]?.pictureInPicture })
    } else {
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
    case .skip(let seconds):
      runtime.sendPictureInPictureCommand(.skip, seconds: seconds, tabID: identity)
    case .close:
      runtime.exitPictureInPicture(inTabID: identity)
    case .backToTab:
      runtime.exitPictureInPicture(inTabID: identity)
      showRequestedTab(identity)
    }
  }

  /// Back to Tab in the picture-in-picture window, or a page that focuses itself.
  func showRequestedTab(_ identity: String) {
    guard let id = ownedLiveTab(identity), let store else { return }
    store.selectPage(id)
    // Offscreen windows, such as verification hosts, are never ordered on screen.
    guard let window = runtime.window(forID: windowID), window.isVisible || window.isMiniaturized
    else { return }
    if window.isMiniaturized { window.deminiaturize(nil) }
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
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
  static func chromium(_ runtime: ARCChromiumRuntime, gate: PictureInPictureEnterGate) -> Self {
    Self(
      enter: { page, completed in
        let started = gate.begin(for: page)
        runtime.enterPictureInPicture(inTabID: page.uuidString) { requested in
          if Thread.isMainThread {
            MainActor.assumeIsolated { completed(requested) }
          } else {
            DispatchQueue.main.async { completed(requested) }
          }
          if !requested { gate.end(generation: started, page: page) }
        }
      },
      exit: { runtime.exitPictureInPicture(inTabID: $0.uuidString) },
      handlesAutomatically: { runtime.engineHandlesAutoPictureInPicture(forTabID: $0.uuidString) })
  }
}
