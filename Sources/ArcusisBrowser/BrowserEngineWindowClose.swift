// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ChromiumBridge

/// A window that closes ends its pages first, as closing their tabs does, so each one can ask whether
/// to leave. Chromium shows no such question once it counts the window as closing.
struct WindowClose {
  /// Closes the empty window. False when the engine refuses.
  var close: (() -> Bool)?
  /// The page that was in front, which the closed window shows when it is opened again.
  var front: UUID?
  /// Keep the key Mini window in place while its single page checks for unsaved changes.
  var keepsFocus = false
  /// The pages in front have ended, or hang, so it is the turn of the others.
  var isPastFront = false
  /// Pages that were told to end. One can answer late, after another page kept the window.
  var leaving: Set<UUID> = []
  /// Pages that need not be told again. A page that Chromium kept without a word does need it.
  var told: Set<UUID> = []
  /// Pop each background page once, skipping tabs that closed in the meantime.
  var pending: [UUID] = []
  /// Pages that asked. Chromium keeps a page without a word when eight others ask already.
  var asked: Set<UUID> = []
  /// Pages that ended. Their tabs stay in the session, and open again when the window stays.
  var ended: Set<UUID> = []
  /// Those of them whose state the app still keeps. It is forgotten for all at once, because each
  /// time the sidebar is built again.
  var toForget: Set<UUID> = []
  /// A page asked since the last look, so its answer can still be on the way.
  var hasJustAsked = false
  /// The next page is told in the next turn of the main thread.
  var continuationID: UUID?
  /// Chromium reads the current visibility when the order notification arrives.
  var notifyRemoval: (() -> Void)?
  /// AppKit can report isVisible == false before WindowServer removes the window.
  var stillOnScreen: @MainActor (Int) async -> Bool = { await WindowClose.onScreen($0) }

  @concurrent private static func onScreen(_ number: Int) async -> Bool {
    guard let id = CGWindowID(exactly: number), id != kCGNullWindowID,
      let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]]
    else { return false }
    return windows.contains {
      ($0[kCGWindowNumber as String] as? CGWindowID) == id
        && ($0[kCGWindowIsOnscreen as String] as? Bool) == true
    }
  }

  var silence: Task<Void, Never>?
  var confirmation: NSAlert?
  var ask: @MainActor (NSAlert, NSWindow, @escaping (NSApplication.ModalResponse) -> Void) -> Void =
    {
      $0.beginSheetModal(for: $1, completionHandler: $2)
    }
}

/// The pages of one window, and how to end one of them.
@MainActor
protocol PagesOfAWindow: AnyObject {
  var windowClose: WindowClose { get set }
  var windowClosePatience: Duration { get }
  var store: BrowserStore? { get }
  var runtime: ARCChromiumRuntime { get }
  var liveTabs: Set<UUID> { get }
  var isClosed: Bool { get }
  var hostWindow: NSWindow? { get }
  func endPage(_ id: UUID)
  /// Forgets what the engine said about a page that is gone.
  func forgetPage(_ id: UUID)
  /// Takes the closing window off the screen. False when it stays there, or is off it already.
  func leaveScreen() -> Bool
  var hasLeftScreen: Bool { get }
  func returnToScreen()
  /// The same, for a question. False when the question has to wait.
  func returnToAsk(_ id: UUID) -> Bool
  func showWaitingQuestion()
  /// A quit stops everything else that would show the selected page.
  func showPageDuringQuit(_ id: UUID)
  func scheduleReconcileAfterEngineCallback()
  func showHiddenQuestion(in tab: UUID)
  var agentIsAskedToLeave: Bool { get }
  /// Pages that leave while their window stays, see `PageLeaves`.
  func isLeaving(_ id: UUID) -> Bool
  func showLeavingPage(_ id: UUID)
  func finishLeave(_ id: UUID, _ result: PageLeaveResult)
  func giveUpLeaves()
}

