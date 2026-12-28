// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

@MainActor
final class MiniBrowserController {
  let store: BrowserStore
  let engine: BrowserEngine
  let window: NSWindow
  let destination: MiniDestinationSelection
  var target: BrowserStore { destination.target }
  private(set) var targetWindow: NSWindow
  let pageWindows: FullscreenPageWindows
  private(set) var htmlFullscreen: any HTMLFullscreenPresenting = HTMLFullscreenPresentation()
  private var windowPresenceObservers: WindowPresenceObservers?
  var profileID: UUID { destination.profileID }
  var destinationID: UUID? { destination.id }
  private var moved = false
  var onClosed: (() -> Void)?
  var onProfileChange: ((UUID, URL?) -> Bool)?

  init(
    events: BrowserRuntimeEvents, target: BrowserStore, targetWindow: NSWindow, url: URL?,
    destination: UUID? = nil, presentsWindow: Bool = true, showWindowOnInit: Bool = true,
    separatesFullscreenWindow: Bool = false,
    savePromptKinds: @escaping SavePromptKindsProvider = {
      SavePromptPreferences.browserWindowKinds()
    }
  ) throws {
    self.targetWindow = targetWindow
    let selected =
      target.session.spaces.first { $0.id == destination } ?? target.session.selectedSpace
    self.destination = MiniDestinationSelection(target: target, space: selected)
    let tabs = url.map { [BrowserTab(url: $0)] } ?? []
    let space = BrowserSpace(
      profileID: selected.profileID, name: selected.name,
      symbol: selected.symbol, tint: selected.tint, tabs: tabs)
    store = BrowserStore(
      session: try BrowserSession(
        profiles: target.session.profiles.filter { $0.id == selected.profileID },
        spaces: [space], selectedSpaceID: space.id))
    let id = UUID().uuidString
    try events.runtime.createWindowID(id)
    var initialized = false
    defer {
      if !initialized { _ = events.runtime.closeWindowID(id) }
    }
    guard let window = events.runtime.window(forID: id),
      let content = events.runtime.hostView(forWindowID: id)
    else { throw WorkspaceError.invalidState }
    self.window = window
    engine = try BrowserEngine(
      events: events, windowID: id, store: store, presentsNativePanels: presentsWindow,
      savePromptKinds: savePromptKinds)
    pageWindows = FullscreenPageWindows(store: store, engine: engine)
    let hosting = NSHostingView(
      rootView: Optional(MiniBrowserWindow(controller: self).shellLocalization()))
    hosting.frame = content.bounds
    hosting.autoresizingMask = [.width, .height]
    content.addSubview(hosting)
    NativeWindowPlacement.configure(window, as: .browser)
    window.title = PanelsL10n.string("Mini window")
    window.setContentSize(NSSize(width: 680, height: 520))
    window.minSize = NSSize(width: 440, height: 320)
    if presentsWindow {
      presentFullscreen(
        with: separatesFullscreenWindow
          ? HTMLFullscreenWindowController(host: pageWindows.host) : HTMLFullscreenPresentation())
    }
    windowPresenceObservers = WindowPresenceObservers(window: window, engine: engine)
    store.storeWithMoreTabs = { [weak self] in self?.target }
    engine.onClosed = { [weak self, weak hosting] _ in
      guard let self else { return }
      self.windowPresenceObservers?.stop()
      self.windowPresenceObservers = nil
      self.htmlFullscreen.detach()
      self.pageWindows.stop()
      self.window.endEditing(for: nil)
      _ = self.window.makeFirstResponder(nil)
      if let hosting { PrivateBrowserHost.retireHostingContent(hosting) }
      self.store.detachWindow()
      if !self.moved, let destinationID = self.destinationID,
        let tab = self.store.session.selectedSpace.selectedTab
          ?? self.store.session.closedTabs.last?.tab
      {
        _ = self.target.receiveMiniTab(
          tab, in: destinationID, profileID: self.profileID, archive: true)
      }
      self.onProfileChange = nil
      self.onClosed?()
      self.onClosed = nil
    }
    engine.reconcile()
    if presentsWindow {
      window.center()
      if showWindowOnInit {
        window.makeKeyAndOrderFront(nil)
      }
    }
    initialized = true
  }

  isolated deinit {
    windowPresenceObservers?.stop()
  }

