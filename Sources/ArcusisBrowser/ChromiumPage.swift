// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import SwiftUI
import WebKit

@MainActor
struct ChromiumPageContextMenuActions {
  var canGoBack: () -> Bool = { false }
  var goBack: () -> Void = {}
  var canGoForward: () -> Bool = { false }
  var goForward: () -> Void = {}
  var canReload: () -> Bool = { false }
  var reload: () -> Void = {}
  var currentURL: () -> URL? = { nil }
  var copyURL: (URL) -> Void = { _ in }
  var canInspect: () -> Bool = { false }
  var inspect: () -> Void = {}
  var canPrint: () -> Bool = { false }
  var printPage: () -> Void = {}
  var focusPage: () -> Void = {}
  var pageContext: (NSView) -> PageContextActions? = { _ in nil }
}

struct ChromiumPage: NSViewRepresentable {
  let engine: BrowserEngine
  let tabID: UUID
  var autofocus = true
  /// A tab keeps its place when it changes its engine. SwiftUI then replaces the page's view only
  /// because this value is another one.
  var isInWebKit = false
  var isNativeFile = false

  func makeNSView(context: Context) -> ChromiumPageContainerView {
    ChromiumPageContainerView()
  }

  func updateNSView(_ container: ChromiumPageContainerView, context: Context) {
    container.configureActions(engine: engine, tabID: tabID)
    // A live view can precede its first page state. A tab awaiting transfer still belongs elsewhere.
    let shownTabs = engine.shownTabs
    let page = shownTabs.contains(tabID) ? engine.engineView(of: tabID) : nil
    if container.select(page, tabID: tabID, liveTabs: shownTabs), autofocus {
      engine.focusPage(tabID)
    }
  }

  static func dismantleNSView(_ view: ChromiumPageContainerView, coordinator: ()) {
    view.dismantle()
  }

  #if !SHAAR_APPSTORE
    static func contextMenuActions(
      engine: BrowserEngine, tabID: UUID, pasteboard: NSPasteboard = .general,
      zermReadAloud: ZermReadAloudService = .live
    ) -> ChromiumPageContextMenuActions {
      buildContextMenuActions(
        engine: engine, tabID: tabID, pasteboard: pasteboard,
        makePageContext: { engine, source in
          PageContextActions(
            engine: engine, tabID: tabID, source: source, pasteboard: pasteboard,
            zermReadAloud: zermReadAloud)
        })
    }
  #else
    static func contextMenuActions(
      engine: BrowserEngine, tabID: UUID, pasteboard: NSPasteboard = .general
    ) -> ChromiumPageContextMenuActions {
      buildContextMenuActions(
        engine: engine, tabID: tabID, pasteboard: pasteboard,
        makePageContext: { engine, source in
          PageContextActions(
            engine: engine, tabID: tabID, source: source, pasteboard: pasteboard)
        })
    }
  #endif

  private static func buildContextMenuActions(
    engine: BrowserEngine, tabID: UUID, pasteboard: NSPasteboard,
    makePageContext: @escaping @MainActor (BrowserEngine, NSView) -> PageContextActions?
  ) -> ChromiumPageContextMenuActions {
    ChromiumPageContextMenuActions(
      canGoBack: { [weak engine] in engine?.pages[tabID]?.canGoBack == true },
      goBack: { [weak engine] in engine?.goBack(tabID) },
      canGoForward: { [weak engine] in engine?.pages[tabID]?.canGoForward == true },
      goForward: { [weak engine] in engine?.goForward(tabID) },
      canReload: { [weak engine] in
        guard let engine else { return false }
        return engine.store?.canReloadTab(tabID) ?? engine.liveTabs.contains(tabID)
      },
      reload: { [weak engine] in
        guard let engine else { return }
        _ = engine.store?.reloadTab(tabID)
      },
      currentURL: { [weak engine] in
        engine?.store?.session.page(forTabID: tabID)?.tab.url
      },
      copyURL: { [weak engine] url in
        guard BrowserStore.canCopyURL(url) else { return }
        if let store = engine?.store {
          _ = store.copyURL(url, to: pasteboard)
        } else {
          pasteboard.clearContents()
          pasteboard.setString(CleanLink.clean(url).absoluteString, forType: .string)
        }
      },
      canInspect: { [weak engine] in
        guard let engine else { return false }
        return !engine.isClosed && engine.liveTabs.contains(tabID)
      },
      inspect: { [weak engine] in
        _ = engine?.openChromiumDeveloperTools(for: tabID)
      },
      canPrint: { [weak engine] in
        guard let engine,
          let runtime = engine.runtime as? ARCShaarRuntime
        else { return false }
        return !engine.isClosed && engine.liveTabs.contains(tabID)
          && runtime.supportsNativePrint()
          && engine.store?.session.selectedPage?.tab.id == tabID
          && engine.store?.session.profileID(forTabID: tabID) != nil
      },
      printPage: { [weak engine] in
        guard let engine,
          let runtime = engine.runtime as? ARCShaarRuntime,
          let profileID = engine.store?.session.profileID(forTabID: tabID)
        else { return }
        _ = runtime.printTabID(
          tabID.uuidString, windowID: engine.windowID, profileID: profileID.uuidString)
      },
      focusPage: { [weak engine] in engine?.focusPage(tabID) },
      pageContext: { [weak engine] source in
        guard let engine else { return nil }
        return makePageContext(engine, source)
      }
    )
  }
}

