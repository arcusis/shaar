// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// The part of a browser window that typed keys are for.
enum KeyboardHolder {
  case sheet, libraryDrawer, commandPanel, findField, page
}

/// Shared responder-containment check: true when `responder` (including an active field editor's
/// delegate or responder chain) lives inside `container`.
@MainActor
enum ResponderContainment {
  static func contains(_ responder: NSResponder?, in container: NSView?) -> Bool {
    guard let container, let responder else { return false }
    if let view = responder as? NSView {
      if view === container || view.isDescendant(of: container) { return true }
      if let textView = view as? NSTextView,
        let delegateView = textView.delegate as? NSView,
        delegateView === container || delegateView.isDescendant(of: container)
      {
        return true
      }
    }
    var current = responder.nextResponder
    while let candidate = current {
      if candidate === container { return true }
      current = candidate.nextResponder
    }
    return false
  }
}

extension BrowserStore {
  /// The one rule for who may take the keyboard. Whatever covers the most comes first.
  var keyboardHolder: KeyboardHolder {
    if sheet != nil || savePrompt != nil || spacePendingDeletion != nil
      || privatePage?.pendingHTTP != nil
    {
      return .sheet
    }
    if libraryDrawerSection != nil { return .libraryDrawer }
    if commandIsOpen { return .commandPanel }
    if pageFind != nil, !isHTMLFullscreen { return .findField }
    return .page
  }
}

/// Gives the selected page of one window the keyboard.
@MainActor
protocol PageKeyboard: AnyObject {
  var store: BrowserStore? { get }
  var isClosed: Bool { get }
  func pageView(for id: UUID) -> NSView?
  func takeFreeKeyboard(for id: UUID)
  /// Chromium's own part. It leaves the keyboard with the page's outer view when it does not show
  /// the page in this window, and no key arrives there.
  func focusInEngine(_ id: UUID)
}

extension PageKeyboard {
  /// After a panel closed or a tab was chosen, whatever had the keyboard before. When another app
  /// or window is in use, the page takes it once its own window comes into use. Until then nothing
  /// may hold it here: AppKit passes it on to the next control when the page that had it is hidden.
  /// A page that has it already is left alone: the engine takes it away for a moment first, and the
  /// page notices.
  func focusPage(_ id: UUID) {
    guard let (page, window) = pageInFront(id), !page.hasKeyboard(in: window) else { return }
    guard window.isKeyWindow else {
      window.makeFirstResponder(nil)
      return
    }
    giveKeyboard(to: page, in: window, id: id)
  }

  fileprivate func giveKeyboard(to page: NSView, in window: NSWindow, id: UUID) {
    focusInEngine(id)
    guard !page.hasKeyboard(in: window) else { return }
    window.makeFirstResponder(page.keyView)
  }

  /// When the window comes into use or the page enters it. A text field, the developer tools or a
  /// control that has the keyboard keeps it.
  func takeFreeKeyboard(for id: UUID) {
    takeFreeKeyboard(for: id, openingPopup: false)
  }

  fileprivate func takeFreeKeyboard(for id: UUID, openingPopup: Bool) {
    guard let (page, window) = pageInFront(id), window.isKeyWindow,
      window.attachedSheet == nil,
      window.keyboardIsFree || page.hasHiddenResponder(in: window)
        || (openingPopup && page.ancestorHasKeyboard(in: window)),
      page.keyView != nil
    else { return }
    focusPage(id)
  }

  /// A cross-origin commit can replace the renderer inside a page that is already in the
  /// key window. Let Chromium finish swapping its views before checking the new one.
  func documentTookOverPage(_ id: UUID) {
    DispatchQueue.main.async { [weak self] in self?.takeFreeKeyboard(for: id) }
  }

  fileprivate func pageInFront(_ id: UUID) -> (NSView, NSWindow)? {
    guard !isClosed, let store, store.keyboardHolder == .page,
      store.session.selectedPage?.tab.id == id,
      let page = pageView(for: id), let window = page.window
    else { return nil }
    return (page, window)
  }
}

/// The first document can commit before the app has its view or the window is key.
enum PopupKeyboard: Equatable {
  case requested
  case committed(UUID)
  case checking(UUID)
}

