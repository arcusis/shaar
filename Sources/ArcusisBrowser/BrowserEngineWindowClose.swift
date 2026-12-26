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
  /// Pages that were told to end. One can answer late, after another page kept the window.
  var leaving: Set<UUID> = []
  /// Pages that asked. Chromium keeps a page without a word when eight others ask already.
  var asked: Set<UUID> = []
  /// Pages that ended. Their tabs stay in the session, and open again when the window stays.
  var ended: Set<UUID> = []
  /// A page asked since the last look, so its answer can still be on the way.
  var hasJustAsked = false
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
  /// A quit stops everything else that would show the selected page.
  func showPageDuringQuit(_ id: UUID)
  func scheduleReconcileAfterEngineCallback()
  func showQuestionsOfClosingPages()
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
  func closeWindow(_ close: @escaping () -> Bool) {
    guard windowClose.confirmation == nil else { return }
    guard windowClose.close == nil else {
      if store?.leaveQuestions.isEmpty != false { endNextPages() }
      return
    }
    windowClose.close = close
    windowClose.front = store?.session.selectedPage?.tab.id
    endNextPages()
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

  /// The question names only the site, so its page comes to the front.
  func leaveQuestionShown(_ id: UUID) {
    guard windowClose.close != nil || runtime.isQuitting else {
      if isLeaving(id) { showLeavingPage(id) }
      return
    }
    windowClose.front = windowClose.front ?? store?.session.selectedPage?.tab.id
    store?.selectPage(id)
    if runtime.isQuitting { showPageDuringQuit(id) }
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
      if endedWithWindow { scheduleReconcileAfterEngineCallback() }
      return endedWithWindow
    }
    if endedWithWindow { windowClose.ended.insert(id) }
    withdrawConfirmation()
    let hadAsked = windowClose.asked.remove(id) != nil
    if windowClose.leaving.isEmpty || (hadAsked && windowClose.asked.isEmpty) {
      DispatchQueue.main.async { [weak self] in self?.endNextPages() }
    }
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
    giveUpLeaves()
    scheduleReconcileAfterEngineCallback()
  }

  private func endNextPages() {
    guard let close = windowClose.close, !isClosed else { return }
    // A quit asks every page itself. When it is cancelled, the window is as before.
    guard !runtime.isQuitting else { return forgetWindowClose() }
    guard !liveTabs.isEmpty else {
      windowClose.silence?.cancel()
      showPageFromBeforeClosing()
      if !close() { keepWindow() }
      return
    }
    let front = windowClose.ended.isEmpty ? store?.visiblePageIDs.intersection(liveTabs) ?? [] : []
    endPages(front.isEmpty ? liveTabs : front)
  }

  private func endPages(_ pages: Set<UUID>) {
    windowClose.leaving.formUnion(pages)
    for id in pages { endPage(id) }
    showQuestionsOfClosingPages()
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
    let isAsking = store?.leaveQuestions.isEmpty == false || agentIsAskedToLeave
    guard !isAsking, !windowClose.hasJustAsked else {
      windowClose.hasJustAsked = isAsking
      return waitForPages()
    }
    let untold = liveTabs.subtracting(windowClose.leaving)
    guard untold.isEmpty else { return endPages(untold) }
    // A busy main thread can spend the whole first interval away from the engine.
    // Give it another interval to deliver any pending question.
    guard afterSilence else { return waitForPages(afterSilence: true) }
    guard let window = hostWindow else { return }
    guard window.attachedSheet == nil else { return waitForPages() }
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
    windowClose = WindowClose(leaving: windowClose.leaving)
  }
}