final class ChromiumPageContainerView: NSView {
  /// Containers on screen. During split animations an outgoing container can briefly hold a
  /// page that a newer container also shows; on teardown the page is handed back.
  private static let live = NSHashTable<ChromiumPageContainerView>.weakObjects()
  private static var nextSelectionOrder: UInt64 = 0

  /// The containers that show a page in a window of its own (#4094). While a page is lent, no other
  /// container may mount it, so an update of the browser window cannot take it back.
  private static let borrowers = NSMapTable<NSUUID, ChromiumPageContainerView>.strongToWeakObjects()

  /// Moves a page into `borrower` until `returnPage` gives it back.
  static func lend(_ page: NSView, tabID: UUID, to borrower: ChromiumPageContainerView) {
    let home = latestLiveContainer(for: tabID)
    borrowers.setObject(borrower, forKey: tabID as NSUUID)
    borrower.contextMenuActions = home?.contextMenuActions
    borrower.offerKeyboard = home?.offerKeyboard
    borrower.select(page, tabID: tabID, liveTabs: [tabID])
    home?.forgetLentPage(tabID)
  }

  /// Gives a lent page to the newest container that shows its tab. Without one, the page waits
  /// outside of any window until its tab is selected again.
  static func returnPage(tabID: UUID) {
    guard let borrower = borrowers.object(forKey: tabID as NSUUID) else { return }
    borrowers.removeObject(forKey: tabID as NSUUID)
    let page = borrower.pageView
    live.remove(borrower)
    if let page, let home = latestLiveContainer(for: tabID) {
      home.select(
        page, tabID: tabID, liveTabs: Set(home.retainedPages.keys).union([tabID]))
    }
    borrower.dismantle()
  }

  static func isLent(_ tabID: UUID) -> Bool {
    borrowers.object(forKey: tabID as NSUUID) != nil
  }

  static func restoreSelectedPage(_ page: NSView, tabID: UUID, in window: NSWindow) -> Bool {
    if let borrower = borrowers.object(forKey: tabID as NSUUID) {
      borrower.select(page, tabID: tabID, liveTabs: [tabID])
      return page.superview === borrower
    }
    guard
      let target = live.allObjects
        .filter({ $0.shownTabID == tabID && $0.window === window })
        .max(by: { $0.selectionOrder < $1.selectionOrder })
    else { return false }
    _ = target.select(
      page, tabID: tabID, liveTabs: Set(target.retainedPages.keys).union([tabID]))
    page.isHidden = false
    return page.superview === target && page.window === window
  }

  static func latestLiveContainer(for tabID: UUID) -> ChromiumPageContainerView? {
    live.allObjects
      .filter { $0.shownTabID == tabID }
      .max { $0.selectionOrder < $1.selectionOrder }
  }

  /// The tab whose page or docked developer tools contain `view`.
  static func tabID(under view: NSView) -> UUID? {
    sequence(first: view, next: \.superview).lazy
      .compactMap { $0 as? ChromiumPageContainerView }.first?.shownTabID
  }

  static func dockedToolsHaveKeyboard(for tabID: UUID) -> Bool {
    guard let container = latestLiveContainer(for: tabID), let page = container.pageView,
      let responder = container.window?.firstResponder as? NSView
    else { return false }
    return responder.isDescendant(of: container) && !responder.isDescendant(of: page)
  }

