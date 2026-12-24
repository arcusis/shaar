// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Observation
import SwiftUI

enum ProfileAccountSignInAccessibility {
  static var loadingLabel: String { SettingsL10n.string("Loading sign-in…") }

  static func loadingPageLabel(language: BrowserLanguage = .currentLaunchLanguage) -> String {
    BrowserLocalization.string("Loading sign-in page…", table: "Settings", language: language)
  }
}

/// Signs a profile in to, or out of, a provider account in a window that uses that
/// profile's own engine storage. The window keeps no tabs once it closes.
@MainActor
final class ProfileAccountSignIn {
  enum Purpose { case signIn, signOut }

  let store: BrowserStore
  let engine: BrowserEngine
  let window: NSWindow
  let provider: AccountProvider
  let profileID: UUID
  private let profile: BrowserProfile
  private let events: BrowserRuntimeEvents
  private let visible: Bool
  private var popups: [String: SignInPopup] = [:]
  private let purpose: Purpose
  private let presentation = ProfileAccountSignInPresentation()
  private var finished = false
  private var watcher: Task<Void, Never>?
  /// The pause between page polls. Tests shorten it so every poll runs on every test run.
  private let pollInterval: Duration
  var onFinished: ((ConnectedAccount?) -> Void)?

  init(
    events: BrowserRuntimeEvents, profile: BrowserProfile, provider: AccountProvider,
    purpose: Purpose, visible: Bool = true, option: AccountSignInOption? = nil,
    pollInterval: Duration = .milliseconds(500)
  ) throws {
    self.provider = provider
    self.pollInterval = pollInterval
    self.purpose = purpose
    self.profile = profile
    self.events = events
    self.visible = visible
    profileID = profile.id
    let entry = option.flatMap { $0.provider == provider ? $0 : nil } ?? .standard(for: provider)
    let url = purpose == .signIn ? entry.signInURL : provider.signOutURL
    let space = BrowserSpace(
      profileID: profile.id, name: provider.title, symbol: "person.crop.circle", tint: .ocean,
      tabs: [BrowserTab(url: url)])
    store = BrowserStore(
      session: try BrowserSession(profiles: [profile], spaces: [space], selectedSpaceID: space.id))
    let id = UUID().uuidString
    try events.runtime.createWindowID(id)
    let creationGuard = NativeWindowCreationGuard { _ = events.runtime.closeWindowID(id) }
    defer { creationGuard.closeIfUnowned() }
    guard let window = events.runtime.window(forID: id),
      let content = events.runtime.hostView(forWindowID: id)
    else { throw WorkspaceError.invalidState }
    self.window = window
    configureSignInWindowForFullScreenHost(window)
    engine = try BrowserEngine(
      events: events, windowID: id, store: store, savePromptKinds: { [] })
    engine.onUnhandledFileDrop = { _, _ in }
    let title = SettingsL10n.format(
      "Sign in to %@ for %@", .string(provider.title), .string(profile.name))
    let hostView = SignInWindowHostView(
      frame: content.bounds, store: store, engine: engine, presentation: presentation,
      title: title, cancel: { [weak self] in self?.cancel() })
    hostView.autoresizingMask = [.width, .height]
    content.addSubview(hostView)
    window.title = SettingsL10n.format("%@ sign-in", .string(provider.title))
    window.setContentSize(NSSize(width: 520, height: 680))
    window.minSize = NSSize(width: 420, height: 520)
    engine.onClosed = { [weak self] _ in self?.finish(nil) }
    engine.reconcile()
    if purpose == .signIn && visible {
      window.center()
      window.makeKeyAndOrderFront(nil)
    }
    watcher = Task { [weak self] in await self?.watch() }
    creationGuard.transferToOwner()
  }

