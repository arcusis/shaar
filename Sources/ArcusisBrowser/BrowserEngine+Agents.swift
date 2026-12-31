// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Network

// What AI control needs from the pages of a window.
extension BrowserEngine {
  /// A user tab may already name a local development page when an agent takes it over.
  /// Never derive a new allowance from a navigation in an already isolated tab.
  func rememberLocalPage(_ id: UUID, url: URL) {
    guard Self.isLoopbackAddress(url) else { return }
    tabEngines[id, default: .init()].localPage = .existing(url)
  }

  /// A missing ABI or a mismatched owner must stop the load.
  func refuseLocalNetwork(_ id: UUID) -> Bool {
    guard !isClosed, liveTabs.contains(id),
      let profile = store?.session.profileID(forTabID: id),
      let runtime = runtime as? ARCShaarRuntime,
      runtime.setLocalNetworkRefused(
        true, tabID: id.uuidString, windowID: windowID, profileID: profile.uuidString)
    else { return false }
    if tabEngines[id]?.refusesLocalNetwork != true,
      let url = store?.session.page(forTabID: id)?.tab.url
    {
      rememberLocalPage(id, url: url)
    }
    tabEngines[id, default: .init()].refusesLocalNetwork = true
    return true
  }

  /// Only an explicit address gets an exception. The engine loads it and revokes the
  /// host-and-port allowance when the page leaves, including on a redirect.
  func navigateIsolatedPage(_ id: UUID, to url: URL) -> Bool {
    guard tabEngines[id]?.refusesLocalNetwork == true else { return false }
    guard Self.isLoopbackAddress(url) else {
      guard navigateInChromium(id, to: url) else { return false }
      tabEngines[id]?.localPage = nil
      return true
    }
    guard !isClosed, liveTabs.contains(id), let profile = store?.session.profileID(forTabID: id),
      let runtime = runtime as? ARCShaarRuntime
    else { return false }
    guard
      runtime.loadAllowedLocalURL(
        url, tabID: id.uuidString, windowID: windowID, profileID: profile.uuidString)
    else { return false }
    tabEngines[id]?.localPage = .allowed(url)
    return true
  }

  /// Whether `child` shares the exact scheme, host, and effective port of an explicitly allowed
  /// loopback `opener` URL.
  static func sharesAllowedLocalOrigin(_ child: URL, with allowed: URL) -> Bool {
    guard isLoopbackAddress(allowed), isLoopbackAddress(child),
      let allowedScheme = allowed.scheme?.lowercased(),
      let childScheme = child.scheme?.lowercased(),
      allowedScheme == childScheme,
      let allowedHost = allowed.host()?.lowercased(),
      let childHost = child.host()?.lowercased(),
      allowedHost == childHost
    else { return false }
    return effectivePort(of: child) == effectivePort(of: allowed)
  }

  private static func effectivePort(of url: URL) -> Int? {
    if let port = url.port { return port }
    switch url.scheme?.lowercased() {
    case "http": return 80
    case "https": return 443
    default: return nil
    }
  }

  private static func isLoopbackAddress(_ url: URL) -> Bool {
    guard NavigationInput.isWebURL(url), let host = url.host()?.lowercased() else { return false }
    if host == "localhost" || host.hasSuffix(".localhost") { return true }
    if let address = IPv4Address(host) { return address.rawValue.first == 127 }
    return host == "[::1]" || host == "::1"
  }

  /// Shows the dialog of a page, or keeps it for the agent that works in this tab.
  func offerDialog(_ request: JavaScriptDialogRequest) -> Bool {
    #if SHAAR_APPSTORE
      return store?.requestJavaScriptDialog(request) == true
    #else
      let isHiddenForAgent =
        !request.isUpdateRelaunch
        && (leavingIsForAgent(request) || dialogIsForAgentBehind(request))
      let isShown = !isHiddenForAgent && store?.requestJavaScriptDialog(request) == true
      // The question whether to quit for an update is for the user alone.
      guard !request.isUpdateRelaunch else { return isShown }
      return AgentTabUse.shared.keep(request, isShown: isShown) { [weak self] isAccepted, input in
        self?.answerDialog(request, isAccepted: isAccepted, input: input)
      }
    #endif
  }

  func dialogEnded(_ id: String) {
    #if !SHAAR_APPSTORE
      let unanswered = windowClose.leaving.first {
        AgentTabUse.shared.hiddenDialog(in: $0)?.id == id
      }
      AgentTabUse.shared.forgetDialog(id)
      // Nobody answered, so the window may not close over this page.
      if let unanswered { store?.pageStays(unanswered) }
    #endif
  }

