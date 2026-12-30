// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import SwiftUI
import Testing

@testable import ArcusisBrowser

/// The page's own fullscreen window (#4094), with windows that are never ordered in.
@Suite @MainActor
struct HTMLFullscreenWindowControllerTests {
  /// A deferred window that never orders in has no WindowServer number for a key event.
  private final class KeyDown: NSEvent, @unchecked Sendable {
    let target: NSWindow
    let flags: NSEvent.ModifierFlags
    let repeats: Bool
    let code: UInt16

    init(_ target: NSWindow, _ flags: NSEvent.ModifierFlags, _ repeats: Bool, _ code: UInt16) {
      (self.target, self.flags, self.repeats, self.code) = (target, flags, repeats, code)
      super.init()
    }

    required init?(coder: NSCoder) { nil }

    override var window: NSWindow? { target }
    override var type: NSEvent.EventType { .keyDown }
    override var keyCode: UInt16 { code }
    override var modifierFlags: NSEvent.ModifierFlags { flags }
    override var isARepeat: Bool { repeats }
  }

  @MainActor
  private final class Scene {
    let store = BrowserStore()
    let tab: UUID
    let browser = Scene.makeWindow(NSRect(x: 100, y: 100, width: 900, height: 600))
    let own = Scene.makeWindow(.zero)
    let page = NSView()
    let home = ChromiumPageContainerView(frame: NSRect(x: 200, y: 0, width: 700, height: 560))
    var opened = 0
    var closed = 0
    /// Whether the browser window was next for the keyboard when the page's window closed.
    var wasNextAtClose = false
    /// Its own center, because windows of other tests become key too.
    let notifications = NotificationCenter()
    var focused: [UUID] = []
    var keyboardLocked = false
    var sharesSpace = false
    /// Stands still, so a slow machine cannot run into a limit of the controller.
    var time = ContinuousClock.now
    private(set) var controller: HTMLFullscreenWindowController!

    init(
      useLiveClock: Bool = false,
      floatingVideoHoldLimit: Duration = HTMLFullscreenWindowState.returnLimit
    ) throws {
      store.perform(.open(URL(string: "https://video.example")!))
      let tab = try #require(store.session.selectedPage?.tab.id)
      self.tab = tab
      browser.contentView?.addSubview(home)
      home.select(page, tabID: tab, liveTabs: [tab])
      own.key = false
      controller = HTMLFullscreenWindowController(
        host: .init(
          page: { [unowned self] in self.store.htmlFullscreenTabID.map { (self.page, $0) } },
          openWindow: { [unowned self] in
            self.opened += 1
            return .init(window: self.own, content: self.own.contentView!) {
              [unowned self] in
              self.closed += 1
              self.wasNextAtClose = self.browser.isNextKey && self.browser.isNextMain
            }
          },
          hint: { NSView() }, focusPage: { [unowned self] in self.focused.append($0) },
          keyboardLocked: { [unowned self] _ in self.keyboardLocked },
          showEscapeHint: { [weak store] in store?.showsSecondEscapeHint = $0 }),
        displaysShareSpace: { [unowned self] in self.sharesSpace },
        now: useLiveClock ? { .now } : { [unowned self] in self.time },
        notifications: notifications,
        floatingVideoHoldLimit: floatingVideoHoldLimit)
      controller.attach(to: browser)
      store.bindHTMLFullscreen(controller)
    }

    private static func makeWindow(_ frame: NSRect) -> OnScreenWindowDouble {
      let window = OnScreenWindowDouble(
        contentRect: frame, styleMask: [.titled, .resizable, .closable], backing: .buffered,
        defer: true)
      window.isReleasedWhenClosed = false
      window.contentView = NSView(frame: NSRect(origin: .zero, size: frame.size))
      return window
    }

    func enter() async {
      store.receiveHTMLFullscreen(tab, active: true)
      await turn()
    }

    func leave() async {
      store.receiveHTMLFullscreen(tab, active: false)
      await turn()
    }

    #if !SHAAR_APPSTORE
      func enablePointers() -> AgentPointers {
        let defaults = UserDefaults(suiteName: "FullscreenPointers-\(UUID())")!
        let pointers = AgentPointers(defaults: defaults)
        controller.agentPointers = pointers
        return pointers
      }

      var pointerViews: [FullscreenAgentPointerView] {
        own.contentView?.subviews.compactMap { $0 as? FullscreenAgentPointerView } ?? []
      }
    #endif

    func show() async {
      await enter()
      browser.key = false
      own.finishEntry()
      await turn()
    }

    func escape(
      in window: NSWindow? = nil, modifiers: NSEvent.ModifierFlags = [], repeats: Bool = false,
      code: UInt16 = 53
    ) -> Bool {
      controller.takesEscape(KeyDown(window ?? own, modifiers, repeats, code))
    }

    /// The user swipes from the page to another app, or first uses another window of this one.
    func goToAnotherApp(after window: NSWindow? = nil) async throws {
      await enter()
      own.finishEntry()
      await turn()
      try #require(store.htmlFullscreenPresented)
      for used in [own, window].compactMap({ $0 }) {
        notifications.post(name: NSWindow.didBecomeKeyNotification, object: used)
      }
      for window in [own, browser] {
        window.key = false
        window.drawn = false
        window.elsewhere = true
      }
      own.report(NSWindow.didChangeOcclusionStateNotification)
      await turn()
    }

    /// The controller acts on the next turns of the main queue.
    func turn() async { await mainQueueTurns() }

