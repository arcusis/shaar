// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// The part of a browser window that typed keys are for.
enum KeyboardHolder {
  case sheet, libraryDrawer, commandPanel, importGate, findField, page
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
    if importGate != nil { return .importGate }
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
    focusInEngine(id)
    guard !page.hasKeyboard(in: window) else { return }
    window.makeFirstResponder(page.keyView)
  }

  /// When the window comes into use or the page enters it. A text field, the developer tools or a
  /// control that has the keyboard keeps it.
  func takeFreeKeyboard(for id: UUID) {
    guard let (page, window) = pageInFront(id), window.isKeyWindow, window.keyboardIsFree,
      page.keyView != nil
    else { return }
    focusPage(id)
  }

  private func pageInFront(_ id: UUID) -> (NSView, NSWindow)? {
    guard !isClosed, let store, store.keyboardHolder == .page,
      store.session.selectedPage?.tab.id == id,
      let page = pageView(for: id), let window = page.window
    else { return nil }
    return (page, window)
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
    return views.first { !$0.isHidden } ?? views.first
  }

  private var keyViews: [NSView] {
    subviews.flatMap(\.keyViews) + (acceptsFirstResponder ? [self] : [])
  }

  fileprivate func hasKeyboard(in window: NSWindow) -> Bool {
    guard let view = window.firstResponder as? NSView else { return false }
    return view.acceptsFirstResponder && view.isDescendant(of: self)
  }
}

extension NSWindow {
  /// Shows a window that a page asked for. Without the keyboard it still comes in front of the
  /// others, so it cannot open unseen.
  func showForPage(givingKeyboard: Bool) {
    if givingKeyboard { makeKeyAndOrderFront(nil) } else { orderFront(nil) }
  }
}