  private(set) weak var pageView: NSView?
  private var retainedPages: [UUID: NSView] = [:]
  private var recentTabs: [UUID] = []
  private var displayObservers: [NSObjectProtocol] = []
  private var shownTabID: UUID?
  private var selectionOrder: UInt64 = 0
  private var rightClickMonitor: Any?
  private var menuTrackingObserver: NSObjectProtocol?
  // Remember a callback even on builds that omit Objective-C protocol metadata.
  private weak var nativeMenuPage: NSView?
  private var pendingFallbackContextMenuTask: Task<Void, Never>?
  var contextMenuActions: ChromiumPageContextMenuActions?
  /// Called when the window comes into use and when the page enters it.
  var offerKeyboard: (() -> Void)?
  private var keyObserver: NSObjectProtocol?
  private weak var actionsEngine: BrowserEngine?
  private var actionsTabID: UUID?

  func configureActions(engine: BrowserEngine, tabID: UUID) {
    guard actionsTabID != tabID || actionsEngine !== engine else { return }
    actionsEngine = engine
    actionsTabID = tabID
    contextMenuActions = ChromiumPage.contextMenuActions(engine: engine, tabID: tabID)
    offerKeyboard = { [weak engine] in engine?.takeFreeKeyboard(for: tabID) }
  }

  override var preservesContentDuringLiveResize: Bool { false }

  override func makeBackingLayer() -> CALayer {
    let layer = super.makeBackingLayer()
    let disabled = NSNull()
    layer.actions = [
      "bounds": disabled, "position": disabled, "frame": disabled,
      "contents": disabled, "sublayers": disabled,
    ]
    return layer
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    layerContentsPlacement = .topLeft
    wantsLayer = true
    applyAppearanceBackground()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  isolated deinit {
    if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
    displayObservers.forEach(NotificationCenter.default.removeObserver)
    teardownRightClickMonitor()
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    teardownRightClickMonitor()
    observeWindowInUse()
    displayObservers.forEach(NotificationCenter.default.removeObserver)
    displayObservers.removeAll()
    guard let window else { return }
    for name in [
      NSWindow.didChangeBackingPropertiesNotification, NSWindow.didChangeScreenNotification,
    ] {
      displayObservers.append(
        NotificationCenter.default.addObserver(
          forName: name, object: window, queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated { self?.applyAppearanceBackground() }
        })
    }
    applyAppearanceBackground()
    // Chromium may present and dismiss its native menu before the fallback timer fires.
    menuTrackingObserver = NotificationCenter.default.addObserver(
      forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.pendingFallbackContextMenuTask?.cancel() }
    }
    rightClickMonitor = NSEvent.addLocalMonitorForEvents(
      matching: [.rightMouseDown, .leftMouseDown]
    ) { [weak self] event in
      self?.handlePotentialContextMenuClick(event)
      return event
    }
  }

