// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import SwiftUI

  /// What a question does to Shaar and what it asks macOS. Tests replace it, so no window shows up.
  @MainActor struct AgentQuestionApp {
    var isActive: () -> Bool
    var requestAttention: () -> Void
    /// Shows in the Dock how many questions wait.
    var mark: (Int) -> Void
    var present: (NSWindow) -> Void
    var isInFront: (NSWindow) -> Bool
    var cover: (NSWindow) -> AgentQuestionCover?
    /// The part of the screen that windows can use: the screen of the window, or the one with the
    /// keyboard for a window that is not on a screen yet.
    var screen: (NSWindow) -> NSRect?

    static let live = AgentQuestionApp(
      isActive: { NSApplication.shared.isActive },
      requestAttention: { NSApplication.shared.requestUserAttention(.informationalRequest) },
      mark: { NSApplication.shared.dockTile.badgeLabel = $0 > 0 ? String($0) : nil },
      present: { window in
        window.makeKeyAndOrderFront(nil)
        // No button has the keyboard, so a space that was meant for a page presses none.
        window.makeFirstResponder(nil)
      },
      isInFront: { window in
        NSApplication.shared.isActive && window.isKeyWindow
          && window.occlusionState.contains(.visible)
      },
      cover: { AgentQuestionCover.over($0) },
      screen: { ($0.isVisible ? $0.screen : NSScreen.main)?.visibleFrame })
  }

  /// The questions that wait for the user, for the mark in the Dock.
  @MainActor enum AgentWaitingQuestions {
    private static var waiting: Set<ObjectIdentifier> = []

    static func add(_ question: AnyObject, _ mark: (Int) -> Void) {
      guard waiting.insert(ObjectIdentifier(question)).inserted else { return }
      mark(waiting.count)
    }

    static func remove(_ question: AnyObject, _ mark: (Int) -> Void) {
      guard waiting.remove(ObjectIdentifier(question)) != nil else { return }
      mark(waiting.count)
    }
  }

  /// Command-W is a no. It must not reach the menu, which would close a tab.
  final class AgentApprovalPanel: NSWindow {
    var onClose: () -> Void = {}
    /// Whether the question took the keyboard just now, maybe while somebody was typing.
    var isNew: () -> Bool = { false }

    override func sendEvent(_ event: NSEvent) {
      if event.type == .keyDown, isMeantForSomethingElse(event) { return }
      super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      if isMeantForSomethingElse(event) { return true }
      guard event.closesAWindow else { return super.performKeyEquivalent(with: event) }
      onClose()
      return true
    }

    private func isMeantForSomethingElse(_ event: NSEvent) -> Bool {
      (event.closesAWindow || event.cancels) && isNew()
    }
  }

  extension NSEvent {
    /// Caps Lock changes nothing. With a Hebrew keyboard only `characters` has the letter.
    private func isCommand(_ letter: String) -> Bool {
      modifierFlags.intersection([.command, .control, .option, .shift]) == .command
        && [characters, charactersIgnoringModifiers].contains { $0?.lowercased() == letter }
    }

    fileprivate var closesAWindow: Bool { isCommand("w") }
    fileprivate var cancels: Bool { charactersIgnoringModifiers == "\u{1B}" || isCommand(".") }
  }

  /// Shows one question in a window of its own, and closes it with the answer.
  @MainActor
  final class AgentApprovalWindowController: NSObject, NSWindowDelegate {
    static let width: CGFloat = 480
    /// A longer question scrolls.
    static let maxHeight: CGFloat = 720
    static let margin: CGFloat = 16

    let model: AgentApprovalModel
    let window: NSWindow
    private let page: AgentQuestionPage?
    private let app: AgentQuestionApp
    private let now: @Sendable () -> ContinuousClock.Instant
    private let notifications: NotificationCenter
    private var observers: [NSObjectProtocol] = []
    private var isPresented = false
    private var hasKeyboardSince: ContinuousClock.Instant?
    private var isEndInSight = false
    private var wasEndSeen = false
    private var wasPageSeen = false
    private var askedForPage = false
    private var watch: Task<Void, Never>?
    private var contentHeight: CGFloat = 0

    /// - Parameter page: Without it, a question that needs a page can only be answered with no.
    init(
      request: AgentApprovalRequest,
      page: AgentQuestionPage?,
      texts: AgentApprovalTexts = AgentApprovalTexts(),
      app: AgentQuestionApp = .live,
      now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
      notifications: NotificationCenter = .default,
      onDecision: @escaping (AgentApprovalDecision) -> Void
    ) {
      let panel = AgentApprovalPanel(
        contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 400),
        styleMask: [.titled, .closable], backing: .buffered, defer: true)
      model = AgentApprovalModel(request: request, now: now)
      window = panel
      self.page = page
      self.app = app
      self.now = now
      self.notifications = notifications
      super.init()
      model.onDecision = { [weak self] decision in
        self?.close()
        onDecision(decision)
      }
      model.lookAgain = { [weak self] in self?.update() }
      panel.onClose = { [model] in model.deny() }
      panel.isNew = { [weak self] in self?.hasJustTakenTheKeyboard ?? false }
      setUp(texts)
    }

    isolated deinit {
      close()
      model.withdraw()
    }

    private func setUp(_ texts: AgentApprovalTexts) {
      window.title = texts.windowTitle(model.request)
      window.titleVisibility = .hidden
      window.titlebarAppearsTransparent = true
      window.isReleasedWhenClosed = false
      window.isExcludedFromWindowsMenu = true
      window.level = .floating
      // In front of Shaar, but never in front of another app.
      window.hidesOnDeactivate = true
      // It comes to the Space the user is in, also to one in full screen.
      window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
      window.contentView = NSHostingView(
        rootView: AgentApprovalView(
          model: model, texts: texts, onAllow: { [weak self] in self?.allow() },
          onShowPage: { [weak self] in self?.showPage() },
          onHeightChange: { [weak self] in self?.fit(to: $0) },
          onEndInSight: { [weak self] in self?.scrolled(isEndInSight: $0) }
        ))
      window.delegate = self
    }

    // MARK: - Showing

    /// Somebody who works in another app is not interrupted. The icon in the Dock says that a
    /// question waits, and it appears once the user comes to Shaar.
    func show() {
      guard model.decision == nil, observers.isEmpty else { return }
      model.start()
      observe(NSApplication.didBecomeActiveNotification) { $0.present() }
      observe(NSApplication.didChangeScreenParametersNotification) { $0.returnToScreen() }
      AgentWaitingQuestions.add(self, app.mark)
      watch = watchScreen()
      app.isActive() ? present() : app.requestAttention()
    }

    private func observe(
      _ name: Notification.Name,
      _ action: @escaping @MainActor (AgentApprovalWindowController) -> Void
    ) {
      observers.append(
        notifications.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self.map(action) }
        })
    }

    private func present() {
      guard model.decision == nil, !isPresented else { return }
      isPresented = true
      place()
      hasKeyboardSince = now()
      app.present(window)
      update()
    }

    private var hasJustTakenTheKeyboard: Bool {
      hasKeyboardSince.map { now() < $0 + AgentApprovalModel.readingTime } ?? false
    }

    private func close() {
      AgentWaitingQuestions.remove(self, app.mark)
      observers.forEach(notifications.removeObserver)
      observers = []
      watch?.cancel()
      window.delegate = nil
      window.orderOut(nil)
    }

    // MARK: - Place and size

    /// Puts the question into the middle of the screen.
    private func place() {
      guard isPresented, let screen = app.screen(window) else { return }
      window.contentView?.layoutSubtreeIfNeeded()
      fit(to: contentHeight)
      let size = window.frame.size
      window.setFrameOrigin(
        NSPoint(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2))
    }

    /// A screen went away or got smaller.
    private func returnToScreen() {
      guard let screen = app.screen(window), !screen.contains(window.frame) else { return }
      place()
    }

    /// Makes the window as high as its text and leaves the upper edge where it is.
    private func fit(to contentHeight: CGFloat) {
      self.contentHeight = contentHeight
      guard isPresented, contentHeight > 0, let screen = app.screen(window) else { return }
      let content = NSRect(x: 0, y: 0, width: Self.width, height: contentHeight)
      let height = min(
        window.frameRect(forContentRect: content).height, Self.maxHeight,
        screen.height - 2 * Self.margin)
      guard abs(height - window.frame.height) > 0.5 else { return }
      var frame = window.frame
      frame.origin.y = max(frame.maxY - height, screen.minY + Self.margin)
      frame.size.height = height
      window.setFrame(frame, display: true)
    }

    // MARK: - Reading

    /// Looks at the window again. "Allow" depends on what is true now, not on what was announced.
    func update() {
      guard page?.isUnchanged() != false else { return model.endBecausePageChanged() }
      model.update(obstacle)
    }

    private var obstacle: AgentApprovalModel.Obstacle? {
      guard isPresented, app.isInFront(window) else { return .notInFront }
      guard let screen = app.screen(window), screen.contains(window.frame) else {
        return .notInFullView
      }
      if let cover = app.cover(window) { return .covered(cover) }
      return isEndSeen ? pageObstacle : .endNotSeen
    }

    // MARK: - The page

    /// The page has to be seen once while the question is in front, and not under the question. If
    /// it changes after that, the question is void.
    private var pageObstacle: AgentApprovalModel.Obstacle? {
      guard model.request.needsPage, !wasPageSeen else { return nil }
      guard let page, page.window() != nil, page.isOnScreen() else { return .pageNotSeen }
      guard !hides(page) else { return askedForPage ? .pageHidden : .pageNotSeen }
      wasPageSeen = true
      return nil
    }

    private func hides(_ page: AgentQuestionPage) -> Bool {
      page.window()?.frame.intersects(window.frame) == true
    }

    /// Nobody says when the page appears or changes, or when something lies over the question.
    private func watchScreen() -> Task<Void, Never> {
      Task { [weak self] in
        while !Task.isCancelled {
          try? await Task.sleep(for: .milliseconds(200))
          self?.update()
        }
      }
    }

    /// The only thing that selects a tab, scrolls, or moves the window of a page.
    func showPage() {
      update()
      guard model.decision == nil, let page else { return }
      askedForPage = true
      page.show()
      if hides(page) { moveAside(page) }
      update()
    }

    private func moveAside(_ page: AgentQuestionPage) {
      // Nothing can stand beside a window in full screen, and its size belongs to macOS.
      guard let pageWindow = page.window(), !pageWindow.styleMask.contains(.fullScreen),
        let screen = app.screen(pageWindow)
      else { return }
      let frames = AgentQuestionPage.sideBySide(
        question: window.frame, page: pageWindow.frame, in: screen, margin: Self.margin)
      if frames.page != pageWindow.frame { pageWindow.setFrame(frames.page, display: true) }
      window.setFrame(frames.question, display: true)
    }

    /// Somebody who saw three of fifty files did not see the question. Its end has to be in sight
    /// once while the question is in front.
    private var isEndSeen: Bool {
      wasEndSeen = wasEndSeen || isEndInSight
      return wasEndSeen
    }

    private func scrolled(isEndInSight: Bool) {
      self.isEndInSight = isEndInSight
      update()
    }

    private func readAgain() {
      update()
      model.readAgain()
    }

    func windowDidBecomeKey(_ notification: Notification) {
      hasKeyboardSince = now()
      update()
    }
    func windowDidResignKey(_ notification: Notification) { update() }
    func windowDidChangeOcclusionState(_ notification: Notification) { update() }
    func windowDidMove(_ notification: Notification) { readAgain() }
    func windowDidResize(_ notification: Notification) { readAgain() }

    // MARK: - Answers

    func allow() {
      update()
      model.allow()
    }

    /// The question is withdrawn, for example because the program is gone.
    func withdraw() { model.withdraw() }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
      model.deny()
      return false
    }
  }
#endif