  /// Polls the page until the provider reports a finished sign-in, or until sign-out has loaded.
  private func watch() async {
    for poll in 0..<(purpose == .signIn ? 1_200 : 30) {
      do { try await Task.sleep(for: pollInterval) } catch { return }
      guard !finished else { return }
      if purpose == .signOut {
        // Sign-out pages clear cookies while they load and then redirect; give them two seconds.
        let loaded = !engine.pages.isEmpty && engine.pages.values.allSatisfy { !$0.loading }
        if loaded && poll >= 4 { return finish(nil) }
        continue
      }
      for surface in [(store, engine)] + popups.values.map({ ($0.store, $0.engine) }) {
        for tab in surface.0.session.selectedSpace.tabs {
          guard !finished, !Task.isCancelled else { return }
          switch provider {
          case .google: await watchGoogle(tab, engine: surface.1)
          case .microsoft, .apple: await watchAccount(tab)
          }
        }
      }
    }
    finish(nil)
  }

  private func watchGoogle(_ tab: BrowserTab, engine: BrowserEngine) async {
    let url = tab.url
    if provider.isSignedInPage(url), !presentation.readsAccountList {
      presentation.readsAccountList = true
      if !engine.navigateCurrentPage(to: GoogleAccountList.url) {
        presentation.readsAccountList = false
      }
    } else if url.host() == GoogleAccountList.url.host(),
      url.path() == GoogleAccountList.url.path(),
      let body = await evaluate(GoogleAccountList.readScript, tab: tab.id),
      let accounts = GoogleAccountList.accounts(fromBody: body)
    {
      if var account = accounts.first {
        if account.photoData == nil {
          account.photoData = await readPhoto(account.photoURL, tab: tab.id)
        }
        guard !finished else { return }
        return finish(account)
      }
      // Google left sign-in without a session; return to sign-in instead of showing the raw list.
      if engine.navigateCurrentPage(to: provider.signInURL) {
        presentation.readsAccountList = false
      }
    }
  }

  /// Federated redirects and MFA stay untouched. Only signed-in provider account UI can
  /// establish the primary account; a typed address or a login hint cannot complete the flow.
  private func watchAccount(_ tab: BrowserTab) async {
    if provider.isSignedInPage(tab.url) {
      if let body = await evaluate(SessionAccountPage.readScript(for: provider), tab: tab.id),
        var account = SessionAccountPage.account(from: body, provider: provider)
      {
        if account.photoData == nil {
          account.photoData = await readPhoto(
            SessionAccountPage.photoSource(from: body, provider: provider), tab: tab.id)
        }
        guard !finished else { return }
        finish(account)
      }
      return
    }
  }

  private func evaluate(_ script: String, tab: UUID) async -> String? {
    let json = await AccountSignInEvaluation.evaluate { completion in
      engine.runtime.evaluate(inTabID: tab.uuidString, script: script) { completion($0) }
    }
    guard let data = json?.data(using: .utf8) else { return nil }
    return try? JSONDecoder().decode(String.self, from: data)
  }

  /// Reads a bounded thumbnail using the profile's browser session, never the system cookie jar.
  private func readPhoto(_ url: URL?, tab: UUID) async -> Data? {
    guard let url, let script = SessionAccountPage.photoScript(url: url) else { return nil }
    for _ in 0..<12 {
      guard !finished, !Task.isCancelled else { return nil }
      if let result = await evaluate(script, tab: tab) {
        if result == "unavailable" { return nil }
        if let data = SessionAccountPage.photoData(from: result) { return data }
      }
      do { try await Task.sleep(for: .milliseconds(100)) } catch { return nil }
    }
    return nil
  }

  /// Chromium asks before it attaches the popup tab. A disposable host keeps opener, cookies,
  /// MFA and postMessage intact without adding an unfinished profile to the saved catalog.
  func requestedWindow(type: String, userGesture: Bool) -> String? {
    guard !finished, purpose == .signIn, ["normal", "popup"].contains(type) else { return nil }
    do {
      let popup = try SignInPopup(
        events: events, profile: profile, presentation: presentation,
        cancel: { [weak self] in
          self?.cancel()
        })
      popup.mayTakeKeyboard = userGesture
      let id = popup.engine.windowID
      popups[id] = popup
      popup.engine.onClosed = { [weak self] _ in self?.popups[id] = nil }
      DispatchQueue.main.async { [weak self, weak popup] in
        guard let self, let popup, self.popups[id] === popup else { return }
        popup.engine.reconcile()
        if self.visible { popup.window.showForPage(givingKeyboard: userGesture) }
      }
      return id
    } catch { return nil }
  }