extension BrowserEngine: PagesOfAWindow {
  var hostWindow: NSWindow? { runtime.window(forID: windowID) }

  func showPageDuringQuit(_ id: UUID) {
    runtime.activateTabID(id.uuidString)
    restorePagesAfterActivation(of: id)
  }
}

extension PagesOfAWindow {
  /// Closes the window when no page wants to stay. The pages in front are asked before any other ends.
  func closeWindow(keepingFocus: Bool = false, _ close: @escaping () -> Bool) {
    guard windowClose.confirmation == nil else { return }
    guard windowClose.close == nil else {
      // The red button of a window behind does not give it the keyboard, but the user is there now.
      showWaitingQuestion()
      if store?.leaveQuestions.isEmpty != false { goOnInNextTurn() }
      return
    }
    windowClose.close = close
    // Even the first close can synchronously tear down a renderer. Order the
    // window out before entering Chromium, then return to the event loop.
    windowClose.keepsFocus = keepingFocus
    let hidden = !keepingFocus && !runtime.isQuitting && !isClosed && leaveScreen()
    // An order-out observer can synchronously cancel this close.
    guard windowClose.close != nil else { return }
    windowClose.front = store?.session.selectedPage?.tab.id
    if hidden {
      continueAfterRemoval()
    } else {
      endNextPages()
    }
  }

  /// Whether the page may ask. After one Stay the others do not ask any more.
  func mayAsk(_ request: JavaScriptDialogRequest) -> Bool {
    if request.kind == .beforeUnload {
      windowClose.hasJustAsked = true
      if windowClose.confirmation != nil {
        withdrawConfirmation()
        waitForPages()
      }
    }
    guard request.kind == .beforeUnload, windowClose.leaving.contains(request.tabID),
      !runtime.isQuitting
    else { return true }
    if windowClose.close != nil {
      windowClose.asked.insert(request.tabID)
      return true
    }
    windowClose.leaving.remove(request.tabID)
    return false
  }

  /// The question names only the site, so its page comes to the front. False when it has to wait.
  func mayShowLeaveQuestion(_ id: UUID) -> Bool {
    guard windowClose.close != nil || runtime.isQuitting else {
      if isLeaving(id) { showLeavingPage(id) }
      return true
    }
    windowClose.front = windowClose.front ?? store?.session.selectedPage?.tab.id
    store?.selectPage(id)
    if runtime.isQuitting { showPageDuringQuit(id) }
    return returnToAsk(id)
  }

  /// The window opens again, or the app starts again, with the page that was in front.
  func showPageFromBeforeClosing() {
    if let front = windowClose.front { store?.selectPage(front) }
  }

  /// Notes that a page ended. True when its window closes, so the session has to keep the tab. A tab
  /// that the user closed by itself meanwhile is not kept.
  func endedWithWindow(_ id: UUID) -> Bool {
    let endedWithWindow = windowClose.leaving.remove(id) != nil
    guard windowClose.close != nil else {
      if endedWithWindow {
        scheduleReconcileAfterEngineCallback()
        // With many pages, one can end long after the user chose Stay.
        if !windowClose.leaving.isEmpty { waitForPages() }
      }
      return endedWithWindow
    }
    withdrawConfirmation()
    if endedWithWindow {
      windowClose.ended.insert(id)
      windowClose.toForget.insert(id)
    }
    let hadAsked = windowClose.asked.remove(id) != nil
    let allHaveAnswered = hadAsked && windowClose.asked.isEmpty
    if allHaveAnswered {
      // Retry only outstanding requests. Chromium may silently defer a ninth dialog.
      windowClose.told.subtract(windowClose.leaving)
      windowClose.pending.append(contentsOf: windowClose.leaving)
    }
    if windowClose.leaving.isEmpty || allHaveAnswered { goOnInNextTurn() }
    waitForPages()
    return endedWithWindow
  }