  func presentFullscreen(with presentation: any HTMLFullscreenPresenting) {
    htmlFullscreen = presentation
    presentation.attach(to: window)
    presentation.onCloseRequest = { [weak self] in self?.requestClose() }
    store.bindHTMLFullscreen(presentation)
  }

  /// The page can ask whether to leave it, so the window can still be open when this returns.
  private func requestClose() {
    // Ordering out a key Mini would hand the keyboard to its parent and defer
    // the Mini's own beforeunload sheet until another click.
    engine.closeWindow(keepingFocus: window.isKeyWindow) { [weak self] in
      self.map { $0.engine.runtime.closeWindowID($0.engine.windowID) } ?? true
    }
  }

  /// How `command` ends the page's fullscreen. The close commands do that only while the page has
  /// its own window, because a Mini window does not answer them otherwise.
  func fullscreenExit(for command: BrowserMenuCommand) -> (() -> Void)? {
    let closesPageWindow =
      (command == .closeTab || command == .closeWindow) && htmlFullscreen.pageWindow != nil
    guard command == .fullScreen || closesPageWindow else { return nil }
    return MiniBrowserWindow.fullscreenExit(
      in: store, hasAttachedSheet: window.attachedSheet != nil)
  }

  /// Moves the destination to another window once the original one has closed.
  func retarget(to store: BrowserStore, window: NSWindow) {
    destination.target = store
    targetWindow = window
  }

  func chooseDestination(_ id: UUID) -> Bool {
    destination.select(id) { id in
      guard onProfileChange?(id, store.session.selectedSpace.selectedTab?.url) == true
      else { return false }
      moved = true
      engine.runtime.closeWindowID(engine.windowID)
      return true
    }
  }

  func openInSpace() {
    guard let destinationID, let tab = store.session.selectedSpace.selectedTab else { return }
    target.engine?.bringWindowBack()
    guard target.receiveMiniTab(tab, in: destinationID, profileID: profileID, archive: false)
    else { return }
    if let image = engine.favicons[tab.id], let newID = target.session.selectedSpace.selectedTabID {
      target.engine?.seedFavicon(image, for: newID)
    }
    // Reopening retains the profile, but loses document state including forms and scroll position.
    moved = true
    targetWindow.makeKeyAndOrderFront(nil)
    engine.runtime.closeWindowID(engine.windowID)
  }

  static func navigationURL(for input: String) -> URL? {
    NavigationInput.address(for: input)
  }

  func navigate(_ text: String) {
    guard let url = Self.navigationURL(for: text) else { return }
    if store.session.selectedPage == nil {
      store.perform(.open(url))
    } else {
      _ = engine.navigateCurrentPage(to: url)
    }
  }
}

/// The picker, Open in Space and close-time archive all resolve against the same live window.
@MainActor @Observable
final class MiniDestinationSelection {
  var target: BrowserStore
  let profileID: UUID
  private var preferredID: UUID

  init(target: BrowserStore, space: BrowserSpace) {
    self.target = target
    profileID = space.profileID
    preferredID = space.id
  }

  var id: UUID? {
    let spaces = target.session.spaces
    if spaces.contains(where: { $0.id == preferredID && $0.profileID == profileID }) {
      return preferredID
    }
    return spaces.first { $0.profileID == profileID }?.id
  }

  struct Choice: Identifiable {
    let id: UUID
    let profileID: UUID
    let label: String
  }

  var choices: [Choice] {
    let session = target.session
    let names = Dictionary(uniqueKeysWithValues: session.profiles.map { ($0.id, $0.name) })
    return session.spaces.compactMap { space in
      guard let profile = names[space.profileID] else { return nil }
      let label = space.name == profile ? space.name : "\(space.name) · \(profile)"
      return Choice(id: space.id, profileID: space.profileID, label: label)
    }
  }

  func select(_ requested: UUID, changeProfile: (UUID) -> Bool) -> Bool {
    guard let space = target.session.spaces.first(where: { $0.id == requested }) else {
      return false
    }
    // Switching profiles opens a new Mini. This one stays bound to its engine profile.
    guard space.profileID == profileID else { return changeProfile(requested) }
    preferredID = requested
    return true
  }
}

