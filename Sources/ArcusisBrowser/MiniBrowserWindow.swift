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
  private(set) var target: BrowserStore
  private(set) var targetWindow: NSWindow
  let pageWindows: FullscreenPageWindows
  private(set) var htmlFullscreen: any HTMLFullscreenPresenting = HTMLFullscreenPresentation()
  private var windowPresenceObservers: WindowPresenceObservers?
  let profileID: UUID
  var destinationID: UUID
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
    self.target = target
    self.targetWindow = targetWindow
    let selected =
      target.session.spaces.first { $0.id == destination } ?? target.session.selectedSpace
    profileID = selected.profileID
    destinationID = selected.id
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
    let hosting = NSHostingView(rootView: MiniBrowserWindow(controller: self).shellLocalization())
    hosting.frame = content.bounds
    hosting.autoresizingMask = [.width, .height]
    content.addSubview(hosting)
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
    engine.onClosed = { [weak self] _ in
      guard let self else { return }
      self.windowPresenceObservers?.stop()
      self.windowPresenceObservers = nil
      self.htmlFullscreen.detach()
      self.pageWindows.stop()
      self.store.onHTMLFullscreenChanged = nil
      if !self.moved,
        let tab = self.store.session.selectedSpace.selectedTab
          ?? self.store.session.closedTabs.last?.tab
      {
        _ = self.target.receiveMiniTab(
          tab, in: self.destinationID, profileID: self.profileID, archive: true)
      }
      self.onClosed?()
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
    engine.closeWindow { [weak self] in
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

  var destinations: [BrowserSpace] {
    target.session.spaces
  }

  /// Moves the destination to another window once the original one has closed.
  func retarget(to store: BrowserStore, window: NSWindow) {
    target = store
    targetWindow = window
    let spaces = store.session.spaces
    if !spaces.contains(where: { $0.id == destinationID }),
      let replacement = spaces.first(where: { $0.profileID == profileID })
    {
      destinationID = replacement.id
    }
  }

  func chooseDestination(_ id: UUID) -> Bool {
    guard let space = target.session.spaces.first(where: { $0.id == id }) else { return false }
    if space.profileID == profileID {
      destinationID = id
      return true
    }
    if onProfileChange?(id, store.session.selectedSpace.selectedTab?.url) == true {
      moved = true
      engine.runtime.closeWindowID(engine.windowID)
      return true
    }
    return false
  }

  func openInSpace() {
    guard let tab = store.session.selectedSpace.selectedTab,
      target.receiveMiniTab(tab, in: destinationID, profileID: profileID, archive: false)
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

struct MiniDestinationSelection {
  private(set) var id: UUID

  mutating func select(_ requested: UUID, route: (UUID) -> Bool) {
    if route(requested) { id = requested }
  }
}

struct MiniBrowserWindow: View {
  let store: BrowserStore
  let engine: BrowserEngine?
  let destinations: [BrowserSpace]
  let onNavigate: (String) -> Void
  let onDestination: (UUID) -> Bool
  let onOpen: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var address: String
  @State private var destination: MiniDestinationSelection

  init(controller: MiniBrowserController) {
    self.init(
      store: controller.store, engine: controller.engine,
      destinations: controller.destinations, destination: controller.destinationID,
      onNavigate: { [weak controller] in controller?.navigate($0) },
      onDestination: { [weak controller] in controller?.chooseDestination($0) ?? false },
      onOpen: { [weak controller] in controller?.openInSpace() })
  }

  init(
    store: BrowserStore, engine: BrowserEngine?, destinations: [BrowserSpace], destination: UUID,
    onNavigate: @escaping (String) -> Void, onDestination: @escaping (UUID) -> Bool,
    onOpen: @escaping () -> Void
  ) {
    self.store = store
    self.engine = engine
    self.destinations = destinations
    self.onNavigate = onNavigate
    self.onDestination = onDestination
    self.onOpen = onOpen
    _destination = State(initialValue: MiniDestinationSelection(id: destination))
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
          Picker(
            PanelsL10n.string("Space"),
            selection: Binding(
              get: { destination.id },
              set: { destination.select($0, route: onDestination) })
          ) {
            ForEach(destinations) { space in
              Text(space.name).tag(space.id)
            }
          }
          // The picker keeps its spoken label when hidden. Repeating it speaks “Space” twice.
          .labelsHidden()
          .accessibilitySortPriority(1)
          .frame(width: 130)
          Button(PanelsL10n.string("Open in Space"), action: onOpen)
            .disabled(store.session.selectedSpace.selectedTab == nil)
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