    func take(_ way: WayOut) async {
      switch way {
      case .exit:
        await leave()
        own.finishExit()
      case .limitOfTheExit:
        await leave()
        await pass(.seconds(3))
      case .limitOfTheReturn:
        browser.drawn = false
        await leave()
        own.finishExit()
        await turn()
        await pass(.seconds(3))
      case .closedTab:
        store.closeTab(tab)
        store.syncHTMLFullscreen()
        await turn()
        own.finishExit()
      case .closedPageWindow: own.report(NSWindow.willCloseNotification)
      case .closedBrowserWindow: browser.report(NSWindow.willCloseNotification)
      case .detach: controller.detach()
      }
      await turn()
    }

    func pass(_ time: Duration) async {
      self.time += time
      browser.report(NSWindow.didChangeOcclusionStateNotification)
      await turn()
    }

    func end() {
      controller.detach()
      browser.close()
    }
  }

  #if !SHAAR_APPSTORE
    @Test(arguments: [false, true])
    func agentPointerFollowsThePageAndPassesClicksThrough(sharedSpace: Bool) async throws {
      let scene = try Scene()
      defer { scene.end() }
      scene.sharesSpace = sharedSpace
      let pointers = scene.enablePointers()
      await scene.enter()
      if !sharedSpace { scene.own.finishEntry() }
      await scene.turn()
      let content = try #require(scene.own.contentView)
      let overlay = try #require(scene.pointerViews.first)
      #expect(scene.pointerViews.count == 1)
      #expect(overlay.rootView.tabID == scene.tab)
      #expect(overlay.rootView.pointers === pointers)
      #expect(overlay.frame == scene.page.superview?.frame)
      #expect(content.subviews.first === scene.page.superview)
      #expect(content.subviews.dropFirst().first === overlay)
      #expect(content.subviews.last !== overlay, "The exit hint stays above the pointers")

      scene.own.setContentSize(NSSize(width: 800, height: 600))
      content.layoutSubtreeIfNeeded()
      #expect(overlay.frame == content.bounds)
      #expect(overlay.frame == scene.page.superview?.frame)
      let center = CGPoint(x: content.bounds.midX, y: content.bounds.midY)
      pointers.measure(scene.tab, content.bounds.size)
      pointers.move("one", in: scene.tab, to: center, isClick: true)
      await scene.turn()
      #expect(!overlay.acceptsFirstResponder)
      #expect(overlay.hitTest(center) == nil)
      #expect(content.hitTest(center) === scene.page)
      #expect(!scene.own.ignoresMouseEvents)
    }

    @Test func agentPointerSettingAppliesWhileFullscreen() async throws {
      let scene = try Scene()
      defer { scene.end() }
      let pointers = scene.enablePointers()
      await scene.enter()
      let overlay = try #require(scene.pointerViews.first)
      let size = CGSize(width: 400, height: 300)
      func arrowAlpha() throws -> CGFloat {
        let layer = overlay.rootView.frame(width: size.width, height: size.height)
        let image = try #require(ImageRenderer(content: layer).cgImage)
        return try #require(NSBitmapImageRep(cgImage: image).colorAt(x: 108, y: 60)).alphaComponent
      }
      let other = UUID()
      for tab in [other, scene.tab] {
        pointers.measure(tab, size)
        pointers.move("one", in: tab, to: CGPoint(x: 100, y: 50), isClick: false)
        #expect(try arrowAlpha() == (tab == scene.tab ? 1 : 0))
      }
      pointers.isOn = false
      #expect(try arrowAlpha() == 0)
    }

    @Test(arguments: [false, true])
    func agentPointerLeavesBeforeThePageReturns(switchTabs: Bool) async throws {
      let scene = try Scene()
      defer { scene.end() }
      _ = scene.enablePointers()
      await scene.enter()
      scene.own.finishEntry()
      await scene.turn()
      weak var overlay: FullscreenAgentPointerView?
      overlay = scene.pointerViews.first
      try #require(overlay != nil)
      if switchTabs {
        scene.store.perform(.open(URL(string: "https://second.example")!))
        scene.store.syncHTMLFullscreen()
      } else {
        scene.store.exitHTMLFullscreen()
      }
      #expect(scene.page.window === scene.own)
      #expect(scene.pointerViews.isEmpty)
      #expect(await eventually { overlay == nil })
    }

    @Test func agentPointerReturnsOnceIfThePageCancelsItsExit() async throws {
      let scene = try Scene()
      defer { scene.end() }
      _ = scene.enablePointers()
      await scene.enter()
      scene.own.finishEntry()
      await scene.turn()
      scene.store.exitHTMLFullscreen()
      #expect(scene.pointerViews.isEmpty)
      await scene.enter()
      #expect(scene.opened == 1)
      #expect(scene.pointerViews.count == 1)
      scene.controller.detach()
      #expect(scene.pointerViews.isEmpty)
    }
  #endif

  @Test func lockedEscapePassesOnceThenExitsWithoutTakingFocus() async throws {
    let scene = try Scene()
    defer { scene.end() }
    await scene.show()
    scene.keyboardLocked = true
    let focus = scene.focused
    let order = scene.own.keyOrder
    #expect(!scene.escape())
    #expect(scene.store.showsSecondEscapeHint)
    #expect(!scene.escape(repeats: true))
    #expect(scene.store.isHTMLFullscreen)
    #expect(scene.focused == focus)
    #expect(scene.own.keyOrder == order)
    #expect(scene.escape())
    #expect(!scene.store.showsSecondEscapeHint)
    #expect(!scene.store.isHTMLFullscreen)
    await scene.turn()
    #expect(scene.own.toggles == 2)
    scene.own.finishExit()
    await scene.turn()
    #expect(scene.page.superview === scene.home)
    #expect(scene.closed == 1)
  }

