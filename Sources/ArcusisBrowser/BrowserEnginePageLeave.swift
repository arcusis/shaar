// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

enum PageLeaveResult {
  case ended, stays
  /// The page neither ended nor asked.
  case silent
}

/// Pages that end while their tabs stay in the list of this window, because a tab moves to another
/// window or its Space gets another profile. So a page can ask first, and after Stay nothing has
/// changed. A tab that left the list first could show its question nowhere.
struct PageLeaves {
  struct Leave {
    let id = UUID()
    let isWindowTransfer: Bool
    /// Nil once the result is known. A page can still end a moment later, and its tab stays then.
    var answer: CheckedContinuation<PageLeaveResult, Never>?
    /// The page that was in front before this one came there with its question.
    var front: UUID?
  }
  var pending: [UUID: Leave] = [:]
  /// Pages that ended. Their tabs do not open again here before the change is done.
  var ended: Set<UUID> = []
}

extension BrowserEngine {
  /// Ends the pages of these tabs one after the other, those on screen first, until one stays.
  /// `pagesHaveLeft` has to follow once the change is done or given up.
  func leavePages(_ tabs: Set<UUID>, forWindowTransfer: Bool = false) async -> PageLeaveResult {
    let onScreen = store?.visiblePageIDs ?? []
    let pages = tabs.intersection(liveTabs)
    for id in Array(pages.intersection(onScreen)) + pages.subtracting(onScreen) {
      let result = await leavePage(id, forWindowTransfer: forWindowTransfer)
      guard result == .ended else { return result }
    }
    return .ended
  }

  /// Tabs that are still in the list may open here again.
  func pagesHaveLeft(_ tabs: Set<UUID>) {
    pageLeaves.ended.subtract(tabs)
    reconcile()
  }

  func isLeaving(_ id: UUID) -> Bool { pageLeaves.pending[id]?.answer != nil }

  /// The engine shows the next page as soon as the one in front ends. The change decides instead.
  var pageInFrontIsLeaving: Bool {
    guard let front = store?.session.selectedPage?.tab.id else { return false }
    return isLeaving(front) || pageLeaves.ended.contains(front)
  }

  /// Notes that a page ended. True when its tab stays in the list.
  func endedInLeave(_ id: UUID) -> Bool {
    guard let leave = pageLeaves.pending[id] else { return false }
    if leave.answer != nil {
      pageLeaves.ended.insert(id)
      finishLeave(id, .ended)
    } else {
      pageLeaves.pending[id] = nil
      scheduleReconcileAfterEngineCallback()
    }
    return true
  }

  /// A page whose process ended cannot answer any more, so it is told to end again.
  func crashedInLeave(_ id: UUID) -> Bool {
    guard isLeaving(id) else { return false }
    DispatchQueue.main.async { [weak self] in
      if self?.isLeaving(id) == true { self?.endPage(id) }
    }
    return true
  }

  func finishLeave(_ id: UUID, _ result: PageLeaveResult) {
    guard let answer = pageLeaves.pending[id]?.answer else { return }
    pageLeaves.pending[id]?.answer = nil
    answer.resume(returning: result)
  }

  /// The user closes the tab, which is more than to move it.
  func closesInsteadOfLeaving(_ id: UUID) {
    finishLeave(id, .stays)
    pageLeaves.pending[id] = nil
  }

  /// The window closed, or a quit was cancelled.
  func giveUpLeaves() {
    for id in pageLeaves.pending.keys { finishLeave(id, .stays) }
  }

  /// Brings the page to the front that asks whether to leave it, and remembers the one before. Its
  /// window can lie behind the one in which the user works.
  func showLeavingPage(_ id: UUID) {
    if !isEndedByAgent(id) { onQuitPromptPresented?() }
    guard let front = store?.session.selectedPage?.tab.id, front != id else { return }
    pageLeaves.pending[id]?.front = front
    store?.selectPage(id)
  }

  private func leavePage(_ id: UUID, forWindowTransfer: Bool) async -> PageLeaveResult {
    guard !isClosed, !runtime.isQuitting else { return .stays }
    guard liveTabs.contains(id) else { return .ended }
    let earlier = pageLeaves.pending[id]
    var leave = PageLeaves.Leave(isWindowTransfer: forWindowTransfer, front: earlier?.front)
    let result = await withCheckedContinuation { answer in
      leave.answer = answer
      pageLeaves.pending[id] = leave
      earlier?.answer?.resume(returning: .stays)
      showHiddenQuestion(in: id)
      if !isAskedToLeave(id) { endPage(id) }
      giveUpWhenSilent(id, leave.id)
    }
    // Another change of the same tab took over.
    guard let last = pageLeaves.pending[id], last.id == leave.id else { return result }
    guard result == .ended else {
      if result == .stays { forgetLater(id, leave.id) }
      return result
    }
    pageLeaves.pending[id] = nil
    if let front = last.front { store?.selectPage(front) }
    return result
  }

  private func isAskedToLeave(_ id: UUID) -> Bool {
    store?.leaveQuestions.contains { $0.tabID == id } == true || agentIsAskedToLeave(id)
  }

  /// Chromium ends a page that hangs after a second, but not while developer tools look at it, and
  /// it keeps a page without a word when eight others ask. The user can take any time to answer.
  private func giveUpWhenSilent(_ id: UUID, _ leave: UUID) {
    Task { [weak self, windowClosePatience] in
      var silentLooks = 0
      while silentLooks < 2 {
        try? await Task.sleep(for: windowClosePatience / 2)
        guard let self, isLeaving(id), pageLeaves.pending[id]?.id == leave else { return }
        silentLooks = isAskedToLeave(id) ? 0 : silentLooks + 1
      }
      self?.finishLeave(id, .silent)
    }
  }

  private func forgetLater(_ id: UUID, _ leave: UUID) {
    Task { [weak self, windowClosePatience] in
      try? await Task.sleep(for: windowClosePatience)
      guard let self, pageLeaves.pending[id]?.id == leave else { return }
      if isAskedToLeave(id) { forgetLater(id, leave) } else { pageLeaves.pending[id] = nil }
    }
  }
}