  func ownsWindow(_ id: String) -> Bool {
    !finished && (id == engine.windowID || popups[id] != nil)
  }

  func owns(_ window: NSWindow) -> Bool { windowID(of: window) != nil }

  /// Closes a window that the sign-in page opened, or ends the flow with its own window.
  func close(_ window: NSWindow) {
    guard let id = windowID(of: window) else { return }
    if id == engine.windowID { cancel() } else { engine.runtime.closeWindowID(id) }
  }

  private func windowID(of window: NSWindow) -> String? {
    windowIDs.first { engine.runtime.window(forID: $0) === window }
  }

  var windowIDs: Set<String> {
    finished ? [] : Set(popups.keys).union([engine.windowID])
  }

  func showWindow(_ id: String, active: Bool) {
    guard visible, !finished, let popup = popups[id] else { return }
    popup.window.showForPage(givingKeyboard: active && popup.mayTakeKeyboard)
  }

  /// Abandons the flow, as the window's own Cancel button does.
  func cancel() { finish(nil) }

  private func finish(_ account: ConnectedAccount?) {
    guard !finished else { return }
    finished = true
    watcher?.cancel()
    for id in Array(popups.keys) { engine.runtime.closeWindowID(id) }
    popups.removeAll()
    engine.runtime.closeWindowID(engine.windowID)
    onFinished?(account)
  }
}

enum AccountSignInEvaluation {
  typealias Completion = @Sendable (String?) -> Void
  typealias Start = @MainActor (@escaping Completion) -> Void

  @MainActor
  static func evaluate(start: Start) async -> String? {
    let completion = CancellableContinuation<String?, Never>()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        completion.install(continuation)
        guard !Task.isCancelled else {
          completion.resume(returning: nil)
          return
        }
        start { completion.resume(returning: $0) }
      }
    } onCancel: {
      completion.resume(returning: nil)
    }
  }
}

@MainActor
private final class SignInPopup {
  let store: BrowserStore
  let engine: BrowserEngine
  let window: NSWindow
  /// False when a page opened it without a user gesture.
  var mayTakeKeyboard = true

  init(
    events: BrowserRuntimeEvents, profile: BrowserProfile,
    presentation: ProfileAccountSignInPresentation, cancel: @escaping () -> Void
  ) throws {
    let space = BrowserSpace(
      profileID: profile.id, name: profile.name, symbol: "person", tint: .ocean)
    store = BrowserStore(
      session: try BrowserSession(
        profiles: [profile], spaces: [space], selectedSpaceID: space.id))
    let id = UUID().uuidString
    try events.runtime.createWindowID(id)
    let creationGuard = NativeWindowCreationGuard { _ = events.runtime.closeWindowID(id) }
    defer { creationGuard.closeIfUnowned() }
    guard let window = events.runtime.window(forID: id),
      let content = events.runtime.hostView(forWindowID: id)
    else { throw WorkspaceError.invalidState }
    self.window = window
    configureSignInWindowForFullScreenHost(window)
    engine = try BrowserEngine(
      events: events, windowID: id, store: store, savePromptKinds: { [] })
    engine.onUnhandledFileDrop = { _, _ in }
    let hostView = SignInWindowHostView(
      frame: content.bounds, store: store, engine: engine, presentation: presentation,
      title: profile.name, cancel: cancel)
    hostView.autoresizingMask = [.width, .height]
    content.addSubview(hostView)
    window.setContentSize(NSSize(width: 520, height: 680))
    creationGuard.transferToOwner()
  }
}

/// Keep auth windows in the active full-screen Space instead of creating a new Space.
@MainActor
private func configureSignInWindowForFullScreenHost(_ window: NSWindow) {
  window.collectionBehavior = [.fullScreenAuxiliary]
}

