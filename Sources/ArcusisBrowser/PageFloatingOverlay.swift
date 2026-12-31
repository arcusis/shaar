// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI

/// Hosts floating SwiftUI controls above a `ChromiumPage` in a tightly sized borderless child
/// `NSPanel` ordered above the browser window.
///
/// On macOS 26, sibling views inside the browser window's `NSHostingView` (both pure SwiftUI
/// overlays and nested `NSViewRepresentable` `NSHostingView`s) can lose pointer clicks to
/// `ChromiumPage`'s `ChromiumPageContainerView` / `RenderWidgetHostViewCocoa` subviews. Hosting
/// the overlay in a child `NSPanel` above the parent window guarantees WindowServer routes clicks
/// inside the overlay's exact bounds directly to its own top-level `NSHostingView`, while keeping
/// clicks everywhere else on the page untouched.
struct PageFloatingOverlay<Content: View>: NSViewRepresentable {
  let allowsKeyFocus: Bool
  let content: () -> Content

  init(allowsKeyFocus: Bool = false, @ViewBuilder content: @escaping () -> Content) {
    self.allowsKeyFocus = allowsKeyFocus
    self.content = content
  }

  func makeNSView(context: Context) -> PageFloatingOverlayAnchorView<Content> {
    let anchorReference = PageFloatingOverlayAnchorReference()
    let view = PageFloatingOverlayAnchorView(
      allowsKeyFocus: allowsKeyFocus,
      anchorReference: anchorReference,
      rootView: rootedContent(in: context.environment, anchorReference: anchorReference)
    )
    anchorReference.view = view
    return view
  }

  func updateNSView(_ view: PageFloatingOverlayAnchorView<Content>, context: Context) {
    view.update(
      allowsKeyFocus: allowsKeyFocus,
      rootView: rootedContent(in: context.environment, anchorReference: view.anchorReference)
    )
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize,
    nsView: PageFloatingOverlayAnchorView<Content>,
    context: Context
  ) -> CGSize? {
    nsView.fittingContentSize
  }

  static func dismantleNSView(_ view: PageFloatingOverlayAnchorView<Content>, coordinator: ()) {
    view.teardown()
  }

  private func rootedContent(
    in environment: EnvironmentValues,
    anchorReference: PageFloatingOverlayAnchorReference
  ) -> PageFloatingOverlayRoot<Content> {
    PageFloatingOverlayRoot(
      layoutDirection: environment.layoutDirection,
      anchorReference: anchorReference,
      content: content()
    )
  }
}

final class PageFloatingOverlayAnchorReference: @unchecked Sendable {
  @MainActor weak var view: NSView?
}

private struct PageFloatingOverlayAnchorKey: EnvironmentKey {
  static let defaultValue: PageFloatingOverlayAnchorReference? = nil
}

extension EnvironmentValues {
  var pageFloatingOverlayAnchor: PageFloatingOverlayAnchorReference? {
    get { self[PageFloatingOverlayAnchorKey.self] }
    set { self[PageFloatingOverlayAnchorKey.self] = newValue }
  }
}

struct PageFloatingOverlayRoot<Content: View>: View {
  let layoutDirection: LayoutDirection
  let anchorReference: PageFloatingOverlayAnchorReference
  let content: Content

  var body: some View {
    content
      .environment(\.layoutDirection, layoutDirection)
      .environment(\.pageFloatingOverlayAnchor, anchorReference)
  }
}

final class PageFloatingOverlayPanel: NSPanel {
  var allowsKeyFocus: Bool

  init(allowsKeyFocus: Bool) {
    self.allowsKeyFocus = allowsKeyFocus
    super.init(
      contentRect: .zero,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    isReleasedWhenClosed = false
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    isMovable = false
    hidesOnDeactivate = false
    becomesKeyOnlyIfNeeded = true
  }

  override var canBecomeKey: Bool { allowsKeyFocus }
  override var canBecomeMain: Bool { false }
}

final class PageFloatingOverlayHostingView<Content: View>: NSHostingView<Content> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class PageFloatingOverlayAnchorView<Content: View>: NSView {
  let panel: PageFloatingOverlayPanel
  let anchorReference: PageFloatingOverlayAnchorReference
  let hostingView: PageFloatingOverlayHostingView<PageFloatingOverlayRoot<Content>>
  private weak var attachedParent: NSWindow?
  private var windowObservers: [NSObjectProtocol] = []