  private func observeWindowInUse() {
    if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
    keyObserver = window.map { window in
      NotificationCenter.default.addObserver(
        forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.offerKeyboard?() }
      }
    }
    offerKeyboard?()
  }

  private func teardownRightClickMonitor() {
    pendingFallbackContextMenuTask?.cancel()
    pendingFallbackContextMenuTask = nil
    if let observer = menuTrackingObserver {
      NotificationCenter.default.removeObserver(observer)
      menuTrackingObserver = nil
    }
    if let monitor = rightClickMonitor {
      NSEvent.removeMonitor(monitor)
      rightClickMonitor = nil
    }
  }

  /// The patched engine registers this protocol at load time, before even an editable
  /// or subframe click, where Chromium intentionally skips the extension callback.
  func usesFallbackMenu(
    for page: NSView, lookup: (String) -> Protocol? = NSProtocolFromString
  ) -> Bool {
    !(page is WKWebView) && !(page is NativeFilePageHostView) && nativeMenuPage !== page
      && lookup("ShaarPageMenuExtension") == nil
  }

  private func handlePotentialContextMenuClick(_ event: NSEvent) {
    let isContextClick =
      event.type == .rightMouseDown
      || (event.type == .leftMouseDown
        && event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.control))
    pendingFallbackContextMenuTask?.cancel()
    pendingFallbackContextMenuTask = nil
    guard isContextClick, let hostWindow = window,
      event.window === hostWindow, hostWindow.isVisible, hostWindow.attachedSheet == nil,
      let pageView, !pageView.isHiddenOrHasHiddenAncestor, pageView.superview === self,
      let hit = hostWindow.contentView?.hitTest(event.locationInWindow),
      hit === pageView || hit.isDescendant(of: pageView),
      let actions = contextMenuActions
    else { return }

    let point = pageView.convert(event.locationInWindow, from: nil)
    let bounds = pageView.bounds
    guard bounds.contains(point), bounds.width > 0, bounds.height > 0 else { return }
    let x = (point.x - bounds.minX) / bounds.width
    let y = (pageView.isFlipped ? point.y - bounds.minY : bounds.maxY - point.y) / bounds.height
    let tab = shownTabID
    let document = actions.currentURL()
    // Resolve split focus before handing the click to either menu implementation.
    let context = actions.pageContext(pageView)
    guard usesFallbackMenu(for: pageView) else { return }
    context?.watchClick()
    pendingFallbackContextMenuTask = Task { @MainActor [weak self, weak pageView] in
      try? await Task.sleep(for: .milliseconds(70))
      guard !Task.isCancelled, let self, let pageView,
        self.pageView === pageView, self.shownTabID == tab,
        actions.currentURL() == document, RunLoop.main.currentMode != .eventTracking
      else { return }
      let menu = NSMenu()
      menu.autoenablesItems = false
      if let context, !(await context.populate(menu, x: x, y: y)) {
        return
      }
      guard !Task.isCancelled, self.window === hostWindow, hostWindow.isKeyWindow,
        hostWindow.isVisible, hostWindow.attachedSheet == nil, self.pageView === pageView,
        self.shownTabID == tab, actions.currentURL() == document,
        pageView.superview === self, !pageView.isHiddenOrHasHiddenAncestor,
        RunLoop.main.currentMode != .eventTracking
      else { return }
      self.focusForMenu(pageView)
      guard self.makeContextMenu(menu) != nil else { return }
      self.pendingFallbackContextMenuTask = nil
      NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
  }

  private func focusForMenu(_ page: NSView) {
    guard let window, window.isKeyWindow, window.attachedSheet == nil,
      (window.firstResponder as? NSView)?.isDescendant(of: page) != true
    else { return }
    contextMenuActions?.focusPage()
  }

  /// Called synchronously by the detached Chromium menu before tracking begins.
  /// Only the owning page can supply commands. The native model retains all original indices.
  @objc(shaarExtendPageMenu:fromView:withContext:)
  func extendPageMenu(_ menu: NSMenu, from source: NSView, context value: [String: Any]) {
    guard let pageView, let tab = shownTabID, pageView.superview === self,
      source === pageView || source.isDescendant(of: pageView),
      !source.isHiddenOrHasHiddenAncestor
    else { return }
    pendingFallbackContextMenuTask?.cancel()
    pendingFallbackContextMenuTask = nil
    MenuDirection.apply(to: menu)
    guard let actions = contextMenuActions, let page = actions.currentURL(),
      value["editable"] as? Bool == false, let hit = PageContextHit(value: value, page: page),
      let context = actions.pageContext(pageView), context.isCurrent
    else { return }
    nativeMenuPage = pageView
    focusForMenu(pageView)
    context.append(hit, to: menu) { [weak self, weak pageView, weak source] in
      guard let self, let pageView, let source else { return false }
      return self.shownTabID == tab && self.pageView === pageView && pageView.superview === self
        && (source === pageView || source.isDescendant(of: pageView))
        && !source.isHiddenOrHasHiddenAncestor
    }
  }

  /// AppKit fallback context menu for unattached or exposed container views.
  /// Live webpage right-clicks also fall back to this menu when Chromium's
  /// `RenderViewContextMenuMacCocoa` does not present a menu (e.g. pre-engine-58).
  override func menu(for event: NSEvent) -> NSMenu? {
    makeContextMenu()
  }

  func makeContextMenu(_ menu: NSMenu = NSMenu()) -> NSMenu? {
    guard let actions = contextMenuActions else { return nil }
    menu.autoenablesItems = false

    let backItem = NSMenuItem(
      title: ShellL10n.string("Back"), action: #selector(contextMenuGoBack(_:)), keyEquivalent: "")
    backItem.target = self
    backItem.isEnabled = actions.canGoBack()
    menu.addItem(backItem)

    let forwardItem = NSMenuItem(
      title: ShellL10n.string("Forward"), action: #selector(contextMenuGoForward(_:)),
      keyEquivalent: "")
    forwardItem.target = self
    forwardItem.isEnabled = actions.canGoForward()
    menu.addItem(forwardItem)

    let reloadItem = NSMenuItem(
      title: ShellL10n.string("Reload"), action: #selector(contextMenuReload(_:)),
      keyEquivalent: "")
    reloadItem.target = self
    reloadItem.isEnabled = actions.canReload()
    menu.addItem(reloadItem)

    menu.addItem(.separator())

    let copyURLItem = NSMenuItem(
      title: ShellL10n.string("Copy URL"), action: #selector(contextMenuCopyURL(_:)),
      keyEquivalent: "")
    copyURLItem.target = self
    copyURLItem.isEnabled = BrowserStore.canCopyURL(actions.currentURL())
    menu.addItem(copyURLItem)

    let hasResponderTarget: (Selector) -> Bool = { action in
      guard let pageView = self.pageView, let sender = self.window?.firstResponder as? NSView,
        sender.isDescendant(of: pageView)
      else { return false }
      return NSApp?.target(forAction: action, to: nil, from: sender) != nil
    }

    let copyItem = NSMenuItem(
      title: ShellL10n.string("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "")
    copyItem.isEnabled = hasResponderTarget(#selector(NSText.copy(_:)))
    menu.addItem(copyItem)

    let pasteItem = NSMenuItem(
      title: ShellL10n.string("Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "")
    pasteItem.isEnabled = hasResponderTarget(#selector(NSText.paste(_:)))
    menu.addItem(pasteItem)

    let selectAllItem = NSMenuItem(
      title: ShellL10n.string("Select All"), action: #selector(NSResponder.selectAll(_:)),
      keyEquivalent: "")
    selectAllItem.isEnabled = hasResponderTarget(#selector(NSResponder.selectAll(_:)))
    menu.addItem(selectAllItem)

    menu.addItem(.separator())

    let inspectItem = NSMenuItem(
      title: ShellL10n.string("Inspect"), action: #selector(contextMenuInspect(_:)),
      keyEquivalent: "")
    inspectItem.target = self
    inspectItem.isEnabled = actions.canInspect()
    menu.addItem(inspectItem)

    let printItem = NSMenuItem(
      title: ShellL10n.string("Print…"), action: #selector(contextMenuPrint(_:)), keyEquivalent: "")
    printItem.target = self
    printItem.isEnabled = actions.canPrint()
    menu.addItem(printItem)
    MenuDirection.apply(to: menu)

    return menu
  }

  @objc private func contextMenuGoBack(_ sender: Any?) {
    contextMenuActions?.goBack()
  }

  @objc private func contextMenuGoForward(_ sender: Any?) {
    contextMenuActions?.goForward()
  }

  @objc private func contextMenuReload(_ sender: Any?) {
    contextMenuActions?.reload()
  }

  @objc private func contextMenuCopyURL(_ sender: Any?) {
    guard let actions = contextMenuActions, let url = actions.currentURL() else { return }
    actions.copyURL(url)
  }

  @objc private func contextMenuInspect(_ sender: Any?) {
    contextMenuActions?.inspect()
  }

  @objc private func contextMenuPrint(_ sender: Any?) {
    contextMenuActions?.printPage()
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    // SwiftUI's NSHostingView probes performKeyEquivalent for plain typing keys whenever
    // any control in the window registers .keyboardShortcut(...). RenderWidgetHostViewCocoa
    // forwards every performKeyEquivalent straight to keyEvent:, which would duplicate the
    // subsequent keyDown. Only forward modifier shortcuts (Cmd/Ctrl/Opt) or Escape.
    let modifiers = event.modifierFlags.intersection([.command, .control, .option])
    if event.type == .keyDown, modifiers.isEmpty, event.keyCode != 53 {
      return false
    }
    return super.performKeyEquivalent(with: event)
  }

  /// Tears down a private representable while allowing another live container to reclaim its page.
  static func dismantlePrivatePage(_ container: ChromiumPageContainerView) {
    container.dismantle()
  }

  @discardableResult
  func select(_ page: NSView?, tabID: UUID, liveTabs: Set<UUID>) -> Bool {
    let borrower = Self.borrowers.object(forKey: tabID as NSUUID)
    let page = borrower == nil || borrower === self ? page : nil
    if let page,
      pageView === page,
      page.superview === self,
      shownTabID == tabID,
      liveTabs.contains(tabID),
      !page.isHidden,
      retainedPages[tabID] === page,
      retainedPages.keys.allSatisfy(liveTabs.contains)
    {
      return false
    }
    Self.live.add(self)
    shownTabID = liveTabs.contains(tabID) ? tabID : nil
    Self.nextSelectionOrder &+= 1
    selectionOrder = Self.nextSelectionOrder
    for id in retainedPages.keys.filter({ !liveTabs.contains($0) }) {
      if let view = retainedPages.removeValue(forKey: id), view.superview === self {
        view.removeFromSuperview()
      }
    }
    guard let page else {
      putAside(retainedPages)
      pageView = nil
      return false
    }
    let changed = pageView !== page || page.superview !== self
    putAside(retainedPages.filter { $0.value !== page })
    if let previous = retainedPages.updateValue(page, forKey: tabID), previous !== page,
      previous.superview === self
    {
      previous.removeFromSuperview()
    }
    // Keep recent views mounted for instant switches. Eviction drops only our hidden view
    // reference. The runtime still owns the tab and can return its view on demand.
    recentTabs.removeAll { $0 == tabID || retainedPages[$0] == nil }
    recentTabs.append(tabID)
    let limit = HardwarePerformanceProfile.current.cachedPageLimit
    while recentTabs.count > limit {
      let id = recentTabs.removeFirst()
      if let old = retainedPages.removeValue(forKey: id), old.superview === self {
        old.removeFromSuperview()
      }
    }
    pageView = page
    mountIfNeeded(page)
    page.isHidden = false
    layoutSubtreeIfNeeded()
    return changed
  }

  /// Hides the pages that this container no longer shows. While the panes of a split change places,
  /// it can hold a page that another pane shows by now, and that pane gets the page back.
  private func putAside(_ pages: [UUID: NSView]) {
    for (tabID, page) in pages where page.superview === self {
      page.isHidden = true
      // A cached, hidden page must not reflow on every resize of the selected page.
      page.autoresizingMask = []
      if let current = Self.latestLiveContainer(for: tabID), current !== self {
        current.attach(page)
      }
    }
  }

  private func forgetLentPage(_ tabID: UUID) {
    if pageView === retainedPages[tabID] { pageView = nil }
    retainedPages[tabID] = nil
  }

  func dismantle() {
    actionsEngine = nil
    actionsTabID = nil
    contextMenuActions = nil
    offerKeyboard = nil
    teardownRightClickMonitor()
    let owned = retainedPages.filter { $0.value.superview === self }
    Self.live.remove(self)
    shownTabID = nil
    attach(nil)
    for (tabID, page) in owned {
      Self.latestLiveContainer(for: tabID)?.attach(page)
    }
  }

  @discardableResult
  func attach(_ page: NSView?) -> Bool {
    if page == nil {
      for view in retainedPages.values where view.superview === self { view.removeFromSuperview() }
      retainedPages.removeAll()
      recentTabs.removeAll()
    }
    page?.isHidden = false
    if pageView === page, page?.superview === self { return false }
    if let pageView, pageView !== page, pageView.superview === self {
      pageView.removeFromSuperview()
    }
    pageView = page
    if let page {
      mountIfNeeded(page)
      layoutSubtreeIfNeeded()
    }
    return true
  }

  private func mountIfNeeded(_ page: NSView) {
    guard (page as? WKWebView)?.isInFullscreen != true else { return }
    if page.superview === self {
      page.autoresizingMask = [.width, .height]
      if page.isHidden && page.frame != bounds { page.frame = bounds }
      return
    }
    page.removeFromSuperview()
    page.translatesAutoresizingMaskIntoConstraints = true
    page.autoresizingMask = [.width, .height]
    // Chromium docks DevTools in the page's superview synchronously on frame changes.
    addSubview(page)
    page.frame = bounds
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    applyAppearanceBackground()
  }

  private func applyAppearanceBackground() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      guard let layer else { return }
      if let screen = window?.screen {
        DisplayProfile(screen: screen).apply(to: layer)
      } else {
        layer.backgroundColor = NSColor.windowBackgroundColor.cgColor
      }
    }
  }

  override func layout() {
    super.layout()
    guard let pageView, pageView.superview === self else { return }
    // The Shaar layer sizes the inspected page beside its borrowed DevTools
    // frontend. Resetting that page to full width covers the dock's hit area.
    guard !subviews.contains(where: { $0 !== pageView && !$0.isHidden }) else { return }
    if pageView.frame != bounds { pageView.frame = bounds }
  }
}

extension ChromiumPageContainerView: NSMenuItemValidation {
  @objc func pasteAsPlainText(_ sender: Any?) {
    PasteAndMatchStyleBridge.perform(inside: self, from: sender)
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    if menuItem.action == PasteAndMatchStyleBridge.pasteAsPlainTextSelector {
      return PasteAndMatchStyleBridge.validate(menuItem, inside: self)
    }
    return menuItem.isEnabled
  }
}