extension BrowserEngine {
  func takeFreeKeyboard(for id: UUID) {
    guard let documentID = pages[id]?.documentID, popupKeyboard == .committed(documentID),
      let (page, window) = pageInFront(id), window.isKeyWindow, window.attachedSheet == nil,
      page.window === runtime.window(forID: windowID), page.keyView != nil
    else { return takeFreeKeyboard(for: id, openingPopup: false) }
    popupKeyboard = .checking(documentID)
    takeFreeKeyboard(for: id, openingPopup: true)
    checkPopupKeyboard(id, documentID: documentID)
  }

  /// A popup can lose document focus during its first layout even though AppKit still
  /// sends keys to the renderer. Asking Chromium to focus a healthy page would itself
  /// cause a blur, so check once after the initial resize and repair only a mismatch.
  private func checkPopupKeyboard(_ id: UUID, documentID: UUID) {
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self] in
      guard let self, self.popupKeyboard == .checking(documentID) else { return }
      self.popupKeyboard = nil
      guard self.pages[id]?.documentID == documentID, self.webKitTabs.page(id) == nil,
        self.nativeFileTabs.page(id) == nil,
        !self.isClosed, self.store?.keyboardHolder == .page
      else { return }
      guard let (page, window) = self.pageInFront(id), window.isKeyWindow,
        window === self.runtime.window(forID: self.windowID), page.keyView != nil
      else {
        // Chromium can borrow the page again while it activates the native tab.
        // Its return or the window becoming key will offer the keyboard again.
        self.popupKeyboard = .committed(documentID)
        return
      }
      guard window.attachedSheet == nil else { return }
      self.takeFreeKeyboard(for: id, openingPopup: true)
      guard page.hasKeyboard(in: window) else { return }
      self.runtime.evaluate(inTabID: id.uuidString, script: "document.hasFocus()") {
        [weak self, weak page, weak window] result in
        guard result == "false" else { return }
        DispatchQueue.main.async {
          guard let self, self.pages[id]?.documentID == documentID,
            let (current, owner) = self.pageInFront(id), current === page, owner === window,
            owner.isKeyWindow, owner.attachedSheet == nil, current.hasKeyboard(in: owner)
          else { return }
          // Making the very same responder first again is a no-op in AppKit.
          guard owner.makeFirstResponder(nil) else { return }
          self.giveKeyboard(to: current, in: owner, id: id)
        }
      }
    }
  }
}

extension NSWindow {
  /// The window itself has the keyboard once the view that had it is gone. AppKit also accepts a
  /// view that takes no keys.
  fileprivate var keyboardIsFree: Bool {
    guard let responder = firstResponder, responder !== self else { return true }
    return !responder.acceptsFirstResponder
  }
}

extension NSView {
  /// The view inside a page that takes its keys. The page's outer view does not. Chromium can still
  /// have it hidden at this moment, so that does not matter unless there is another one.
  var keyView: NSView? {
    let views = keyViews
    return views.first { !$0.isHiddenOrHasHiddenAncestor } ?? views.first
  }

  private var keyViews: [NSView] {
    subviews.flatMap(\.keyViews) + (acceptsFirstResponder ? [self] : [])
  }

  fileprivate func hasKeyboard(in window: NSWindow) -> Bool {
    guard let view = window.firstResponder as? NSView else { return false }
    return view.acceptsFirstResponder && view.isDescendant(of: self)
      && !hasHiddenResponder(in: window)
  }

  /// On a popup's first layout AppKit can put the keyboard on the SwiftUI host
  /// around the page. It accepts first responder but cannot deliver keys to the page.
  /// A field or a control beside the page is never an ancestor.
  fileprivate func ancestorHasKeyboard(in window: NSWindow) -> Bool {
    guard let view = window.firstResponder as? NSView else { return false }
    return view !== self && isDescendant(of: view)
  }

  /// Chromium sometimes hides its only key view while preparing it. Replace a hidden
  /// responder only when the page has a visible successor.
  fileprivate func hasHiddenResponder(in window: NSWindow) -> Bool {
    guard let view = window.firstResponder as? NSView, view.isDescendant(of: self),
      view.isHiddenOrHasHiddenAncestor
    else { return false }
    return keyView?.isHiddenOrHasHiddenAncestor == false
  }
}

extension NSWindow {
  /// Shows a window that a page asked for. Without the keyboard it still comes in front of the
  /// others, so it cannot open unseen.
  func showForPage(givingKeyboard: Bool) {
    if givingKeyboard { makeKeyAndOrderFront(nil) } else { orderFront(nil) }
  }
}