  init(
    allowsKeyFocus: Bool,
    anchorReference: PageFloatingOverlayAnchorReference = PageFloatingOverlayAnchorReference(),
    rootView: PageFloatingOverlayRoot<Content>
  ) {
    self.anchorReference = anchorReference
    panel = PageFloatingOverlayPanel(allowsKeyFocus: allowsKeyFocus)
    hostingView = PageFloatingOverlayHostingView(rootView: rootView)
    hostingView.sizingOptions = [.intrinsicContentSize]
    hostingView.autoresizingMask = [.width, .height]
    panel.contentView = hostingView
    super.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  isolated deinit {
    teardown()
  }

  override var intrinsicContentSize: NSSize {
    hostingView.fittingSize
  }

  var fittingContentSize: CGSize? {
    let size = hostingView.fittingSize
    guard size.width > 0, size.height > 0 else { return nil }
    return size
  }

  /// Never intercepts events in the parent window; the child panel handles hits within its bounds.
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func update(allowsKeyFocus: Bool, rootView: PageFloatingOverlayRoot<Content>) {
    panel.allowsKeyFocus = allowsKeyFocus
    hostingView.rootView = rootView
    hostingView.invalidateIntrinsicContentSize()
    invalidateIntrinsicContentSize()
    syncPanel()
  }

  func teardown() {
    removeWindowObservers()
    detachPanel()
  }

  override func layout() {
    super.layout()
    syncPanel()
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    syncPanel()
  }

  override func setFrameOrigin(_ newOrigin: NSPoint) {
    super.setFrameOrigin(newOrigin)
    syncPanel()
  }

  override func viewDidHide() {
    super.viewDidHide()
    detachPanel()
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    syncPanel()
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    if newWindow == nil {
      removeWindowObservers()
      detachPanel()
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    removeWindowObservers()
    if let window {
      observe(window)
      syncPanel()
    } else {
      detachPanel()
    }
  }

  func syncPanel() {
    guard let parentWindow = window,
      !isHiddenOrHasHiddenAncestor,
      !visibleRect.isEmpty
    else {
      detachPanel()
      return
    }
    let rectInWindow = convert(bounds, to: nil)
    guard rectInWindow.width > 0, rectInWindow.height > 0 else {
      detachPanel()
      return
    }
    let screenFrame = parentWindow.convertToScreen(rectInWindow)
    if panel.frame != screenFrame {
      panel.setFrame(screenFrame, display: true)
    }
    panel.level = parentWindow.level
    panel.collectionBehavior = parentWindow.collectionBehavior
    panel.appearance = parentWindow.appearance
    let hidden = parentWindow.alphaValue == 0
    panel.alphaValue = hidden ? 0 : parentWindow.alphaValue
    panel.ignoresMouseEvents = hidden || parentWindow.ignoresMouseEvents

    if Self.shouldAttachPanel(to: parentWindow, appIsHidden: NSApp.isHidden) {
      if attachedParent !== parentWindow {
        detachPanel()
        parentWindow.addChildWindow(panel, ordered: .above)
        attachedParent = parentWindow
      }
      if !panel.isVisible {
        panel.orderFront(nil)
      }
    } else {
      detachPanel()
    }
  }

  static func shouldAttachPanel(
    to parentWindow: NSWindow,
    appIsHidden: Bool = NSApp.isHidden,
    hasAttachedSheet: Bool? = nil
  ) -> Bool {
    let sheetActive = hasAttachedSheet ?? (parentWindow.attachedSheet != nil)
    return parentWindow.isVisible && !parentWindow.isMiniaturized && !appIsHidden && !sheetActive
  }

  private func detachPanel() {
    if let parent = attachedParent {
      parent.removeChildWindow(panel)
      attachedParent = nil
    }
    if panel.isVisible {
      panel.orderOut(nil)
    }
  }

  private func observe(_ window: NSWindow) {
    let center = NotificationCenter.default
    let syncNames: [Notification.Name] = [
      NSWindow.didMoveNotification,
      NSWindow.didResizeNotification,
      NSWindow.didChangeScreenNotification,
      NSWindow.didExposeNotification,
      NSWindow.didChangeOcclusionStateNotification,
      NSWindow.didBecomeKeyNotification,
      NSWindow.didBecomeMainNotification,
      NSWindow.willMiniaturizeNotification,
      NSWindow.didMiniaturizeNotification,
      NSWindow.didDeminiaturizeNotification,
      NSWindow.willBeginSheetNotification,
      NSWindow.didEndSheetNotification,
    ]
    for name in syncNames {
      windowObservers.append(
        center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.syncPanel() }
        }
      )
    }
    for name in [
      NSWindow.willCloseNotification,
      NSWindow.willMiniaturizeNotification,
      NSWindow.willBeginSheetNotification,
    ] {
      windowObservers.append(
        center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.detachPanel() }
        }
      )
    }
    windowObservers.append(
      center.addObserver(
        forName: NSApplication.willHideNotification, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.detachPanel() }
      }
    )
    for name in [
      NSApplication.didUnhideNotification,
      NSApplication.didChangeScreenParametersNotification,
    ] {
      windowObservers.append(
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.syncPanel() }
        }
      )
    }
  }

  private func removeWindowObservers() {
    let center = NotificationCenter.default
    for observer in windowObservers {
      center.removeObserver(observer)
    }
    windowObservers.removeAll()
  }
}
