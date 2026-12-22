// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import ShaarAgentProtocol

  /// The page a question is about, as far as the question may reach it.
  ///
  /// The window of the question shows no picture of the page: a page can draw anything, also a false
  /// window of Shaar, and it can change right after the picture. The user looks at the page itself.
  @MainActor struct AgentQuestionPage {
    /// Whether a click would meet the element now: its tab is selected, its window can be seen, and
    /// the element is in sight and not covered. That the page can be seen is not enough, because the
    /// element can be far below.
    let isOnScreen: () -> Bool
    /// Whether the page and the element are still the ones the question is about.
    let isUnchanged: () -> Bool
    /// Selects the tab, brings its window to the front without the keyboard, scrolls to the element
    /// and marks it for a moment, so that the user knows which one is meant. Called only for a click
    /// of the user on "Show Page".
    let show: () -> Void
    /// The window with the page.
    let window: () -> NSWindow?

    /// Narrower than this, nobody can see what the question is about.
    private static let narrowest: CGFloat = 240

    /// Places the question beside the page, so that it hides nothing of it. The page gets narrower
    /// if there is not enough room for both. Nothing moves on a screen that is too narrow for that.
    static func sideBySide(
      question: NSRect, page: NSRect, in screen: NSRect, margin: CGFloat
    ) -> (question: NSRect, page: NSRect) {
      let room = screen.insetBy(dx: margin, dy: margin)
      let needed = question.width + margin
      var (question, page) = (question, page)
      if room.maxX - page.maxX < needed, page.minX - room.minX < needed {
        guard room.width - needed >= narrowest else { return (question, page) }
        page.origin.x = room.minX
        page.size.width = min(page.width, room.width - needed)
      }
      let isRight = room.maxX - page.maxX >= needed
      question.origin.x = isRight ? page.maxX + margin : page.minX - needed
      let highest = max(room.minY, room.maxY - question.height)
      question.origin.y = min(max(page.maxY - question.height, room.minY), highest)
      return (question, page)
    }
  }

  extension AgentSensitiveActionRequest {
    /// Whether the user has to see the page before a yes. A new method needs it until somebody
    /// decides that it does not.
    var needsPage: Bool {
      switch method {
      case .open, .windowsCreate, .downloadGet, .downloadWait: false
      default: true
      }
    }
  }

  extension AgentApprovalRequest {
    var needsPage: Bool {
      guard case .action(let request) = self else { return false }
      return request.needsPage
    }
  }
#endif