struct MiniBrowserWindow: View {
  let store: BrowserStore
  let engine: BrowserEngine?
  let destination: MiniDestinationSelection
  let onNavigate: (String) -> Void
  let onDestination: (UUID) -> Bool
  let onOpen: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var address: String

  init(controller: MiniBrowserController) {
    self.init(
      store: controller.store, engine: controller.engine,
      destination: controller.destination,
      onNavigate: { [weak controller] in controller?.navigate($0) },
      onDestination: { [weak controller] in controller?.chooseDestination($0) ?? false },
      onOpen: { [weak controller] in controller?.openInSpace() })
  }

  init(
    store: BrowserStore, engine: BrowserEngine?, destination: MiniDestinationSelection,
    onNavigate: @escaping (String) -> Void, onDestination: @escaping (UUID) -> Bool,
    onOpen: @escaping () -> Void
  ) {
    self.store = store
    self.engine = engine
    self.destination = destination
    self.onNavigate = onNavigate
    self.onDestination = onDestination
    self.onOpen = onOpen
    _address = State(
      initialValue: store.session.selectedSpace.selectedTab?.url.absoluteString ?? "")
  }

  var sheets: BrowserWindowSheets {
    BrowserWindowSheets(store: store, consentOnly: true)
  }

  static func fullscreenExit(in store: BrowserStore, hasAttachedSheet: Bool) -> (() -> Void)? {
    guard let tab = store.htmlFullscreenTabID, store.sheet == nil, !hasAttachedSheet else {
      return nil
    }
    return {
      guard store.htmlFullscreenTabID == tab, store.sheet == nil else { return }
      store.exitHTMLFullscreen()
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      if !store.htmlFullscreenFillsWindow {
        HStack {
          TextField(PanelsL10n.string("Enter address"), text: $address)
            .textFieldStyle(.roundedBorder)
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityLabel(PanelsL10n.string("Enter address"))
            .accessibilitySortPriority(2)
            .onSubmit { onNavigate(address) }
          let choices = destination.choices
          Picker(
            PanelsL10n.string("Space"),
            selection: Binding<UUID?>(
              get: { destination.id },
              set: { id in
                guard let id, let choice = choices.first(where: { $0.id == id }),
                  destination.target.session.spaces.contains(where: {
                    $0.id == id && $0.profileID == choice.profileID
                  })
                else { return }
                _ = onDestination(id)
              })
          ) {
            if destination.id == nil {
              Text(PanelsL10n.string("Space")).tag(nil as UUID?)
            }
            ForEach(choices) { choice in
              Text(choice.label).tag(Optional(choice.id))
            }
          }
          // The picker keeps its spoken label when hidden. Repeating it speaks “Space” twice.
          .labelsHidden()
          .accessibilitySortPriority(1)
          .frame(width: 130)
          Button(PanelsL10n.string("Open in Space"), action: onOpen)
            .disabled(destination.id == nil || store.session.selectedSpace.selectedTab == nil)
        }
        .focusSection()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(PanelsL10n.string("Mini window toolbar"))
        .accessibilityAddTraits(.isHeader)
        .padding(10)
        .background(Color(nsColor: .windowBackgroundColor))
        Divider()
      }
      ZStack {
        Color(nsColor: .textBackgroundColor)
        if let engine, let id = store.session.selectedSpace.selectedTabID, engine.pages[id] != nil {
          ChromiumPage(engine: engine, tabID: id)
            .overlay {
              if store.pageWindowTabID == id {
                PageInFullscreenPlaceholder(exit: store.exitHTMLFullscreen)
              }
            }
        } else {
          Text(PanelsL10n.string("Enter an address to get started"))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
        }
      }
      .overlay { BrowserToastOverlay(message: store.toast, reduceMotion: reduceMotion) }
    }
    .overlay(alignment: .top) {
      if store.htmlFullscreenFillsWindow, let tab = store.htmlFullscreenTabID {
        HTMLFullscreenHint(presented: store.htmlFullscreenPresented, exit: store.exitHTMLFullscreen)
          .id(tab)
      }
    }
    .onExitCommand(perform: Self.fullscreenExit(in: store, hasAttachedSheet: false))
    .modifier(sheets)
    .onChange(of: store.session.selectedSpace.selectedTab?.url) { _, url in
      if let url { address = url.absoluteString }
    }
  }
}