  @Test func onlyPlainEscapeInTheLockedKeyWindowArmsTheHint() async throws {
    let scene = try Scene()
    defer { scene.end() }
    await scene.show()
    #expect(!scene.escape())
    scene.keyboardLocked = true
    #expect(!scene.escape(in: scene.browser))
    #expect(!scene.escape(modifiers: .command))
    #expect(!scene.escape(code: 49))
    #expect(!scene.store.showsSecondEscapeHint)
    #expect(!scene.escape())
    #expect(scene.store.showsSecondEscapeHint)
    scene.own.loseKeyboard()
    #expect(!scene.store.showsSecondEscapeHint)
    #expect(!scene.escape())
    scene.own.key = true
    #expect(!scene.escape())
    #expect(scene.store.showsSecondEscapeHint)
    scene.controller.detach()
    #expect(!scene.store.showsSecondEscapeHint)
    #expect(!scene.escape())
  }

  @Test func videoWaitsForEntryExitAndTheDrawnBrowserOnItsSpace() async throws {
    let scene = try Scene()
    defer { scene.end() }
    await scene.enter()
    var replies: [Bool] = []
    scene.controller.preparePictureInPicture(for: scene.tab) { ready in
      #expect(scene.closed == 1)
      #expect(scene.page.superview === scene.home)
      replies.append(ready)
    }
    #expect(!scene.store.isHTMLFullscreen)
    await scene.turn()
    #expect(scene.own.toggles == 1)
    scene.own.finishEntry()
    await scene.turn()
    #expect(scene.own.toggles == 2)
    scene.browser.elsewhere = true
    scene.own.finishExit()
    await scene.turn()
    #expect(replies.isEmpty)
    scene.browser.elsewhere = false
    scene.browser.drawn = false
    await scene.pass(.milliseconds(300))
    #expect(replies.isEmpty)
    scene.browser.drawn = true
    await scene.pass(.milliseconds(100))
    #expect(replies == [true])
    #expect(scene.closed == 1)
  }

  @Test(arguments: [
    WayOut.closedBrowserWindow, .closedPageWindow, .closedTab, .detach, .limitOfTheExit,
    .limitOfTheReturn,
  ])
  func interruptedVideoRequestAnswersOnce(_ way: WayOut) async throws {
    let scene = try Scene()
    defer { scene.end() }
    await scene.show()
    var replies: [Bool] = []
    scene.controller.preparePictureInPicture(for: scene.tab) { replies.append($0) }
    await scene.take(way)
    scene.controller.cancelPictureInPicture(for: scene.tab)
    #expect(replies == [false])
  }

  @Test func videoDoesNotWaitForOtherTabsOrBlockAfterCancellation() async throws {
    let scene = try Scene()
    defer { scene.end() }
    await scene.show()
    var replies: [Bool] = []
    scene.controller.preparePictureInPicture(for: UUID()) { replies.append($0) }
    #expect(replies == [true])
    #expect(scene.store.isHTMLFullscreen)
    scene.controller.preparePictureInPicture(for: scene.tab) { replies.append($0) }
    scene.controller.preparePictureInPicture(for: scene.tab) { replies.append($0) }
    scene.controller.cancelPictureInPicture(for: UUID())
    #expect(replies == [true, false])
    scene.controller.cancelPictureInPicture(for: scene.tab)
    #expect(replies == [true, false, false])
    await scene.turn()
    scene.own.finishExit()
    await scene.turn()
    #expect(replies == [true, false, false])
    await scene.enter()
    #expect(scene.opened == 2)
  }

  @Test(arguments: [WayOut.exit, .limitOfTheExit, .limitOfTheReturn, .detach])
  func pageInitiatedVideoWaitsAndRecoversItsWindow(_ way: WayOut) async throws {
    let scene = try Scene()
    defer { scene.end() }
    await scene.show()
    let video = OnScreenWindowDouble()
    video.isReleasedWhenClosed = false
    defer { video.close() }
    video.key = false
    video.alphaValue = 0.75
    var presentations = 0
    scene.store.presentFloatingVideo(video, for: scene.tab) { presentations += 1 }
    await scene.turn()
    #expect(video.alphaValue == 0)
    #expect(video.ignoresMouseEvents)
    #expect(presentations == 0)
    await scene.take(way)
    #expect(video.alphaValue == 0.75)
    #expect(!video.ignoresMouseEvents)
    #expect(video.keyOrder == 0)
    #expect(presentations == (way == .detach ? 0 : 1))
  }

  @Test(arguments: [true, false])
  func automaticVideoRechecksDepartureAfterReturn(userCameBack: Bool) async throws {
    let scene = try Scene()
    defer { scene.end() }
    let runtime = PageWindowRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "video", store: scene.store)
    engine.liveTabs.insert(scene.tab)
    engine.windowReport = { [weak scene] window in
      let source = window ?? scene?.browser
      return WindowReport(isKey: source?.isKeyWindow == true, hasNormalWindowInFront: true)
    }
    scene.store.media.update(
      scene.tab,
      state: MediaSessionState(playbackState: .playing, actions: [.pause], hasVideo: true))
    engine.handOffPictureInPicture()
    await scene.show()
    scene.own.key = false
    let order = scene.browser.keyOrder
    engine.handOffPictureInPicture()
    #expect(!scene.store.isHTMLFullscreen)
    await scene.turn()
    #expect(runtime.floated.isEmpty)
    scene.browser.key = userCameBack
    scene.own.finishExit()
    await scene.turn()
    #expect(scene.closed == 1)
    #expect(runtime.floated == (userCameBack ? [] : [scene.tab.uuidString]))
    if !userCameBack { #expect(scene.browser.keyOrder == order) }
  }

