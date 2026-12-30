// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// Shows the page of a browser window in fullscreen when the page asks for it.
@MainActor
protocol HTMLFullscreenPresenting: AnyObject {
  /// The user ended the fullscreen; the page has to leave it too.
  var onDismiss: (() -> Void)? { get set }
  var onPresented: (() -> Void)? { get set }
  var onTransitionEnded: (() -> Void)? { get set }
  /// The page moved into or out of its own window, or fills the browser window or not.
  var onPlacementChanged: (() -> Void)? { get set }
  /// The user left the page's own window, and the page does not come back for it.
  var onLeft: (() -> Void)? { get set }
  /// The user pressed the close button of the browser window.
  var onCloseRequest: (() -> Void)? { get set }
  var transitioning: Bool { get }
  /// The frame of the browser window without the fullscreen, if that changed it.
  var restoreFrame: NSRect? { get }
  /// A page in fullscreen covers the browser window itself.
  var fillsBrowserWindow: Bool { get }
  /// The page's own window and its tab, while it has one.
  var pageWindow: NSWindow? { get }
  var pageWindowTabID: UUID? { get }

  func attach(to window: NSWindow)
  func detach()
  func request(_ active: Bool)
}

/// Gives a page in fullscreen a window of its own and leaves the browser window as it was (#4094).
/// `HTMLFullscreenWindowState` decides; this class moves the page and talks to macOS.
@MainActor
final class HTMLFullscreenWindowController: NSObject, NSWindowDelegate, HTMLFullscreenPresenting {
  /// A window that the engine knows. It decides whether the pages in it are visible, so a plain
  /// NSWindow would hide the page.
  struct PageWindow {
    let window: NSWindow
    let content: NSView
    let close: () -> Void
  }

  /// What the browser window provides.
  struct Host {
    /// The page that asked for fullscreen.
    var page: () -> (view: NSView, tabID: UUID)?
    var openWindow: () -> PageWindow?
    /// Shown on top of the page, at the top edge.
    var hint: () -> NSView?
    var focusPage: (UUID) -> Void
    /// The page has a video that floats when the user leaves the page.
    var wouldFloat: (UUID) -> Bool = { _ in false }
    var keyboardLocked: (NSWindow) -> Bool = { _ in false }
    var showEscapeHint: (Bool) -> Void = { _ in }
  }

  /// Hidden setting. Off until the separate window passes every test of the current way.
  static let settingKey = "separateFullscreenWindow"

  private struct Presented {
    let page: PageWindow
    let tabID: UUID
  }

  #if !SHAAR_APPSTORE
    var agentPointers: AgentPointers?
    private weak var pointerContainer: ChromiumPageContainerView?
    private var pointerView: FullscreenAgentPointerView?
  #endif

  private let host: Host
  private let displaysShareSpace: () -> Bool
  private let now: () -> ContinuousClock.Instant
  private let notifications: NotificationCenter
  private let floatingVideoHoldLimit: Duration
  private weak var browserWindow: NSWindow?
  private var state = HTMLFullscreenWindowState()
  private var browserIsAnimating = false
  /// The page moves back and the keyboard changes windows. macOS reports each step on its own, and
  /// between them no window seems to show the page to the user.
  private var isReturning = false
  /// Of all windows of the app, the page's window had the keyboard last. It has none itself while
  /// another app is in front.
  private var pageWindowWasUsedLast = false
  private var presented: Presented?
  private var recheck: Task<Void, Never>?
  private var spaceObserver: NSObjectProtocol?
  private var keyObserver: NSObjectProtocol?
  private var escapeMonitor: Any?
  private var afterReturn: [() -> Void] = []
  private var pendingVideo: (tab: UUID, alreadyOpen: Bool, complete: (Bool) -> Void)?
  private var holdingPageWindowForFloatingVideo: (tab: UUID, until: ContinuousClock.Instant)?

  var onDismiss: (() -> Void)?
  var onPresented: (() -> Void)?
  var onTransitionEnded: (() -> Void)?
  var onPlacementChanged: (() -> Void)?
  var onLeft: (() -> Void)?
  var onCloseRequest: (() -> Void)?
  var transitioning: Bool {
    if browserIsAnimating || isReturning || state.isMoving { return true }
    return browserWindow.map { state.mayReturn(surroundings(of: $0)) } ?? false
  }
  let restoreFrame: NSRect? = nil
  var fillsBrowserWindow: Bool { state.phase == .inBrowserWindow }
  var pageWindow: NSWindow? { presented?.page.window }
  var pageWindowTabID: UUID? { presented?.tabID }