/// Google answers a plain visit to its account list with a 400 page, so the page stays covered
/// from that request until the window closes or sign-in starts over.
@MainActor @Observable
private final class ProfileAccountSignInPresentation {
  var readsAccountList = false
}

/// Hosts the sign-in header bar and Chromium page as AppKit siblings so Chromium's
/// RenderWidgetHostViewCocoa never sits inside a SwiftUI NSHostingView responder chain.
@MainActor
private final class SignInWindowHostView: NSView {
  private static let headerHeight: CGFloat = 45

  private let store: BrowserStore
  private let engine: BrowserEngine
  private let presentation: ProfileAccountSignInPresentation
  private let headerHosting: NSView
  private let pageContainer = ChromiumPageContainerView()
  private let overlayHosting: NSView
  private var observationActive = true

  init(
    frame: NSRect, store: BrowserStore, engine: BrowserEngine,
    presentation: ProfileAccountSignInPresentation, title: String, cancel: @escaping () -> Void
  ) {
    self.store = store
    self.engine = engine
    self.presentation = presentation
    headerHosting = NSHostingView(
      rootView: ProfileAccountSignInHeaderView(store: store, title: title, cancel: cancel)
        .settingsLocalization())
    overlayHosting = NSHostingView(
      rootView: ProfileAccountSignInOverlayView(presentation: presentation)
        .settingsLocalization())
    super.init(frame: frame)
    addSubview(pageContainer)
    addSubview(overlayHosting)
    addSubview(headerHosting)
    layoutRegions()
    observeState()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    if newWindow == nil {
      observationActive = false
      pageContainer.dismantle()
    }
  }

  override func layout() {
    super.layout()
    layoutRegions()
  }

  private func layoutRegions() {
    let headerY = max(0, bounds.height - Self.headerHeight)
    headerHosting.frame = NSRect(
      x: 0, y: headerY, width: bounds.width, height: min(Self.headerHeight, bounds.height))
    let bodyFrame = NSRect(x: 0, y: 0, width: bounds.width, height: headerY)
    pageContainer.frame = bodyFrame
    overlayHosting.frame = bodyFrame
  }

  private func observeState() {
    guard observationActive else { return }
    withObservationTracking {
      let tabID = store.session.selectedSpace.selectedTabID
      let hasPage = tabID.map { engine.pages[$0] != nil } ?? false
      let liveTabs = engine.liveTabs
      let cover = presentation.readsAccountList
      if !cover, let tabID, hasPage {
        overlayHosting.isHidden = true
        pageContainer.isHidden = false
        pageContainer.offerKeyboard = { [weak engine] in engine?.takeFreeKeyboard(for: tabID) }
        if pageContainer.select(
          engine.runtime.view(forTabID: tabID.uuidString), tabID: tabID, liveTabs: liveTabs)
        {
          engine.focusPage(tabID)
        }
      } else {
        pageContainer.isHidden = true
        overlayHosting.isHidden = false
      }
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        self?.observeState()
      }
    }
  }
}

private struct ProfileAccountSignInHeaderView: View {
  let store: BrowserStore
  let title: String
  let cancel: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Image(systemName: "lock.fill").foregroundStyle(.secondary)
        Text(store.session.selectedPage?.tab.url.host() ?? "").lineLimit(1)
        Spacer()
        Text(title).font(.callout).foregroundStyle(.secondary).lineLimit(1)
        Button(SettingsL10n.string("Cancel"), role: .cancel, action: cancel)
      }
      .padding(10)
      .background(Color(nsColor: .windowBackgroundColor))
      Divider()
    }
  }
}

private struct ProfileAccountSignInOverlayView: View {
  let presentation: ProfileAccountSignInPresentation

  var body: some View {
    ZStack {
      Color(nsColor: .textBackgroundColor)
      if presentation.readsAccountList {
        ProgressView(SettingsL10n.string("Finishing sign-in…"))
      } else {
        ProgressView()
          .accessibilityLabel(ProfileAccountSignInAccessibility.loadingPageLabel())
      }
    }
  }
}
