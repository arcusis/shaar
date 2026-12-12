// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import SwiftUI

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
}

struct ChromiumPage: NSViewRepresentable {
  let engine: BrowserEngine
  let tabID: UUID
  var autofocus = true

  func makeNSView(context: Context) -> ChromiumPageContainerView {
    ChromiumPageContainerView()
  }

  func updateNSView(_ container: ChromiumPageContainerView, context: Context) {
    container.contextMenuActions = Self.contextMenuActions(engine: engine, tabID: tabID)
    if container.select(
      engine.runtime.view(forTabID: tabID.uuidString), tabID: tabID, liveTabs: engine.liveTabs),
      container.window?.isKeyWindow == true, autofocus
    {
      engine.focusPage(tabID)
    }
  }

  static func dismantleNSView(_ view: ChromiumPageContainerView, coordinator: ()) {
    view.dismantle()
  }

  static func contextMenuActions(
    engine: BrowserEngine, tabID: UUID, pasteboard: NSPasteboard = .general
  ) -> ChromiumPageContextMenuActions {
    ChromiumPageContextMenuActions(
      canGoBack: { [weak engine] in engine?.pages[tabID]?.canGoBack == true },
      goBack: { [weak engine] in engine?.runtime.goBack(inTabID: tabID.uuidString) },
      canGoForward: { [weak engine] in engine?.pages[tabID]?.canGoForward == true },
      goForward: { [weak engine] in engine?.runtime.goForward(inTabID: tabID.uuidString) },
      canReload: { [weak engine] in
        guard let engine else { return false }
        return engine.store?.canReloadPage(tabID) ?? engine.liveTabs.contains(tabID)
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
      }
    )
  }
}

final class ChromiumPageContainerView: NSView {
  /// Containers on screen. During split animations an outgoing container can briefly hold a
  /// page that a newer container also shows; on teardown the page is handed back.
  private static let live = NSHashTable<ChromiumPageContainerView>.weakObjects()
  private static var nextSelectionOrder: UInt64 = 0

  static func restoreSelectedPage(_ page: NSView, tabID: UUID, in window: NSWindow) -> Bool {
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

  private(set) weak var pageView: NSView?
  private var retainedPages: [UUID: NSView] = [:]
  private var shownTabID: UUID?
  private var selectionOrder: UInt64 = 0
  private var rightClickMonitor: Any?
  private var pendingFallbackContextMenuTask: Task<Void, Never>?
  var contextMenuActions: ChromiumPageContextMenuActions?

  isolated deinit {
    teardownRightClickMonitor()
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    teardownRightClickMonitor()
    guard window != nil else { return }
    rightClickMonitor = NSEvent.addLocalMonitorForEvents(
      matching: [.rightMouseDown, .leftMouseDown]
    ) { [weak self] event in
      self?.handlePotentialContextMenuClick(event)
      return event
    }
  }

  private func teardownRightClickMonitor() {
    pendingFallbackContextMenuTask?.cancel()
    pendingFallbackContextMenuTask = nil
    if let monitor = rightClickMonitor {
      NSEvent.removeMonitor(monitor)
      rightClickMonitor = nil
    }
  }

  private func handlePotentialContextMenuClick(_ event: NSEvent) {
    let isContextClick =
      event.type == .rightMouseDown
      || (event.type == .leftMouseDown
        && event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.control))
    guard isContextClick else {
      pendingFallbackContextMenuTask?.cancel()
      pendingFallbackContextMenuTask = nil
      return
    }
    guard
      let hostWindow = window,
      event.window === hostWindow,
      hostWindow.isVisible,
      hostWindow.attachedSheet == nil,
      !isHiddenOrHasHiddenAncestor,
      pageView != nil,
      contextMenuActions != nil
    else { return }

    let point = convert(event.locationInWindow, from: nil)
    guard bounds.contains(point) else { return }
    if let hit = hostWindow.contentView?.hitTest(event.locationInWindow),
      hit !== self, !hit.isDescendant(of: self)
    {
      return
    }

    pendingFallbackContextMenuTask?.cancel()
    pendingFallbackContextMenuTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(70))
      guard !Task.isCancelled,
        let self,
        let currentWindow = self.window,
        currentWindow === hostWindow,
        currentWindow.isVisible,
        currentWindow.attachedSheet == nil,
        !self.isHiddenOrHasHiddenAncestor,
        RunLoop.main.currentMode != .eventTracking,
        let menu = self.makeContextMenu()
      else { return }
      if let pageView = self.pageView,
        let responder = currentWindow.firstResponder as? NSView,
        !responder.isDescendant(of: self)
      {
        currentWindow.makeFirstResponder(pageView)
      }
      NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
  }

  /// AppKit fallback context menu for unattached or exposed container views.
  /// Live webpage right-clicks also fall back to this menu when Chromium's
  /// `RenderViewContextMenuMacCocoa` does not present a menu (e.g. pre-engine-58).
  override func menu(for event: NSEvent) -> NSMenu? {
    makeContextMenu()
  }

  func makeContextMenu() -> NSMenu? {
    guard let actions = contextMenuActions else { return nil }
    let menu = NSMenu()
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
      guard let pageView = self.pageView else { return false }
      let sender: Any =
        (self.window?.firstResponder as? NSView).flatMap({ $0.isDescendant(of: self) ? $0 : nil })
        ?? pageView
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
    wantsLayer = true
    applyAppearanceBackground()
    for id in retainedPages.keys.filter({ !liveTabs.contains($0) }) {
      if let view = retainedPages.removeValue(forKey: id), view.superview === self {
        view.removeFromSuperview()
      }
    }
    guard let page else {
      for view in retainedPages.values where view.superview === self {
        view.isHidden = true
      }
      pageView = nil
      return false
    }
    let changed = pageView !== page || page.superview !== self
    for view in retainedPages.values where view.superview === self {
      view.isHidden = view !== page
    }
    if let previous = retainedPages.updateValue(page, forKey: tabID), previous !== page,
      previous.superview === self
    {
      previous.removeFromSuperview()
    }
    pageView = page
    if page.superview !== self {
      page.removeFromSuperview()
      page.translatesAutoresizingMaskIntoConstraints = true
      page.frame = bounds
      page.autoresizingMask = [.width, .height]
      addSubview(page)
    }
    page.isHidden = false
    layoutSubtreeIfNeeded()
    return changed
  }

  func dismantle() {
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
    }
    page?.isHidden = false
    if pageView === page, page?.superview === self { return false }
    if let pageView, pageView !== page, pageView.superview === self {
      pageView.removeFromSuperview()
    }
    pageView = page
    if let page {
      if page.superview !== self {
        page.removeFromSuperview()
        page.translatesAutoresizingMaskIntoConstraints = true
        page.frame = bounds
        page.autoresizingMask = [.width, .height]
        addSubview(page)
      }
      layoutSubtreeIfNeeded()
    }
    return true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    applyAppearanceBackground()
  }

  private func applyAppearanceBackground() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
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