  /// A page whose process ended cannot answer any more.
  func crashedWithWindow(_ id: UUID) -> Bool {
    guard windowClose.close != nil, windowClose.leaving.contains(id) else { return false }
    DispatchQueue.main.async { [weak self] in
      if self?.windowClose.leaving.contains(id) == true { self?.endPage(id) }
    }
    return true
  }

  /// One page stays, so the window and every page that has not ended yet stay too.
  func pageStays(_ id: UUID) {
    windowClose.leaving.remove(id)
    finishLeave(id, .stays)
    if windowClose.close != nil { keepWindow() }
  }

  /// A window that was closing when the quit started is as before.
  func quitCancelled() {
    forgetWindowClose()
    returnToScreen()
    giveUpLeaves()
    scheduleReconcileAfterEngineCallback()
  }

  /// The first renderer close can block the main thread. Wait for the actual order change,
  /// including when a second close queued a continuation inside orderOut. A stale server
  /// record must not leave a hidden window alive indefinitely.
  private func continueAfterRemoval() {
    guard windowClose.close != nil else { return }
    let number = hostWindow?.windowNumber ?? 0
    let id = UUID()
    windowClose.continuationID = id
    let deadline = ContinuousClock.now + windowClosePatience
    let visible = windowClose.stillOnScreen
    Task { @MainActor [weak self] in
      while self?.windowClose.continuationID == id, self?.hasLeftScreen == true,
        await visible(number), .now < deadline
      {
        // Avoid a busy loop while the window is still ordered in.
        try? await Task.sleep(for: .milliseconds(16))
      }
      guard let self, windowClose.continuationID == id else { return }
      let notify = windowClose.notifyRemoval
      windowClose.notifyRemoval = nil
      notify?()
      guard windowClose.continuationID == id else { return }
      windowClose.continuationID = nil
      endNextPages()
    }
  }