  @Test(arguments: [false, true])
  func pageInitiatedVideoPresentsImmediatelyOncePageWindowLeavesActiveSpace(hadPending: Bool)
    async throws
  {
    let scene = try Scene()
    defer { scene.end() }
    await scene.show()
    var staleReplies: [Bool] = []
    if hadPending {
      scene.controller.preparePictureInPicture(for: scene.tab) { staleReplies.append($0) }
    } else {
      #expect(scene.store.isHTMLFullscreen)
    }
    scene.controller.dismissForFloatingVideo(for: UUID())
    #expect(staleReplies.isEmpty)
    scene.own.elsewhere = true
    let video = OnScreenWindowDouble()
    video.isReleasedWhenClosed = false
    defer { video.close() }
    video.key = false
    video.alphaValue = 0.75
    var presentations = 0
    var fullscreenDuringPresentation = false
    scene.store.presentFloatingVideo(video, for: scene.tab) {
      presentations += 1
      fullscreenDuringPresentation = scene.store.isHTMLFullscreen
    }
    #expect(staleReplies == (hadPending ? [false] : []))
    #expect(fullscreenDuringPresentation == !hadPending)
    #expect(video.alphaValue == 0.75)
    #expect(!video.ignoresMouseEvents)
    #expect(presentations == 1)
    #expect(!scene.store.isHTMLFullscreen)
    await scene.turn()
    #expect(scene.page.superview === scene.home)
    #expect(scene.closed == 1)
    #expect(scene.store.pageWindowTabID == nil)
    #expect(scene.own.toggles == 1)
  }