  init(
    host: Host,
    displaysShareSpace: @escaping () -> Bool = {
      !NSScreen.screensHaveSeparateSpaces && NSScreen.screens.count > 1
    },
    now: @escaping () -> ContinuousClock.Instant = { .now },
    notifications: NotificationCenter = .default,
    floatingVideoHoldLimit: Duration = HTMLFullscreenWindowState.returnLimit
  ) {
    self.host = host
    self.displaysShareSpace = displaysShareSpace
    self.now = now
    self.notifications = notifications
    self.floatingVideoHoldLimit = floatingVideoHoldLimit
  }

  func attach(to window: NSWindow) {
    guard window.delegate == nil else { return }
    browserWindow = window
    window.delegate = self
    spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.scheduleUpdate() }
    }
    keyObserver = notifications.addObserver(
      forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
    ) { [weak self] notification in
      let window = notification.object as? NSWindow
      MainActor.assumeIsolated {
        guard let self else { return }
        self.pageWindowWasUsedLast = window != nil && window === self.pageWindow
      }
    }
  }

  func detach() {
    holdingPageWindowForFloatingVideo = nil
    finishVideoRequest(false)
    afterReturn.removeAll()
    onDismiss = nil
    endNow(closing: .browser)
    recheck?.cancel()
    if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
    spaceObserver = nil
    if let keyObserver { notifications.removeObserver(keyObserver) }
    keyObserver = nil
    if browserWindow?.delegate === self { browserWindow?.delegate = nil }
    browserWindow = nil
    onPresented = nil
    onTransitionEnded = nil
    onPlacementChanged = nil
    onLeft = nil
    onCloseRequest = nil
  }

  func request(_ active: Bool) {
    guard !active || mayEnter else {
      onDismiss?()
      return
    }
    if !active { clearEscape() }
    state.request(active)
    #if !SHAAR_APPSTORE
      // Returning the page can take the entire exit animation or wait for another Space.
      if !active { removePointers() }
    #endif
    scheduleUpdate()
  }

  private var mayEnter: Bool {
    // The user's command waits for the page. A page that asks again must not hold it up.
    guard afterReturn.isEmpty, pendingVideo == nil, holdingPageWindowForFloatingVideo == nil
    else { return false }
    // Another tab can be in fullscreen now. Only one page can have the window, so both leave.
    guard let presented else { return true }
    return host.page()?.tabID == presented.tabID
  }

  /// Runs `work` once the page is back in the browser window.
  func whenPageIsBack(_ work: @escaping () -> Void) {
    guard presented != nil else { return work() }
    afterReturn.append(work)
  }

  /// A floating video must be created on the destination Space. A command can simply be
  /// discarded on detach, but the engine also needs a reply when the return fails.
  func preparePictureInPicture(
    for tab: UUID, alreadyOpen: Bool = false, completion: @escaping (Bool) -> Void
  ) {
    guard tab == pageWindowTabID else { return completion(true) }
    guard pendingVideo == nil else { return completion(false) }
    pendingVideo = (tab, alreadyOpen, completion)
    dismissPageWindow()
  }

  /// Keeps the off-Space page window open until an in-flight floating video request settles.
  func holdPageWindowForFloatingVideo(for tab: UUID) {
    guard tab == pageWindowTabID else { return }
    holdingPageWindowForFloatingVideo = (tab, now() + floatingVideoHoldLimit)
    scheduleRecheck()
  }

  func isHoldingPageWindowForFloatingVideo(for tab: UUID) -> Bool {
    holdingPageWindowForFloatingVideo?.tab == tab && tab == pageWindowTabID
  }

  /// Starts returning the page to the browser window without deferring a floating video.
  func dismissForFloatingVideo(for tab: UUID) {
    guard tab == pageWindowTabID else { return }
    if holdingPageWindowForFloatingVideo?.tab == tab {
      holdingPageWindowForFloatingVideo = nil
      recheck?.cancel()
      recheck = nil
    }
    cancelPictureInPicture(for: tab)
    dismissPageWindow()
  }

  private func dismissPageWindow() {
    let dismiss = state.isRequested
    request(false)
    if dismiss { onDismiss?() }
  }

  func cancelPictureInPicture(for tab: UUID? = nil, keepingAlreadyOpen: Bool = false) {
    guard tab == nil || pendingVideo?.tab == tab else { return }
    if keepingAlreadyOpen && pendingVideo?.alreadyOpen == true { return }
    finishVideoRequest(false)
  }

  private func finishVideoRequest(_ ready: Bool) {
    let request = pendingVideo
    pendingVideo = nil
    request?.complete(ready)
  }

  // MARK: - Keyboard lock

  /// Leave the original event in the responder chain on the first press. Reposting it would
  /// deliver two key downs to Chromium and could turn a single press into an exit.
  func takesEscape(_ event: NSEvent) -> Bool {
    guard event.type == .keyDown, event.keyCode == 53,
      event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]),
      let window = pageWindow, event.window === window, window.isKeyWindow,
      window.attachedSheet == nil, NSApp.modalWindow == nil
    else { return false }
    switch state.escape(keyboardLocked: host.keyboardLocked(window), isRepeat: event.isARepeat) {
    case .passThrough: return false
    case .passAndShowHint:
      host.showEscapeHint(true)
      return false
    case .exit:
      host.showEscapeHint(false)
      onDismiss?()
      return true
    }
  }

  private func clearEscape() {
    guard state.escapeArmed else { return }
    state.resetEscape()
    host.showEscapeHint(false)
  }

  isolated deinit {
    if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
    finishVideoRequest(false)
  }

  // MARK: - Updates

  private func scheduleUpdate() {
    // Unwind the renderer callback or AppKit notification before moving views.
    DispatchQueue.main.async { [weak self] in self?.update() }
  }

  private func update() {
    guard let browserWindow else { return finishVideoRequest(false) }
    // As with any new window, only the window that the user works in may take the screen.
    let mayStart =
      browserWindow.isVisible && !browserWindow.isMiniaturized && browserWindow.isKeyWindow
    guard state.phase != .idle || mayStart else { return }
    let hadLeft = state.phase == .left
    let surroundings = surroundings(of: browserWindow)
    if let pending = pendingVideo, state.canFloatBeforeReturn(surroundings) {
      handOffOffSpaceFloatingVideo(pending)
      return
    }
    if let holding = holdingPageWindowForFloatingVideo {
      if holding.tab != pageWindowTabID {
        holdingPageWindowForFloatingVideo = nil
      } else if now() >= holding.until {
        dismissForFloatingVideo(for: holding.tab)
        return
      } else {
        scheduleRecheck()
        return
      }
    }
    let canFloat = state.canFloatAfterReturn(surroundings)
    let action = state.next(surroundings, now: now())
    if let action { perform(action) }
    // A timeout closes the fullscreen window too. Restore controls for an existing video
    // even then, but never send a new request on an unconfirmed Space.
    if action == .returnPage { finishVideoRequest(canFloat || pendingVideo?.alreadyOpen == true) }
    if state.phase == .left && !hadLeft { onLeft?() }
    if state.takeDismissal() { onDismiss?() }
    if state.isRequested && state.isPresented {
      #if !SHAAR_APPSTORE
        // A page can cancel its exit before the next update.
        showPointers()
      #endif
      onPresented?()
    }
    // A page can ask again while its last window is on its way out.
    if action == .returnPage && state.isRequested { scheduleUpdate() }
    scheduleRecheck()
  }

  private func handOffOffSpaceFloatingVideo(
    _ pending: (tab: UUID, alreadyOpen: Bool, complete: (Bool) -> Void)
  ) {
    let wasTransitioning = transitioning
    state.holdOffSpaceForFloatingVideo()
    recheck?.cancel()
    recheck = nil
    if !pending.alreadyOpen {
      holdingPageWindowForFloatingVideo = (pending.tab, now() + floatingVideoHoldLimit)
    }
    if wasTransitioning && !transitioning {
      onTransitionEnded?()
    }
    // `onTransitionEnded` may have re-evaluated window presence and started an immediate
    // floating video request, cancelling `pendingVideo` in the process.
    if pendingVideo != nil {
      finishVideoRequest(true)
    }
    if pending.alreadyOpen {
      dismissForFloatingVideo(for: pending.tab)
    } else if holdingPageWindowForFloatingVideo != nil {
      scheduleRecheck()
    }
  }

  private func surroundings(of browserWindow: NSWindow) -> HTMLFullscreenWindowState.Surroundings {
    .init(
      browserIsFullscreen: browserWindow.styleMask.contains(.fullScreen),
      browserIsAnimating: browserIsAnimating,
      browserIsOnActiveSpace: browserWindow.isOnActiveSpace,
      browserIsDrawn: browserWindow.occlusionState.contains(.visible),
      browserIsKey: browserWindow.isKeyWindow,
      pageWindowIsOnActiveSpace: pageWindow?.isOnActiveSpace ?? true,
      pageWindowIsDrawn: pageWindow?.occlusionState.contains(.visible) ?? true,
      pageWouldFloat: pageWindowTabID.map(host.wouldFloat) ?? false,
      displaysShareSpace: displaysShareSpace())
  }

  private var recheckDeadline: ContinuousClock.Instant? {
    if let holding = holdingPageWindowForFloatingVideo, holding.tab == pageWindowTabID {
      return holding.until
    }
    return state.deadline
  }

  /// macOS can ignore a request or report nothing, so every wait has a limit.
  private func scheduleRecheck() {
    recheck?.cancel()
    recheck = nil
    guard let deadline = recheckDeadline else { return }
    let wait = deadline - now()
    recheck = Task { [weak self] in
      do { try await Task.sleep(for: wait) } catch { return }
      self?.update()
    }
  }

  private func perform(_ action: HTMLFullscreenWindowState.Action) {
    switch action {
    case .fillBrowserWindow, .restoreBrowserWindow: onPlacementChanged?()
    case .openPageWindow(let native): openPageWindow(native: native)
    case .leaveNativeFullscreen: pageWindow?.toggleFullScreen(nil)
    case .returnPage: returnPage()
    }
  }

  // MARK: - The page's window

  private func openPageWindow(native: Bool) {
    guard let browserWindow, let page = host.page(), let pageWindow = host.openWindow() else {
      _ = state.endNow()
      return
    }
    presented = Presented(page: pageWindow, tabID: page.tabID)
    escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      self?.takesEscape(event) == true ? nil : event
    }
    let window = pageWindow.window
    configure(window, title: browserWindow.title)
    window.setFrame(
      native ? Self.screenFrame(of: page.view) ?? browserWindow.frame : Self.display(browserWindow),
      display: false)
    let container = addContainer(to: pageWindow.content)
    #if !SHAAR_APPSTORE
      pointerContainer = container
      showPointers()
    #endif
    // The window comes first, so that the page is in a visible window at every moment.
    window.makeKeyAndOrderFront(nil)
    pageWindowWasUsedLast = true
    ChromiumPageContainerView.lend(page.view, tabID: page.tabID, to: container)
    host.focusPage(page.tabID)
    onPlacementChanged?()
    if native { window.toggleFullScreen(nil) } else { onTransitionEnded?() }
  }

  private func configure(_ window: NSWindow, title: String) {
    window.delegate = self
    window.title = title
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.styleMask.insert(.fullSizeContentView)
    window.backgroundColor = .black
    window.animationBehavior = .none
    window.tabbingMode = .disallowed
    window.isRestorable = false
  }

  private func addContainer(to content: NSView) -> ChromiumPageContainerView {
    let container = ChromiumPageContainerView(frame: content.bounds)
    container.autoresizingMask = [.width, .height]
    content.addSubview(container)
    if let hint = host.hint() {
      hint.translatesAutoresizingMaskIntoConstraints = false
      content.addSubview(hint)
      NSLayoutConstraint.activate([
        hint.topAnchor.constraint(equalTo: content.topAnchor),
        hint.centerXAnchor.constraint(equalTo: content.centerXAnchor),
      ])
    }
    return container
  }

  #if !SHAAR_APPSTORE
    private func showPointers() {
      guard let presented, let container = pointerContainer, let agentPointers, pointerView == nil
      else { return }
      let view = FullscreenAgentPointerView(
        rootView: AgentPointerLayer(tabID: presented.tabID, pointers: agentPointers))
      view.sizingOptions = []
      view.safeAreaRegions = []
      view.frame = container.frame
      view.autoresizingMask = [.width, .height]
      // Keep the exit hint above the pointers.
      presented.page.content.addSubview(view, positioned: .above, relativeTo: container)
      pointerView = view
    }

    private func removePointers() {
      pointerView?.removeFromSuperview()
      pointerView = nil
    }
  #endif

  private static func screenFrame(of view: NSView) -> NSRect? {
    view.window.map { $0.convertToScreen(view.convert(view.bounds, to: nil)) }
  }

  private static func display(_ window: NSWindow) -> NSRect {
    window.screen?.visibleFrame ?? window.frame
  }

  private enum ClosingWindow { case page, browser }

  private func returnPage(closing: ClosingWindow? = nil) {
    guard let presented else { return }
    isReturning = true
    #if !SHAAR_APPSTORE
      removePointers()
      pointerContainer = nil
    #endif
    if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
    escapeMonitor = nil
    host.showEscapeHint(false)
    holdingPageWindowForFloatingVideo = nil
    self.presented = nil
    let window = presented.page.window
    let hadKeyboard = window.isKeyWindow
    window.delegate = nil
    ChromiumPageContainerView.returnPage(tabID: presented.tabID)
    onPlacementChanged?()
    if closing != .browser, let browserWindow, browserWindow.isVisible {
      if (hadKeyboard || browserWindow.isKeyWindow) && browserWindow.isOnActiveSpace {
        browserWindow.makeKeyAndOrderFront(nil)
        host.focusPage(presented.tabID)
      } else if pageWindowWasUsedLast {
        inheritKeyboard(browserWindow)
      }
    }
    pageWindowWasUsedLast = false
    if closing != .page { presented.page.close() }
    isReturning = false
    onTransitionEnded?()
    let work = afterReturn
    afterReturn.removeAll()
    for action in work { action() }
  }

  /// Another app is in front. Without this, the floating video gets the keyboard once the page's
  /// window closes, and shows its controls all the time. The browser window keeps its place, behind
  /// the other app or on another Space.
  private func inheritKeyboard(_ browserWindow: NSWindow) {
    // AppKit checks eligibility separately. A hidden or auxiliary window may refuse main.
    if browserWindow.canBecomeKey { browserWindow.makeKey() }
    if browserWindow.canBecomeMain { browserWindow.makeMain() }
  }

  /// The browser window or the page's window goes away without an animation.
  private func endNow(closing: ClosingWindow) {
    let action = state.endNow()
    if action == .returnPage {
      returnPage(closing: closing)
    } else if let action {
      perform(action)
    }
    if state.takeDismissal() { onDismiss?() }
  }

  // MARK: - NSWindowDelegate, for the browser window and the page's window

  private func isPageWindow(_ notification: Notification) -> Bool {
    pageWindow != nil && notification.object as? NSWindow === pageWindow
  }

  /// Command-W, Shift-Command-W and the close button of the page's window end the fullscreen, not
  /// the tab. The browser window asks its pages first.
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard sender === pageWindow else {
      onCloseRequest?()
      return onCloseRequest == nil
    }
    onDismiss?()
    return false
  }

  func windowWillClose(_ notification: Notification) {
    finishVideoRequest(false)
    endNow(closing: isPageWindow(notification) ? .page : .browser)
  }

  func windowDidBecomeKey(_ notification: Notification) { scheduleUpdate() }
  func windowDidResignKey(_ notification: Notification) {
    if isPageWindow(notification) { clearEscape() }
  }
  func windowDidChangeOcclusionState(_ notification: Notification) { scheduleUpdate() }

  /// A question of the browser window needs the user, and the page would cover it.
  func windowWillBeginSheet(_ notification: Notification) {
    if !isPageWindow(notification), presented != nil { onDismiss?() }
  }

  func windowWillEnterFullScreen(_ notification: Notification) {
    if !isPageWindow(notification) { browserIsAnimating = true }
  }

  func windowDidEnterFullScreen(_ notification: Notification) {
    if isPageWindow(notification) {
      state.pageWindowEntered()
      if state.isRequested, pageWindow?.isKeyWindow == true { pageWindowTabID.map(host.focusPage) }
    }
    animationEnded(notification)
  }

  func windowDidFailToEnterFullScreen(_ window: NSWindow) {
    if window === pageWindow { state.pageWindowFailedToEnter(now: now()) }
    animationEnded(in: window)
  }

  func windowWillExitFullScreen(_ notification: Notification) {
    if isPageWindow(notification) {
      state.pageWindowWillExit(now: now())
    } else {
      browserIsAnimating = true
      state.browserWindowWillExit()
    }
    if state.takeDismissal() { onDismiss?() }
  }

  func windowDidExitFullScreen(_ notification: Notification) {
    if isPageWindow(notification) { state.pageWindowExited(now: now()) }
    animationEnded(notification)
  }

  /// The window is still fullscreen. The limit of the exit closes it without the animation.
  func windowDidFailToExitFullScreen(_ window: NSWindow) { animationEnded(in: window) }

  private func animationEnded(_ notification: Notification) {
    animationEnded(in: notification.object as? NSWindow)
  }

  private func animationEnded(in window: NSWindow?) {
    if window === browserWindow { browserIsAnimating = false }
    scheduleUpdate()
    // The return ends the exit of the page's window, because the page still has to move.
    if !transitioning { onTransitionEnded?() }
  }
}