  private func goOnInNextTurn() {
    guard windowClose.continuationID == nil else { return }
    let id = UUID()
    windowClose.continuationID = id
    // A chain of main-queue blocks can drain without returning to AppKit. Give the
    // run loop a chance to commit window changes and deliver questions between pages.
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(1)) { [weak self] in
      guard let self, windowClose.continuationID == id else { return }
      windowClose.continuationID = nil
      endNextPages()
    }
  }

  /// Wait for the visible pages first. Yield between background pages and stop
  /// issuing requests whenever a question is waiting for its answer.
  private func endNextPages() {
    guard let close = windowClose.close, !isClosed else { return }
    // A quit asks every page itself. When it is cancelled, the window is as before.
    guard !runtime.isQuitting else { return forgetWindowClose() }
    guard !liveTabs.isEmpty else {
      // Profile teardown forgets live tabs before Chromium releases them. The last close
      // callback resumes this batch, even if another turn was already queued.
      guard windowClose.leaving.isEmpty else { return }
      windowClose.silence?.cancel()
      showPageFromBeforeClosing()
      _ = leaveScreen()
      if !close() { keepWindow() }
      return
    }
    let front = windowClose.isPastFront ? [] : store?.visiblePageIDs.intersection(liveTabs) ?? []
    // A page can ask already, because its tab was about to leave it. It is told all the same.
    let isFirst = !front.isEmpty && windowClose.told.isDisjoint(with: front)
    guard isFirst || !isAsking else { return waitForPages() }
    guard front.isEmpty else { return endPages(front) }
    windowClose.isPastFront = true
    if leaveScreen() { return continueAfterRemoval() }
    if windowClose.pending.isEmpty {
      // Also pick up tabs that appeared while a question was on screen.
      windowClose.pending = Array(untoldPages)
    }
    while let next = windowClose.pending.popLast() {
      guard liveTabs.contains(next), !windowClose.told.contains(next) else { continue }
      endPages([next])
      goOnInNextTurn()
      return
    }
  }

  private var untoldPages: Set<UUID> { liveTabs.subtracting(windowClose.told) }

  private var isAsking: Bool { store?.leaveQuestions.isEmpty == false || agentIsAskedToLeave }

  private func endPages(_ pages: Set<UUID>) {
    // A tab that the user closed by itself does not come back with the window.
    windowClose.leaving.formUnion(pages.subtracting(store?.requestedTabCloses ?? []))
    windowClose.told.formUnion(pages)
    for id in pages { endPage(id) }
    for id in pages where windowClose.leaving.contains(id) { showHiddenQuestion(in: id) }
    waitForPages()
  }

  /// Chromium ends a page that hangs after a second, but not while developer tools look at it.
  private func waitForPages(afterSilence: Bool = false) {
    windowClose.silence?.cancel()
    windowClose.silence = Task { [weak self, windowClosePatience] in
      try? await Task.sleep(for: windowClosePatience)
      if !Task.isCancelled { self?.nothingEnded(afterSilence: afterSilence) }
    }
  }

  private func nothingEnded(afterSilence: Bool) {
    guard windowClose.close != nil else {
      // The engine refused these pages without a word. Their next question is one of its own.
      windowClose.leaving = []
      return
    }
    guard !isClosed, !runtime.isQuitting else { return }
    forgetEndedPages()
    let isAsking = isAsking
    guard !isAsking, !windowClose.hasJustAsked else {
      windowClose.hasJustAsked = isAsking
      return waitForPages()
    }
    windowClose.isPastFront = true
    guard untoldPages.isEmpty else { return endNextPages() }
    // A busy main thread can spend the whole first interval away from the engine.
    // Give it another interval to deliver any pending question.
    guard afterSilence else { return waitForPages(afterSilence: true) }
    guard let window = hostWindow else { return }
    guard window.attachedSheet == nil else { return waitForPages() }
    // A warning sheet needs the same keyboard protection as a late page question.
    if let page = liveTabs.first, !returnToAsk(page) {
      return waitForPages(afterSilence: true)
    }
    confirmClose(of: window)
  }

  /// Silence cannot distinguish a hung renderer from a slow beforeunload handler.
  private func confirmClose(of window: NSWindow) {
    let alert = NSAlert.question(
      ShellL10n.string("This page may have unsaved changes."), "",
      button: ShellL10n.string("Close window"), losesSomething: true)
    alert.window.preventsApplicationTerminationWhenModal = false
    windowClose.confirmation = alert
    windowClose.ask(alert, window) { [weak self, weak alert] response in
      guard let self, let alert, self.windowClose.confirmation === alert else { return }
      self.windowClose.confirmation = nil
      guard !self.isClosed, !self.runtime.isQuitting else { return }
      guard response == .alertFirstButtonReturn else { return self.keepWindow() }
      guard self.liveTabs.isSubset(of: self.windowClose.leaving) else { return self.endNextPages() }
      self.showPageFromBeforeClosing()
      self.hostWindow?.close()
    }
  }

  private func withdrawConfirmation() {
    guard let sheet = windowClose.confirmation?.window else { return }
    windowClose.confirmation = nil
    sheet.sheetParent?.endSheet(sheet, returnCode: .cancel)
  }

  func keepWindow() {
    forgetWindowClose()
    returnToScreen()
    for question in store?.leaveQuestions ?? []
    where windowClose.leaving.remove(question.tabID) != nil {
      store?.resolveJavaScriptDialog(question.id, accepted: false, input: nil)
    }
    scheduleReconcileAfterEngineCallback()
    if !windowClose.leaving.isEmpty { waitForPages() }
  }

  private func forgetWindowClose() {
    withdrawConfirmation()
    windowClose.silence?.cancel()
    forgetEndedPages()
    windowClose = WindowClose(leaving: windowClose.leaving)
  }

  private func forgetEndedPages() {
    let pages = windowClose.toForget
    windowClose.toForget = []
    pages.forEach(forgetPage)
  }
}