  /// The user has confirmed that everything of this profile goes, so no agent is asked either.
  func leavePagesOfAgents(inProfile profileID: UUID) {
    #if !SHAAR_APPSTORE
      let asking = liveTabs.filter {
        let question = AgentTabUse.shared.hiddenDialog(in: $0)
        return question?.kind == .beforeUnload && question?.profileID == profileID
      }
      for tab in asking {
        _ = AgentTabUse.shared.answerDialog(in: tab, accepting: true, text: nil)
      }
    #endif
  }

  /// Whether a page of the closing window asks the agent that works there.
  var agentIsAskedToLeave: Bool {
    #if SHAAR_APPSTORE
      false
    #else
      AgentTabUse.shared.hasHiddenLeaveQuestion(in: windowClose.leaving)
    #endif
  }

  func agentIsAskedToLeave(_ tab: UUID) -> Bool {
    #if SHAAR_APPSTORE
      return false
    #else
      return AgentTabUse.shared.hiddenDialog(in: tab)?.kind == .beforeUnload
    #endif
  }

  /// The user moves this tab, so the user gets the question that waits for an agent.
  func showHiddenQuestion(in tab: UUID) {
    #if !SHAAR_APPSTORE
      if !isEndedByAgent(tab) { showHiddenDialog(in: tab) }
    #endif
  }

  /// Whether an agent and not the user closes or moves this tab now.
  func isEndedByAgent(_ tab: UUID) -> Bool {
    #if SHAAR_APPSTORE
      return false
    #else
      return AgentTabUse.shared.closing.contains(tab)
    #endif
  }

  /// The next answer about the opener names the new tab.
  func tellAgent(_ tab: UUID, openedBy opener: UUID) {
    #if !SHAAR_APPSTORE
      AgentTabUse.shared.note(tab, openedBy: opener)
    #endif
  }

  /// An agent closes this window. It gets the questions, and finds only pages of a window on screen.
  var isClosedByAgent: Bool {
    #if SHAAR_APPSTORE
      return false
    #else
      return !liveTabs.isDisjoint(with: AgentTabUse.shared.closing)
    #endif
  }

  func isUsedByAgent(_ tab: UUID) -> Bool {
    #if SHAAR_APPSTORE
      return false
    #else
      return AgentTabUse.shared.names[tab] != nil
    #endif
  }

  func isLastInputByAgent(_ tab: UUID) -> Bool {
    #if SHAAR_APPSTORE
      return false
    #else
      return AgentTabUse.shared.isLastInputByAgent(tab)
    #endif
  }

  func recordAgentInput(in tab: UUID) {
    #if !SHAAR_APPSTORE
      AgentTabUse.shared.recordAgentInput(in: tab)
    #endif
  }

  /// Whether the user is currently looking at `tab` in the active key window.
  func isTabVisibleInActiveKeyWindow(_ tab: UUID) -> Bool {
    guard let store, store.visiblePageIDs.contains(tab), isAppActive() else { return false }
    if let window = hostWindow, !window.isKeyWindow {
      if presentsNativePanels || anotherWindowIsKey() { return false }
    }
    return true
  }

  /// Whether an agent drives this tab in a context where it must not steal keyboard focus,
  /// activate Shaar, or enter fullscreen over the user's work.
  func shouldSuppressFocusForAgent(_ tab: UUID) -> Bool {
    #if SHAAR_APPSTORE
      return false
    #else
      if isLastInputByAgent(tab) || isUsedBehind(tab) { return true }
      guard isUsedByAgent(tab) else { return false }
      if !isAppActive() { return true }
      if let window = hostWindow, !window.isKeyWindow, anotherWindowIsKey() { return true }
      return false
    #endif
  }

  /// Whether a modal prompt from `tab` must stay out of the user's way because an agent uses the
  /// tab and the user is not currently looking at it in the active key window.
  func shouldHoldModalForAgent(_ tab: UUID) -> Bool {
    #if SHAAR_APPSTORE
      return false
    #else
      guard isUsedByAgent(tab) else { return false }
      return !isTabVisibleInActiveKeyWindow(tab)
    #endif
  }

  func reportAgentPageQuestion(in tab: UUID, asking what: String) {
    #if !SHAAR_APPSTORE
      AgentTabUse.shared.reportPageQuestion(in: tab, asking: what)
    #endif
  }

  func noteAgentPageQuestion(in tab: UUID, asking what: String) {
    #if !SHAAR_APPSTORE
      AgentTabUse.shared.notePageQuestion(in: tab, asking: what)
    #endif
  }