  @Test(arguments: [(false, true), (false, false), (true, true), (true, false)])
  func automaticVideoStartsImmediatelyAndDismissesAfterReplyOncePageWindowLeavesActiveSpace(
    hadPending: Bool, requested: Bool
  ) async throws {
    let scene = try Scene()
    defer { scene.end() }
    let runtime = PageWindowRuntime()
    runtime.deferPictureInPictureReply = true
    runtime.tabWindowIDs[scene.tab.uuidString] = "video-flicker"
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "video-off-space",
      store: scene.store)
    engine.liveTabs.insert(scene.tab)
    engine.windowReport = { [weak scene] window in
      let source = window ?? scene?.browser
      return WindowReport(isKey: source?.isKeyWindow == true, hasNormalWindowInFront: true)
    }
    scene.store.media.update(
      scene.tab,
      state: MediaSessionState(playbackState: .playing, actions: [.pause], hasVideo: true))
    engine.handOffPictureInPicture()
    await scene.show()
    var staleReplies: [Bool] = []
    if hadPending {
      scene.controller.preparePictureInPicture(for: scene.tab) { staleReplies.append($0) }
    } else {
      #expect(scene.store.isHTMLFullscreen)
    }
    scene.own.elsewhere = true
    scene.browser.elsewhere = true
    scene.own.key = false
    scene.browser.key = false
    engine.handOffPictureInPicture()
    #expect(staleReplies == (hadPending ? [false] : []))
    #expect(runtime.floated == [scene.tab.uuidString])
    #expect(runtime.pictureInPictureReplies.count == 1)
    // Fullscreen stays open until the PiP request replies, so the floating window opens before Space teardown.
    #expect(scene.store.isHTMLFullscreen == !hadPending)
    runtime.pictureInPictureReplies[0](requested)
    #expect(!scene.store.isHTMLFullscreen)
    await scene.turn()
    #expect(scene.page.superview === scene.home)
    #expect(scene.closed == 1)
    #expect(scene.store.pageWindowTabID == nil)
    #expect(scene.own.toggles == 1)
  }

  @Test(arguments: [(false, true), (false, false), (true, true), (true, false)])
  func automaticVideoSurvivesHiddenVisibleHiddenSpaceFlicker(
    alreadyLeaving: Bool, requested: Bool
  ) async throws {
    let scene = try Scene()
    defer { scene.end() }
    let runtime = PageWindowRuntime()
    runtime.deferPictureInPictureReply = true
    runtime.tabWindowIDs[scene.tab.uuidString] = "video-flicker"
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "video-flicker",
      store: scene.store)
    engine.liveTabs.insert(scene.tab)
    engine.windowReport = { [weak scene] window in
      let source = window ?? scene?.browser
      return WindowReport(
        isKey: source?.isKeyWindow == true,
        isDrawn: source?.occlusionState.contains(.visible) == true,
        isOnActiveSpace: source?.isOnActiveSpace == true,
        hasNormalWindowInFront: true)
    }
    scene.store.media.update(
      scene.tab,
      state: MediaSessionState(playbackState: .playing, actions: [.pause], hasVideo: true))
    engine.handOffPictureInPicture()
    await scene.show()

    // 1. hidden: page window briefly still reports isOnActiveSpace == true, taking the deferred path.
    scene.own.key = false
    engine.handOffPictureInPicture()
    #expect(runtime.floated.isEmpty)

    // 2. visible: transient visibility flicker back to visible while still onActiveSpace.
    scene.own.key = true
    engine.handOffPictureInPicture()
    #expect(engine.autoPictureInPicture.visiblePages == [scene.tab])
    if alreadyLeaving {
      await scene.turn()
      #expect(scene.own.toggles == 2)
      #expect(scene.store.isFullscreenTransitioning)
    }

    // 3. hidden: page window and browser window are both off the active Space (destination Space).
    scene.own.key = false
    scene.own.drawn = false
    scene.own.elsewhere = true
    scene.browser.key = false
    scene.browser.drawn = false
    scene.browser.elsewhere = true
    scene.own.report(NSWindow.didChangeOcclusionStateNotification)
    engine.handOffPictureInPicture()
    await scene.turn()

    if alreadyLeaving {
      // Exit animation is already in flight: must not close pageWindow mid-animation.
      #expect(scene.closed == 0)
      #expect(runtime.floated.isEmpty)
      scene.own.finishExit()
      await scene.turn()
      #expect(scene.closed == 0)
      await scene.pass(HTMLFullscreenWindowState.returnLimit)
      await scene.turn()
      #expect(runtime.floated == [scene.tab.uuidString])
      #expect(runtime.pictureInPictureReplies.count == 1)
      #expect(engine.autoPictureInPicture.visiblePages.isEmpty)
      #expect(scene.page.superview === scene.home)
      #expect(scene.closed == 1)
      #expect(scene.store.pageWindowTabID == nil)
      runtime.pictureInPictureReplies[0](requested)
      if requested {
        engine.receivePictureInPicture(scene.tab.uuidString, active: true)
        #expect(engine.autoPictureInPicture.openPages.contains(scene.tab))
        #expect(runtime.exitedPictureInPicture.isEmpty)
      }
      return
    }

    #expect(runtime.floated == [scene.tab.uuidString])
    #expect(runtime.pictureInPictureReplies.count == 1)
    #expect(engine.autoPictureInPicture.visiblePages.isEmpty)
    // Page window must remain open across turns until PiP replies so Space teardown does not race it.
    scene.own.report(NSWindow.didChangeOcclusionStateNotification)
    await scene.turn()
    #expect(scene.closed == 0)
    #expect(scene.store.pageWindowTabID == scene.tab)

    runtime.pictureInPictureReplies[0](requested)
    if requested {
      engine.receivePictureInPicture(scene.tab.uuidString, active: true)
      #expect(engine.autoPictureInPicture.openPages.contains(scene.tab))
      #expect(runtime.exitedPictureInPicture.isEmpty)
    }
    await scene.turn()
    #expect(scene.page.superview === scene.home)
    #expect(scene.closed == 1)
    #expect(scene.store.pageWindowTabID == nil)
  }

  @Test(arguments: [false, true])
  func automaticVideoHoldDismissesAtLimitWhenReplyNeverArrives(viaDeferredHandoff: Bool)
    async throws
  {
    let scene = try Scene()
    defer { scene.end() }
    let runtime = PageWindowRuntime()
    runtime.deferPictureInPictureReply = true
    runtime.tabWindowIDs[scene.tab.uuidString] = "video-no-reply"
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "video-no-reply",
      store: scene.store)
    engine.liveTabs.insert(scene.tab)
    engine.windowReport = { [weak scene] window in
      let source = window ?? scene?.browser
      return WindowReport(
        isKey: source?.isKeyWindow == true,
        isDrawn: source?.occlusionState.contains(.visible) == true,
        isOnActiveSpace: source?.isOnActiveSpace == true,
        hasNormalWindowInFront: true)
    }
    scene.store.media.update(
      scene.tab,
      state: MediaSessionState(playbackState: .playing, actions: [.pause], hasVideo: true))
    engine.handOffPictureInPicture()
    await scene.show()

    if viaDeferredHandoff {
      scene.own.key = false
      engine.handOffPictureInPicture()
      #expect(runtime.floated.isEmpty)
    }

    scene.own.key = false
    scene.own.drawn = false
    scene.own.elsewhere = true
    scene.browser.key = false
    scene.browser.drawn = false
    scene.browser.elsewhere = true
    if viaDeferredHandoff {
      scene.own.report(NSWindow.didChangeOcclusionStateNotification)
    }
    engine.handOffPictureInPicture()
    await scene.turn()

    #expect(runtime.floated == [scene.tab.uuidString])
    #expect(runtime.pictureInPictureReplies.count == 1)
    #expect(scene.controller.isHoldingPageWindowForFloatingVideo(for: scene.tab))
    #expect(scene.closed == 0)

    await scene.pass(HTMLFullscreenWindowState.returnLimit - .milliseconds(1))
    #expect(scene.controller.isHoldingPageWindowForFloatingVideo(for: scene.tab))
    #expect(scene.closed == 0)
    #expect(scene.store.pageWindowTabID == scene.tab)

    await scene.pass(.milliseconds(1))
    await scene.turn()
    #expect(!scene.controller.isHoldingPageWindowForFloatingVideo(for: scene.tab))
    #expect(!scene.store.isHTMLFullscreen)
    #expect(scene.page.superview === scene.home)
    #expect(scene.closed == 1)
    #expect(scene.store.pageWindowTabID == nil)

    scene.own.fullscreen = false
    scene.own.elsewhere = false
    scene.own.drawn = true
    scene.browser.elsewhere = false
    scene.browser.drawn = true
    scene.browser.key = true
    await scene.enter()
    #expect(scene.opened == 2)
  }

  @Test func automaticVideoHoldRecheckFiresWithoutNotificationsWhenReplyNeverArrives()
    async throws
  {
    let scene = try Scene(useLiveClock: true, floatingVideoHoldLimit: .milliseconds(25))
    defer { scene.end() }
    let runtime = PageWindowRuntime()
    runtime.deferPictureInPictureReply = true
    runtime.tabWindowIDs[scene.tab.uuidString] = "video-timeout"
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "video-timeout",
      store: scene.store)
    engine.liveTabs.insert(scene.tab)
    engine.windowReport = { [weak scene] window in
      let source = window ?? scene?.browser
      return WindowReport(isKey: source?.isKeyWindow == true, hasNormalWindowInFront: true)
    }
    scene.store.media.update(
      scene.tab,
      state: MediaSessionState(playbackState: .playing, actions: [.pause], hasVideo: true))
    engine.handOffPictureInPicture()
    await scene.show()

    scene.own.elsewhere = true
    scene.browser.elsewhere = true
    scene.own.key = false
    scene.browser.key = false
    engine.handOffPictureInPicture()
    #expect(runtime.floated == [scene.tab.uuidString])
    #expect(scene.controller.isHoldingPageWindowForFloatingVideo(for: scene.tab))
    #expect(scene.closed == 0)

    #expect(
      await eventually {
        !scene.controller.isHoldingPageWindowForFloatingVideo(for: scene.tab)
          && scene.closed == 1
          && scene.page.superview === scene.home
          && scene.store.pageWindowTabID == nil
      })
  }

  @Test func pageInitiatedVideoPresentsBeforeCloseAfterSpaceFlickerBeforeLeaving() async throws {
    let scene = try Scene()
    defer { scene.end() }
    await scene.show()
    let video = OnScreenWindowDouble()
    video.isReleasedWhenClosed = false
    defer { video.close() }
    video.key = false
    video.alphaValue = 0.75
    var presentations = 0
    var pageWindowOpenDuringPresentation = false
    scene.store.presentFloatingVideo(video, for: scene.tab) {
      presentations += 1
      pageWindowOpenDuringPresentation =
        scene.closed == 0 && scene.store.pageWindowTabID == scene.tab
    }
    #expect(presentations == 0)
    #expect(video.alphaValue == 0)
    #expect(video.ignoresMouseEvents)

    scene.own.elsewhere = true
    scene.own.drawn = false
    scene.browser.elsewhere = true
    scene.browser.drawn = false
    scene.own.report(NSWindow.didChangeOcclusionStateNotification)
    await scene.turn()

    #expect(presentations == 1)
    #expect(pageWindowOpenDuringPresentation)
    #expect(video.alphaValue == 0.75)
    #expect(!video.ignoresMouseEvents)
    await scene.turn()
    #expect(scene.page.superview === scene.home)
    #expect(scene.closed == 1)
    #expect(scene.store.pageWindowTabID == nil)
  }

  @Test func pageInitiatedVideoWaitsForExitAndReturnsKeyboardAcrossMidExitOffSpace() async throws {
    let scene = try Scene()
    defer { scene.end() }
    await scene.show()
    let video = OnScreenWindowDouble()
    video.isReleasedWhenClosed = false
    defer { video.close() }
    video.key = false
    video.alphaValue = 0.75
    var presentations = 0
    scene.store.presentFloatingVideo(video, for: scene.tab) { presentations += 1 }
    await scene.turn()
    #expect(scene.own.toggles == 2)
    #expect(presentations == 0)

    // Mid-exit-animation, macOS transiently reports both windows off the active Space.
    scene.own.elsewhere = true
    scene.own.drawn = false
    scene.browser.elsewhere = true
    scene.browser.drawn = false
    scene.own.report(NSWindow.didChangeOcclusionStateNotification)
    await scene.turn()
    #expect(scene.closed == 0)
    #expect(presentations == 0)
    #expect(video.alphaValue == 0)

    scene.own.finishExit()
    await scene.turn()
    #expect(scene.closed == 0)
    #expect(presentations == 0)

    let orderBefore = scene.browser.keyOrder
    let focusBefore = scene.focused.count
    scene.browser.elsewhere = false
    scene.browser.drawn = true
    scene.browser.report(NSWindow.didChangeOcclusionStateNotification)
    await scene.turn()
    #expect(scene.page.superview === scene.home)
    #expect(scene.closed == 1)
    #expect(scene.store.pageWindowTabID == nil)
    #expect(scene.browser.keyOrder > orderBefore)
    #expect(scene.focused.count == focusBefore + 1)
    #expect(scene.focused.last == scene.tab)
    #expect(presentations == 1)
    #expect(video.alphaValue == 0.75)
    #expect(!video.ignoresMouseEvents)
  }

  @Test func normalExitDoesNotCloseMidAnimationOrDropFocusWhenBothWindowsBrieflyOffSpace()
    async throws
  {
    let scene = try Scene()
    defer { scene.end() }
    await scene.show()
    await scene.leave()
    #expect(scene.own.toggles == 2)

    // Mid-exit-animation (Escape / Split View / two windows), both windows report off-Space.
    scene.own.elsewhere = true
    scene.own.drawn = false
    scene.browser.elsewhere = true
    scene.browser.drawn = false
    scene.own.report(NSWindow.didChangeOcclusionStateNotification)
    await scene.turn()
    #expect(scene.closed == 0)
    #expect(scene.store.isFullscreenTransitioning)
    #expect(scene.page.window === scene.own)

    scene.own.finishExit()
    await scene.turn()
    #expect(scene.closed == 0)
    #expect(scene.store.isFullscreenTransitioning)

    let orderBefore = scene.browser.keyOrder
    let focusBefore = scene.focused.count
    scene.browser.elsewhere = false
    scene.browser.drawn = true
    scene.browser.report(NSWindow.didChangeOcclusionStateNotification)
    await scene.turn()
    #expect(scene.page.superview === scene.home)
    #expect(scene.closed == 1)
    #expect(scene.store.pageWindowTabID == nil)
    #expect(!scene.store.isFullscreenTransitioning)
    #expect(scene.browser.keyOrder > orderBefore)
    #expect(scene.focused.count == focusBefore + 1)
    #expect(scene.focused.last == scene.tab)
  }

  @Test func pageMovesToItsWindowAndTheBrowserWindowStays() async throws {
    let scene = try Scene()
    defer { scene.end() }
    let frame = scene.browser.frame
    let place = scene.browser.convertToScreen(scene.home.convert(scene.home.bounds, to: nil))
    await scene.enter()
    #expect(scene.page.window === scene.own)
    #expect(scene.own.frame == place)
    #expect(scene.own.toggles == 1)
    #expect(scene.browser.toggles == 0)
    #expect(scene.browser.frame == frame)
    #expect(scene.store.pageWindowTabID == scene.tab)
    #expect(!scene.store.htmlFullscreenFillsWindow)
    #expect(scene.store.isFullscreenTransitioning)
    #expect(!scene.store.htmlFullscreenPresented)

    scene.own.finishEntry()
    await scene.turn()
    #expect(scene.store.htmlFullscreenPresented)
    #expect(!scene.store.isFullscreenTransitioning)
    #expect(scene.store.fullscreenPageWindow === scene.own)
    #expect(scene.focused.last == scene.tab)
  }

  @Test func pageReturnsAfterTheAnimation() async throws {
    let scene = try Scene()
    defer { scene.end() }
    var transitions = 0
    let ended = scene.controller.onTransitionEnded
    scene.controller.onTransitionEnded = {
      transitions += 1
      ended?()
    }
    await scene.enter()
    scene.own.finishEntry()
    await scene.turn()
    #expect(transitions == 1)

    scene.browser.drawn = false
    await scene.leave()
    #expect(scene.own.toggles == 2)
    #expect(scene.page.window === scene.own)
    scene.own.finishExit()
    await scene.turn()
    // The browser window is not drawn yet, so the video would stop there.
    #expect(scene.page.window === scene.own)
    #expect(scene.store.isFullscreenTransitioning)

    scene.browser.drawn = true
    scene.browser.report(NSWindow.didChangeOcclusionStateNotification)
    await scene.turn()
    #expect(scene.page.superview === scene.home)
    #expect(scene.store.pageWindowTabID == nil)
    #expect(scene.closed == 1)
    #expect(transitions == 2)
    #expect(!scene.store.isFullscreenTransitioning)
    #expect(scene.opened == 1)
  }

  /// The user swiped to another app. macOS would give the keyboard of the closed window to the
  /// floating video, which then shows its controls all the time.
  @Test func pageThatReturnsBehindAnotherAppLeavesTheKeyboardToItsBrowserWindow() async throws {
    let scene = try Scene()
    defer { scene.end() }
    try await scene.goToAnotherApp()
    let order = scene.browser.keyOrder
    await scene.leave()
    #expect(scene.closed == 1)
    #expect(scene.wasNextAtClose)
    // It must not come in front of the other app.
    #expect(scene.browser.keyOrder == order)
  }

  @Test(arguments: [true, false])
  func keyboardInheritanceChecksWindowEligibility(acceptsKey: Bool) async throws {
    let scene = try Scene()
    defer { scene.end() }
    try await scene.goToAnotherApp()
    scene.browser.acceptsKey = acceptsKey
    scene.browser.acceptsMain = false
    await scene.leave()
    #expect(scene.closed == 1)
    #expect(scene.browser.isNextKey == acceptsKey)
    #expect(!scene.browser.isNextMain)
  }

  @Test(arguments: [WayOut.closedBrowserWindow, .detach])
  func closingBrowserNeverInheritsKeyboard(_ way: WayOut) async throws {
    let scene = try Scene()
    defer { scene.end() }
    try await scene.goToAnotherApp()
    await scene.take(way)
    #expect(scene.page.superview === scene.home)
    #expect(scene.closed == 1)
    #expect(!scene.browser.isNextKey)
    #expect(!scene.browser.isNextMain)
  }

  @Test func anotherWindowThatWasUsedLastStaysNext() async throws {
    let scene = try Scene()
    defer { scene.end() }
    try await scene.goToAnotherApp(after: NSWindow())
    await scene.leave()
    #expect(scene.closed == 1)
    #expect(!scene.browser.isNextKey)
    #expect(!scene.browser.isNextMain)
  }

  @Test func fullscreenThatMacOSIgnoresEndsAtTheLimit() async throws {
    let scene = try Scene()
    defer { scene.end() }
    await scene.enter()
    #expect(scene.page.window === scene.own)
    scene.time += .seconds(3)
    scene.browser.report(NSWindow.didChangeOcclusionStateNotification)
    await scene.turn()
    #expect(scene.page.superview === scene.home)
    #expect(scene.closed == 1)
    #expect(!scene.store.isHTMLFullscreen)
  }

  @Test func fullscreenBrowserWindowKeepsThePage() async throws {
    let scene = try Scene()
    defer { scene.end() }
    scene.browser.fullscreen = true
    await scene.enter()
    #expect(scene.opened == 0)
    #expect(scene.page.superview === scene.home)
    #expect(scene.store.htmlFullscreenFillsWindow)
    #expect(scene.store.htmlFullscreenPresented)
    await scene.leave()
    #expect(!scene.store.htmlFullscreenFillsWindow)
    #expect(scene.browser.toggles == 0)
  }

  @Test func sharedSpaceNeedsNoNativeFullscreen() async throws {
    let scene = try Scene()
    defer { scene.end() }
    scene.sharesSpace = true
    await scene.enter()
    #expect(scene.page.window === scene.own)
    #expect(scene.own.toggles == 0)
    #expect(scene.store.htmlFullscreenPresented)
    await scene.leave()
    #expect(scene.page.superview === scene.home)
    #expect(scene.closed == 1)
  }

  @Test func closeButtonEndsTheFullscreenAndKeepsTheTab() async throws {
    let scene = try Scene()
    defer { scene.end() }
    await scene.enter()
    scene.own.finishEntry()
    #expect(!scene.controller.windowShouldClose(scene.own))
    #expect(!scene.store.isHTMLFullscreen)
    #expect(scene.store.session.selectedPage?.tab.id == scene.tab)
    #expect(scene.controller.windowShouldClose(scene.browser))
    var requests = 0
    scene.controller.onCloseRequest = { requests += 1 }
    #expect(!scene.controller.windowShouldClose(scene.browser))
    #expect(requests == 1)
  }

  @Test func greenButtonEndsThePagesFullscreen() async throws {
    let scene = try Scene()
    defer { scene.end() }
    await scene.enter()
    scene.own.finishEntry()
    await scene.turn()
    scene.own.finishExit()
    #expect(!scene.store.isHTMLFullscreen)
    await scene.turn()
    #expect(scene.page.superview === scene.home)
    // The exit came from macOS, so the app must not ask for a second one.
    #expect(scene.own.toggles == 1)
  }

  @Test func questionInTheBrowserWindowEndsTheFullscreen() async throws {
    let scene = try Scene()
    defer { scene.end() }
    await scene.enter()
    scene.own.finishEntry()
    scene.browser.report(NSWindow.willBeginSheetNotification)
    #expect(!scene.store.isHTMLFullscreen)
  }

  @Test func closingTheBrowserWindowReturnsThePageFirst() async throws {
    let scene = try Scene()
    await scene.enter()
    scene.own.finishEntry()
    scene.browser.report(NSWindow.willCloseNotification)
    #expect(scene.page.superview === scene.home)
    #expect(scene.closed == 1)
    #expect(!scene.store.isHTMLFullscreen)
    scene.end()
    #expect(scene.closed == 1)
  }

  @Test func windowClosedByTheEngineReturnsThePageOnce() async throws {
    let scene = try Scene()
    defer { scene.end() }
    await scene.enter()
    scene.own.finishEntry()
    scene.own.report(NSWindow.willCloseNotification)
    #expect(scene.page.superview === scene.home)
    #expect(scene.closed == 0)
    #expect(!scene.store.isHTMLFullscreen)
  }

  @Test func anotherTabTakesTheFullscreenAway() async throws {
    let scene = try Scene()
    defer { scene.end() }
    await scene.enter()
    scene.own.finishEntry()
    await scene.turn()
    scene.own.elsewhere = true
    scene.store.perform(.open(URL(string: "https://second.example")!))
    scene.store.syncHTMLFullscreen()
    await scene.turn()
    // The fullscreen Space is not in front, so its animation would pull the user back.
    #expect(scene.own.toggles == 1)
    #expect(scene.closed == 1)
    #expect(scene.store.pageWindowTabID == nil)
  }

  @Test func backgroundWindowWaitsForTheKeyboard() async throws {
    let scene = try Scene()
    defer { scene.end() }
    scene.browser.key = false
    await scene.enter()
    #expect(scene.opened == 0)
    scene.browser.key = true
    scene.browser.report(NSWindow.didBecomeKeyNotification)
    await scene.turn()
    #expect(scene.opened == 1)
  }

  @Test func workWaitsUntilThePageIsBack() async throws {
    let scene = try Scene()
    defer { scene.end() }
    scene.sharesSpace = true
    var runs = 0
    scene.controller.whenPageIsBack { runs += 1 }
    #expect(runs == 1)
    await scene.enter()
    scene.controller.whenPageIsBack { runs += 1 }
    #expect(runs == 1)
    await scene.leave()
    #expect(runs == 2)
  }

  enum WayOut: CaseIterable {
    case exit, limitOfTheExit, limitOfTheReturn, closedTab
    case closedPageWindow, closedBrowserWindow, detach
  }

  /// Work that stays behind would refuse the page its fullscreen for good.
  @Test(arguments: WayOut.allCases)
  func pageMayEnterAgainAfterEveryWayOut(_ way: WayOut) async throws {
    let scene = try Scene()
    defer { scene.end() }
    await scene.enter()
    scene.own.finishEntry()
    await scene.turn()
    var runs = 0
    var refusals = 0
    scene.controller.whenPageIsBack { runs += 1 }
    scene.controller.onDismiss = { refusals += 1 }
    scene.controller.request(true)
    #expect(refusals == 1)

    await scene.take(way)
    #expect(scene.page.window !== scene.own)
    #expect(scene.controller.pageWindow == nil)
    #expect(runs == (way == .detach ? 0 : 1))

    refusals = 0
    scene.controller.onDismiss = { refusals += 1 }
    scene.controller.request(true)
    #expect(refusals == 0)
  }
}
