// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import BrowserCore
  import ChromiumBridge
  import Observation
  import ShaarAgentProtocol
  import SwiftUI

  /// Localization lookup backed directly by `BrowserLocalization` (`Shell.xcstrings`).
  ///
  /// Keys to register in `Sources/BrowserCore/Resources/Shell.xcstrings` (PR 5 l10n):
  /// - "Controlled by %@"
  /// - "Read only"
  /// - "Ask"
  /// - "Full"
  /// - "Stop"
  /// - "Stop agent session"
  /// - "Agent — %@"
  /// - "Waiting for agent navigation"
  enum AgentBannerL10n {
    static func string(_ key: String) -> String {
      BrowserLocalization.string(
        key, table: "Shell", language: BrowserLanguage.currentLaunchLanguage)
    }

    static func format(_ key: String, arguments: [BrowserFormatArgument]) -> String {
      BrowserLocalization.format(
        key, table: "Shell", language: BrowserLanguage.currentLaunchLanguage, arguments: arguments)
    }
  }

  /// Observable banner state for an active ephemeral agent window.
  @MainActor @Observable
  final class AgentSessionBannerModel {
    let profile: BrowserProfile
    let profileDisplayName: String
    let agentDisplayName: String
    var permissionLevel: AgentWindowPermissionLevel

    init(
      profile: BrowserProfile, agentDisplayName: String,
      permissionLevel: AgentWindowPermissionLevel
    ) {
      self.profile = profile
      self.profileDisplayName = AgentStringSanitizer.sanitizeLabel(profile.name)
      let sanitizedAgent = AgentStringSanitizer.sanitizeLabel(agentDisplayName)
      self.agentDisplayName = sanitizedAgent.isEmpty ? "Agent" : sanitizedAgent
      self.permissionLevel = permissionLevel
    }

    /// Wraps an already-sanitized display string in Unicode First-Strong Isolate (`FSI`/`PDI`)
    /// so mixed LTR/RTL agent and profile names never scramble adjacent punctuation or labels.
    static func bidiIsolate(_ sanitized: String) -> String {
      guard !sanitized.isEmpty else { return "" }
      return "\u{2068}\(sanitized)\u{2069}"
    }
  }

  /// Persistent banner mounted as an AppKit sibling above `ChromiumPageContainerView`
  /// so accessibility traversal reaches it before the web DOM and HTML fullscreen can never hide it.
  ///
  /// Shell.xcstrings keys used by this banner and window (for PR 5 l10n):
  /// - "Controlled by %@"
  /// - "Read only"
  /// - "Ask"
  /// - "Full"
  /// - "Stop"
  /// - "Stop agent session"
  /// - "Agent — %@"
  /// - "Waiting for agent navigation"
  struct AgentSessionBanner: View {
    let model: AgentSessionBannerModel
    let onStop: () -> Void

    var body: some View {
      VStack(spacing: 0) {
        HStack(spacing: 10) {
          HStack(spacing: 6) {
            ProfileBadge(
              color: ProfileColorChoice(profile: model.profile).rgb,
              symbol: model.profile.displaySymbol, size: 20)
            Text(AgentSessionBannerModel.bidiIsolate(model.profileDisplayName))
              .font(.callout.weight(.medium))
              .lineLimit(1)
          }
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("agent.banner.profile")

          Text(
            AgentBannerL10n.format(
              "Controlled by %@",
              arguments: [.string(AgentSessionBannerModel.bidiIsolate(model.agentDisplayName))])
          )
          .font(.callout)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .accessibilityIdentifier("agent.banner.status")

          Text(model.permissionLevel.localizedTitle)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(permissionBadgeFill, in: Capsule())
            .foregroundStyle(permissionBadgeForeground)
            .accessibilityIdentifier("agent.banner.permission")

          Spacer(minLength: 8)

          // Intentionally no `.keyboardShortcut(...)` so Escape is never stolen from web pages
          // and Command-Period is never shadowed. Always enabled while the session is open.
          Button(AgentBannerL10n.string("Stop"), action: onStop)
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.small)
            .accessibilityLabel(AgentBannerL10n.string("Stop agent session"))
            .accessibilityIdentifier("agent.banner.stop")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor))
        Divider()
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("agent.banner")
    }

    private var permissionBadgeFill: Color {
      switch model.permissionLevel {
      case .read: Color.secondary.opacity(0.16)
      case .ask: Color.orange.opacity(0.18)
      case .full: Color.accentColor.opacity(0.18)
      }
    }

    private var permissionBadgeForeground: Color {
      switch model.permissionLevel {
      case .read: .secondary
      case .ask: .orange
      case .full: .accentColor
      }
    }
  }

  private struct AgentSessionEmptyView: View {
    var body: some View {
      ZStack {
        Color(nsColor: .textBackgroundColor)
        Text(AgentBannerL10n.string("Waiting for agent navigation"))
          .font(.callout)
          .foregroundStyle(.secondary)
      }
    }
  }

  /// Hosts the persistent SwiftUI agent banner and Chromium page container as non-overlapping
  /// AppKit siblings so Chromium's `RenderWidgetHostViewCocoa` never sits inside SwiftUI's
  /// responder chain and AX traversal reaches `agent.banner` before web content.
  @MainActor
  final class AgentWindowHostView: NSView {
    static let bannerHeight: CGFloat = 45

    private let store: BrowserStore
    private let engine: BrowserEngine
    let bannerHosting: NSView
    let pageContainer = ChromiumPageContainerView()
    private let emptyOverlayHosting: NSView
    private var observationActive = true
    private var lastDocumentIDs: [UUID: UUID] = [:]
    var onDocumentNavigated: ((UUID) -> Void)?
    var onHTMLFullscreenDetected: (() -> Void)?
    var onStopRequested: (() -> Void)?
    private let stopProxy: AgentStopActionProxy

    init(
      frame: NSRect, store: BrowserStore, engine: BrowserEngine,
      bannerModel: AgentSessionBannerModel
    ) {
      self.store = store
      self.engine = engine
      emptyOverlayHosting = NSHostingView(rootView: AgentSessionEmptyView().shellLocalization())
      let stopProxy = AgentStopActionProxy()
      bannerHosting = NSHostingView(
        rootView: AgentSessionBanner(model: bannerModel) {
          stopProxy.invoke()
        }.shellLocalization())
      self.stopProxy = stopProxy
      super.init(frame: frame)
      stopProxy.handler = { [weak self] in
        self?.onStopRequested?()
      }
      // Mount banner FIRST in subview order so AX walks reach `agent.banner` before the web DOM.
      addSubview(bannerHosting)
      addSubview(pageContainer)
      addSubview(emptyOverlayHosting)
      layoutRegions()
      observeState()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func accessibilityChildren() -> [Any]? {
      let body: NSView = pageContainer.isHidden ? emptyOverlayHosting : pageContainer
      return [bannerHosting, body]
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      super.viewWillMove(toWindow: newWindow)
      if newWindow == nil {
        dismantle()
      }
    }

    func dismantle() {
      observationActive = false
      pageContainer.dismantle()
    }

    override func layout() {
      super.layout()
      layoutRegions()
    }

    private func layoutRegions() {
      let height = min(Self.bannerHeight, bounds.height)
      let bannerY = max(0, bounds.height - height)
      bannerHosting.frame = NSRect(x: 0, y: bannerY, width: bounds.width, height: height)
      let bodyFrame = NSRect(x: 0, y: 0, width: bounds.width, height: bannerY)
      pageContainer.frame = bodyFrame
      emptyOverlayHosting.frame = bodyFrame
    }

    private func observeState() {
      guard observationActive else { return }
      withObservationTracking {
        if store.isHTMLFullscreen {
          onHTMLFullscreenDetected?()
        }
        for (tabID, pageState) in engine.pages {
          if let docID = pageState.documentID {
            let previous = lastDocumentIDs[tabID]
            if previous != nil && previous != docID {
              onDocumentNavigated?(tabID)
            }
            lastDocumentIDs[tabID] = docID
          }
        }
        let tabID = store.session.selectedSpace.selectedTabID
        let hasPage = tabID.map { engine.pages[$0] != nil } ?? false
        let liveTabs = engine.liveTabs
        if let tabID, hasPage {
          emptyOverlayHosting.isHidden = true
          pageContainer.isHidden = false
          _ = pageContainer.select(
            engine.runtime.view(forTabID: tabID.uuidString), tabID: tabID, liveTabs: liveTabs)
        } else {
          pageContainer.isHidden = true
          emptyOverlayHosting.isHidden = false
        }
      } onChange: { [weak self] in
        Task { @MainActor [weak self] in
          self?.observeState()
        }
      }
    }
  }

  /// Ephemeral, non-private, single-profile window dedicated to one `(AgentWindowPeerKey, profileID)`
  /// session. Never added to `workspace.windows`, `NativeBrowserHost.contexts`, `workspace.json`,
  /// or session backups.
  @MainActor
  final class AgentSessionWindowController: NSObject, NSWindowDelegate {
    let sessionID: UUID
    let sessionToken: String
    let peerKey: AgentWindowPeerKey
    let agentDisplayName: String
    let boundProfile: BrowserProfile
    var boundProfileID: UUID { boundProfile.id }
    let windowID: String
    let store: BrowserStore
    let engine: BrowserEngine
    let window: NSWindow
    let hostView: AgentWindowHostView
    let bannerModel: AgentSessionBannerModel
    private let events: BrowserRuntimeEvents
    private let presentsWindows: Bool
    private var windowObservers: [NSObjectProtocol] = []
    private var activeOperationCancels: [UUID: () -> Void] = [:]
    private(set) var agentOwnedTabIDs: Set<UUID> = []
    private(set) var blockedTabIDs: Set<String> = []
    private(set) var isClosed = false
    private(set) var isRevoked = false
    private(set) var stopReason: AgentStopReason?
    /// Set by external approval UI (PR 4) whenever an agent consent/approval sheet is active.
    var externalConsentSheetActive = false
    var onStopped: ((AgentSessionWindowController, AgentStopReason) -> Void)?
    var onDocumentNavigated: ((UUID) -> Void)?

    var permissionLevel: AgentWindowPermissionLevel {
      get { bannerModel.permissionLevel }
      set { bannerModel.permissionLevel = newValue }
    }

    /// True whenever any browser consent sheet, attached AppKit sheet, or approval sheet is active.
    var isConsentSheetActive: Bool {
      store.sheet?.isConsent == true || window.attachedSheet != nil || externalConsentSheetActive
    }

    init(
      sessionID: UUID = UUID(),
      events: BrowserRuntimeEvents,
      peerKey: AgentWindowPeerKey,
      agentDisplayName: String,
      profile: BrowserProfile,
      permissionLevel: AgentWindowPermissionLevel = .ask,
      initialURL: URL? = nil,
      presentsWindows: Bool = true
    ) throws {
      self.sessionID = sessionID
      self.sessionToken = AgentWindowUntrustedContent.makeNonce()
      self.events = events
      self.peerKey = peerKey
      let sanitizedAgent = AgentStringSanitizer.sanitizeLabel(agentDisplayName)
      let resolvedAgentName = sanitizedAgent.isEmpty ? "Agent" : sanitizedAgent
      self.agentDisplayName = resolvedAgentName
      self.boundProfile = profile
      self.presentsWindows = presentsWindows
      let initialTabs: [BrowserTab] = initialURL.map { [BrowserTab(url: $0)] } ?? []
      let ephemeralSpace = BrowserSpace(
        profileID: profile.id,
        name: profile.name,
        symbol: profile.displaySymbol,
        tint: profile.tint ?? .ocean,
        customRGB: profile.customRGB,
        tabs: initialTabs,
        selectedTabID: initialTabs.first?.id)
      let ephemeralSession = try BrowserSession(
        profiles: [profile],
        spaces: [ephemeralSpace],
        selectedSpaceID: ephemeralSpace.id)
      // Ephemeral non-private BrowserStore: sessionFile is nil and isPrivate is false.
      store = BrowserStore(sessionFile: nil, session: ephemeralSession)
      let nativeWindowID = UUID().uuidString.uppercased()
      self.windowID = nativeWindowID
      try events.runtime.createWindowID(nativeWindowID)
      let creationGuard = NativeWindowCreationGuard {
        _ = events.runtime.closeWindowID(nativeWindowID)
      }
      defer { creationGuard.closeIfUnowned() }
      guard let nativeWindow = events.runtime.window(forID: nativeWindowID),
        let content = events.runtime.hostView(forWindowID: nativeWindowID)
      else {
        throw AgentControlError.windowUnavailable(
          "Failed to create native window for agent session.")
      }
      self.window = nativeWindow
      self.bannerModel = AgentSessionBannerModel(
        profile: profile, agentDisplayName: agentDisplayName,
        permissionLevel: permissionLevel)
      engine = try BrowserEngine(
        events: events,
        windowID: nativeWindowID,
        store: store,
        presentsNativePanels: presentsWindows,
        lazyPinnedTabs: false,
        savePromptKinds: { [] })
      let container = AgentWindowHostView(
        frame: content.bounds, store: store, engine: engine,
        bannerModel: bannerModel)
      self.hostView = container
      super.init()

      if let firstTabID = initialTabs.first?.id {
        agentOwnedTabIDs.insert(firstTabID)
      }

      container.autoresizingMask = [.width, .height]
      container.onStopRequested = { [weak self] in
        self?.stop(reason: .userStopped)
      }
      container.onDocumentNavigated = { [weak self] tabID in
        self?.onDocumentNavigated?(tabID)
      }
      container.onHTMLFullscreenDetected = { [weak self] in
        self?.enforceNoHTMLFullscreen()
      }
      content.addSubview(container)

      nativeWindow.setAccessibilityIdentifier("agent.session.window")
      nativeWindow.isReleasedWhenClosed = false
      let safeAgentTitleSegment = AgentSessionBannerModel.bidiIsolate(resolvedAgentName)
      let baseTitle = AgentBannerL10n.format(
        "Agent — %@", arguments: [.string(safeAgentTitleSegment)])
      let safeProfileName = AgentStringSanitizer.sanitizeLabel(profile.name)
      nativeWindow.title =
        safeProfileName.isEmpty
        ? baseTitle
        : "\(baseTitle) (\(AgentSessionBannerModel.bidiIsolate(safeProfileName)))"
      nativeWindow.setContentSize(NSSize(width: 1120, height: 760))
      nativeWindow.minSize = NSSize(width: 640, height: 460)
      nativeWindow.collectionBehavior.remove(.fullScreenPrimary)
      nativeWindow.collectionBehavior.insert(.fullScreenNone)
      if nativeWindow.delegate == nil {
        nativeWindow.delegate = self
      }

      // Observe fullscreen & close via NotificationCenter because real Chromium windows
      // already own `window.delegate`. Run synchronously on the main thread (no async Task hop)
      // so closing the window revokes the session before any post-close call can slip in.
      let center = NotificationCenter.default
      let fsObserver = center.addObserver(
        forName: NSWindow.didEnterFullScreenNotification, object: nativeWindow, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.exitNativeFullscreenIfNeeded()
        }
      }
      let closeObserver = center.addObserver(
        forName: NSWindow.willCloseNotification, object: nativeWindow, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.stop(reason: .windowClosed)
        }
      }
      windowObservers = [fsObserver, closeObserver]

      // Harden this agent window's BrowserRuntimeClient against focus stealing,
      // popup URL escapes, and unrendered JS/native prompt deadlocks.
      installRuntimeClientGuards(windowID: nativeWindowID)

      // Never allow HTML fullscreen to obscure the persistent Stop banner.
      store.onHTMLFullscreenChanged = { [weak self] active in
        if active {
          self?.enforceNoHTMLFullscreen()
        }
      }

      engine.onClosed = { [weak self] quitting in
        self?.stop(reason: quitting ? .engineQuitting : .windowClosed)
      }

      engine.reconcile()
      if presentsWindows {
        // Never call makeKeyAndOrderFront(nil) or NSApp.activate(): zero focus theft.
        nativeWindow.orderFront(nil)
      }
      creationGuard.transferToOwner()
    }

    isolated deinit {
      for observer in windowObservers {
        NotificationCenter.default.removeObserver(observer)
      }
      windowObservers.removeAll()
    }

    /// The live host view mounted in the native window (exposes banner + page siblings for AX/tests).
    var mountedHostView: AgentWindowHostView {
      hostView
    }

    /// Registers an in-flight async page operation so `stop()` cancels it immediately.
    @discardableResult
    func registerActiveOperation(cancel: @escaping () -> Void) -> UUID {
      let token = UUID()
      if isRevoked || isClosed {
        cancel()
        return token
      }
      activeOperationCancels[token] = cancel
      return token
    }

    func unregisterActiveOperation(_ token: UUID) {
      activeOperationCancels.removeValue(forKey: token)
    }

    private func cancelAllActiveOperations() {
      let cancels = Array(activeOperationCancels.values)
      activeOperationCancels.removeAll()
      for cancel in cancels { cancel() }
    }

    func registerAgentOwnedTab(_ tabID: UUID) {
      agentOwnedTabIDs.insert(tabID)
    }

    func forgetAgentOwnedTab(_ tabID: UUID) {
      agentOwnedTabIDs.remove(tabID)
    }

    func isAgentOwnedTab(_ tabID: UUID) -> Bool {
      agentOwnedTabIDs.contains(tabID)
    }

    func isTabBlocked(_ tabID: UUID) -> Bool {
      let raw = tabID.uuidString
      return blockedTabIDs.contains(raw) || blockedTabIDs.contains(raw.uppercased())
    }

    func isTabBlocked(_ tabIDString: String) -> Bool {
      let trimmed = tabIDString.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return false }
      return blockedTabIDs.contains(trimmed) || blockedTabIDs.contains(trimmed.uppercased())
    }

    private func markTabBlocked(_ tabIDString: String) {
      let trimmed = tabIDString.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return }
      blockedTabIDs.insert(trimmed)
      blockedTabIDs.insert(trimmed.uppercased())
      if let parsed = UUID(uuidString: trimmed) {
        blockedTabIDs.insert(parsed.uuidString)
        agentOwnedTabIDs.remove(parsed)
      }
    }

    /// Shows or raises the agent window without stealing keyboard focus or activating the app.
    func presentWithoutStealingFocus() {
      guard !isRevoked, !isClosed, presentsWindows else { return }
      window.orderFront(nil)
    }

    /// Immediately exits HTML fullscreen so web content can never conceal the Stop button.
    func enforceNoHTMLFullscreen() {
      guard !isClosed else { return }
      let fullscreenTabID = store.htmlFullscreenTabID
      if store.isHTMLFullscreen {
        store.exitHTMLFullscreen()
      }
      if let tabID = fullscreenTabID ?? store.session.selectedPage?.tab.id,
        engine.liveTabs.contains(tabID)
      {
        _ = engine.runtime.exitFullscreen(
          forTabID: tabID.uuidString, windowID: windowID, profileID: boundProfileID.uuidString)
      }
    }

    private func exitNativeFullscreenIfNeeded() {
      guard window.styleMask.contains(.fullScreen) else { return }
      window.toggleFullScreen(nil)
    }

    /// Enforces popup containment and URL policy for a newly created tab whose opener belongs to
    /// this session. Defers `discardTabID` to the next main-queue turn to respect Chromium's
    /// `TabStripModel` re-entrancy guard.
    @discardableResult
    func enforcePopupContainment(
      tabID: String, profileID: String, targetWindowID: String?, urlString: String? = nil
    ) -> Bool {
      guard !isRevoked, !isClosed,
        let parsedProfileID = UUID(uuidString: profileID),
        parsedProfileID == boundProfileID,
        targetWindowID == windowID
      else {
        markTabBlocked(tabID)
        deferDiscardTab(tabID)
        return false
      }
      if let urlString, !AgentWindowURLPolicy.isAllowedPopupURL(urlString) {
        markTabBlocked(tabID)
        deferDiscardTab(tabID)
        return false
      }
      if let parsedTabID = UUID(uuidString: tabID) {
        agentOwnedTabIDs.insert(parsedTabID)
      }
      return true
    }

    private func deferDiscardTab(_ tabID: String) {
      let runtime = events.runtime
      DispatchQueue.main.async {
        runtime.discardTabID(tabID)
      }
    }

    /// Immediately revokes this session, cancels all in-flight operations, tears down views,
    /// and closes the native window.
    func stop(reason: AgentStopReason) {
      revokeSessionState(reason: reason)
      teardownAndCloseWindow()
    }

    /// Ordered teardown for profile deletion (H5):
    /// 1) Revoke session & cancel active page operations immediately.
    /// 2) Drain Chromium tabs via `engine.prepareForProfileDeletion(profileID)` while window lives.
    /// 3) Dismantle views and close the native window.
    func prepareForProfileDeletion(_ profileID: UUID) async {
      guard profileID == boundProfileID else { return }
      revokeSessionState(reason: .profileDeleted)
      await engine.prepareForProfileDeletion(profileID)
      teardownAndCloseWindow()
    }

    private func revokeSessionState(reason: AgentStopReason) {
      guard !isRevoked else { return }
      isRevoked = true
      stopReason = reason
      cancelAllActiveOperations()
      let callback = onStopped
      onStopped = nil
      callback?(self, reason)
    }

    private func teardownAndCloseWindow() {
      guard !isClosed else { return }
      isClosed = true
      store.onHTMLFullscreenChanged = nil
      hostView.onStopRequested = nil
      hostView.dismantle()
      for observer in windowObservers {
        NotificationCenter.default.removeObserver(observer)
      }
      windowObservers.removeAll()
      if window.delegate === self {
        window.delegate = nil
      }
      if events.runtime.isWindowOpenID(windowID) {
        _ = events.runtime.closeWindowID(windowID)
      }
    }

    private func installRuntimeClientGuards(windowID: String) {
      guard let client = events.router.clients.first(where: { $0.windowID == windowID }) else {
        return
      }
      // C2: Suppress focus stealing on page self-focus / PiP Back-to-Tab requests.
      client.onTabActivationRequest = { [weak self] identity, _ in
        guard let self, !self.isRevoked, !self.isClosed,
          !self.isTabBlocked(identity),
          let tabID = UUID(uuidString: identity),
          self.engine.liveTabs.contains(tabID),
          self.events.runtime.windowID(forTabID: identity) == self.windowID
        else { return }
        self.store.selectPage(tabID)
      }

      // C2: Validate same-window popup URLs against AgentWindowURLPolicy before adoption.
      let engineNewTab = client.onNewTab
      client.onNewTab = { [weak self] identity, owner, address, opener, foreground in
        guard let self else { return }
        guard !self.isRevoked, !self.isClosed,
          !self.isTabBlocked(identity),
          let parsedProfile = UUID(uuidString: owner),
          parsedProfile == self.boundProfileID,
          AgentWindowURLPolicy.isAllowedPopupURL(address)
        else {
          self.markTabBlocked(identity)
          self.deferDiscardTab(identity)
          return
        }
        if let parsedTabID = UUID(uuidString: identity) {
          self.agentOwnedTabIDs.insert(parsedTabID)
        }
        engineNewTab?(identity, owner, address, opener, foreground)
      }

      // Extension surface & restricted redirect guards: never allow extension popups or
      // restricted/extension tab navigations (e.g. chrome-extension://, chrome://, vaults,
      // cloud metadata) to render inside an agent window.
      client.onExtensionPopup = { [weak self] payload in
        guard let self else { return }
        if self.engine.extensionPanel != nil {
          self.engine.extensionPanel = nil
        }
        let targetWindow = (payload["windowID"] as? String) ?? self.windowID
        self.events.runtime.closeExtensionPopup(forWindowID: targetWindow)
      }
      client.onExtensionPopupClosed = { [weak self] _ in
        if self?.engine.extensionPanel != nil {
          self?.engine.extensionPanel = nil
        }
      }
      client.onExtensionPopupSize = { _, _ in }

      let engineTabChanged = client.onTabChanged
      client.onTabChanged = { [weak self] identity, address, title, loading, back, forward in
        guard let self, !self.isRevoked, !self.isClosed else { return }
        if self.isTabBlocked(identity) {
          return
        }
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, !AgentWindowURLPolicy.isAllowedPopupURL(trimmed) {
          self.markTabBlocked(identity)
          if let tabID = UUID(uuidString: identity) {
            self.onDocumentNavigated?(tabID)
          }
          self.deferDiscardTab(identity)
          return
        }
        engineTabChanged?(identity, address, title, loading, back, forward)
      }

      // H4: Auto-dismiss JS dialogs and unrendered native prompts so the agent window never deadlocks.
      client.onJavaScriptDialogRequest = { [weak self] payload in
        guard let self, let id = payload["id"] as? String else { return }
        self.events.resolveJavaScriptDialog(
          id, windowID: self.windowID, accepted: false, input: nil)
      }
      client.onPrintRequest = { [weak self] payload in
        guard let self, let id = payload["id"] as? String else { return }
        self.events.resolvePrint(id, windowID: self.windowID, accepted: false)
      }
      client.onHTTPAuthRequest = { [weak self] payload in
        guard let self, let id = payload["id"] as? String,
          let tabID = payload["tabID"] as? String
        else { return }
        self.events.rejectHTTPAuth(id, tabID: tabID, windowID: self.windowID)
      }
      client.onExternalAppRequest = { [weak self] payload in
        guard let self, let id = payload["id"] as? String else { return }
        self.events.resolveExternalApp(id, windowID: self.windowID, accepted: false)
      }
      client.onWebShareRequest = { [weak self] payload in
        guard let self, let id = payload["id"] as? String else { return }
        self.events.resolveWebShare(id, windowID: self.windowID, outcome: .cancelled)
      }
      client.onDesktopCaptureRequest = { [weak self] payload in
        guard let self, let id = payload["id"] as? String else { return }
        self.events.resolveDesktopCapture(id, windowID: self.windowID, sourceID: nil)
      }
      client.onDeviceChooserEvent = { [weak self] payload in
        guard let self, let id = payload["id"] as? String,
          payload["kind"] as? String == "deviceChooserRequested"
        else { return }
        self.events.resolveDeviceChooser(id, windowID: self.windowID, optionID: nil)
      }
      client.onWebsiteMediaRequest = { [weak self] payload in
        guard let self, let id = payload["id"] as? String else { return }
        self.events.resolveMedia(id, windowID: self.windowID, accepted: false)
      }
      client.onInstallRequest = { [weak self] payload in
        guard let self, let id = payload["requestId"] as? String else { return }
        self.events.resolveInstall(id, windowID: self.windowID, accepted: false)
      }
    }

    func windowWillClose(_ notification: Notification) {
      stop(reason: .windowClosed)
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
      exitNativeFullscreenIfNeeded()
    }
  }

  @MainActor
  private final class AgentStopActionProxy {
    var handler: (() -> Void)?

    func invoke() {
      handler?()
    }
  }
#endif