  /// Whether an agent works in this tab of this window while the user sees another one there.
  func isUsedBehind(_ tab: UUID) -> Bool {
    guard let store, isUsedByAgent(tab), store.session.page(forTabID: tab) != nil else {
      return false
    }
    return !store.visiblePageIDs.contains(tab)
  }

  /// Whether the tab has a page now, in any engine.
  func hasPage(_ tab: UUID) -> Bool {
    liveTabs.contains(tab) || webKitTabs.page(tab) != nil || nativeFileTabs.page(tab) != nil
  }

  #if !SHAAR_APPSTORE
    /// Whether the tab is still in this window.
    func holds(_ tab: UUID) -> Bool { !isClosed && store?.session.page(forTabID: tab) != nil }

    /// The question whether to leave a page behind that an agent uses. The user gets it who closes
    /// the tab or its window, or quits.
    private func leavingIsForAgent(_ request: JavaScriptDialogRequest) -> Bool {
      let tab = request.tabID
      guard request.kind == .beforeUnload, isUsedBehind(tab), !runtime.isQuitting else {
        return false
      }
      let isClosing =
        store?.requestedTabCloses.contains(tab) == true || windowClose.leaving.contains(tab)
        || isLeaving(tab)
      return !isClosing || AgentTabUse.shared.closing.contains(tab)
    }

    /// A sheet on a non-key window (or while another app is active) brings that window in front.
    private func dialogIsForAgentBehind(_ request: JavaScriptDialogRequest) -> Bool {
      guard !runtime.isQuitting, isUsedByAgent(request.tabID) else { return false }
      let behindOtherApp = !isAppActive()
      let behindOtherWindow =
        hostWindow.map { !$0.isKeyWindow && anotherWindowIsKey() } ?? false
      guard behindOtherApp || behindOtherWindow else { return false }
      guard request.kind == .beforeUnload else { return true }
      let tab = request.tabID
      let isClosing =
        store?.requestedTabCloses.contains(tab) == true || windowClose.leaving.contains(tab)
        || isLeaving(tab)
      return !isClosing || AgentTabUse.shared.closing.contains(tab)
    }

    private func answerDialog(
      _ request: JavaScriptDialogRequest, isAccepted: Bool, input: String?
    ) {
      // No window showed it, so the store knows nothing of it.
      if request.kind == .beforeUnload, !isAccepted { store?.pageStays(request.tabID) }
      store?.dismissJavaScriptDialog(request.id, leavesPage: isAccepted)
      leaveDialogAnswered(request.id, accepted: isAccepted)
      events.resolveJavaScriptDialog(
        request.id, windowID: windowID, accepted: isAccepted, input: input)
    }

    /// The user comes to a tab that waits with a dialog which no window showed yet, or closes it.
    func showHiddenDialog(in tab: UUID) {
      guard let request = AgentTabUse.shared.hiddenDialog(in: tab),
        store?.requestJavaScriptDialog(request) == true
      else { return }
      AgentTabUse.shared.dialogIsShown(in: tab)
      if runtime.isQuitting { onQuitPromptPresented?() }
    }

    /// The user quits.
    func showHiddenDialogs() { liveTabs.forEach(showHiddenDialog) }

    /// A page that no window has shown yet has no size, so nothing on it has a place.
    private func giveSize(to tab: UUID) {
      guard let page = pageView(for: tab), page.superview == nil, page.frame.isEmpty else { return }
      let shown = store?.session.selectedPage.flatMap { pageView(for: $0.tab.id) }
      let window = runtime.window(forID: windowID)?.contentView
      let sizes = [shown?.frame.size, window?.frame.size].compactMap { $0 }
      if let size = sizes.first(where: { $0.width > 0 && $0.height > 0 }) {
        page.setFrameSize(size)
      }
    }

    /// Wakes a page and leaves it where it is.
    func wakeBehind(_ tab: UUID, recentlyWoken: Bool) async throws -> Bool {
      giveSize(to: tab)
      guard !recentlyWoken, store?.visiblePageIDs.contains(tab) == false else { return false }
      let answer = CancellableContinuation<Bool, any Error>()
      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          answer.install(continuation)
          runtime.wakeTabID(tab.uuidString) { [weak self] accepted in
            self?.store?.resolveWake(tab, accepted: accepted)
            answer.resume(returning: accepted)
          }
        }
      } onCancel: {
        answer.resume(throwing: CancellationError())
      }
    }
  #endif
}
