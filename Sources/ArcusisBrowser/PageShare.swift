// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore

struct PageShare {
  let url: URL
  let title: String?
  let isLocalFile: Bool

  init?(_ tab: BrowserTab) {
    if NavigationInput.isWebURL(tab.url) {
      url = CleanLink.clean(tab.url)
      isLocalFile = false
    } else if NavigationInput.isLocalFileURL(tab.url) {
      let standardized = tab.url.standardizedFileURL
      guard !standardized.path.isEmpty, standardized.path != "/" else { return nil }
      url = standardized
      isLocalFile = true
    } else {
      return nil
    }
    let text = tab.title.trimmingCharacters(in: .whitespacesAndNewlines)
    // Keep the URL as the only item so URL-only services remain available. Never reintroduce
    // tracking parameters via a fallback title, or pass header separators to mail services.
    let sanitizedTitle =
      text.isEmpty || text == tab.url.absoluteString || text == url.absoluteString
        || text.utf8.count > 2048
        || text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) != nil ? nil : text
    if isLocalFile {
      let name = url.lastPathComponent
      let fallbackName =
        name.isEmpty || name == "/" || name.utf8.count > 2048
          || name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) != nil ? nil : name
      title = sanitizedTitle ?? fallbackName
    } else {
      title = sanitizedTitle
    }
  }

  /// AppKit expects a rect in the anchor's own coordinates, including in flipped content views.
  @MainActor
  static func placement(
    at control: NSView?, menuWindow: NSWindow?
  ) -> (view: NSView, rect: NSRect)? {
    if let control, let window = control.window, menuWindow == nil || window === menuWindow,
      !control.isHiddenOrHasHiddenAncestor
    {
      // A non-clipping view's visibleRect can span the entire window.
      let rect = control.bounds.intersection(control.visibleRect)
      if !rect.isEmpty { return (control, rect) }
    }
    // A compact window can receive a File menu command without a toolbar button.
    guard let content = menuWindow?.contentView else { return nil }
    let bounds = content.bounds.intersection(content.visibleRect)
    guard !bounds.isEmpty else { return nil }
    let y = content.isFlipped ? bounds.minY : bounds.maxY - 1
    return (content, NSRect(x: bounds.midX, y: y, width: 1, height: 1))
  }

  /// True when "Share Page…" should open the Share popover on the toolbar button instead of the
  /// Apple sharing menu: the tab is the selected one and the toolbar Share button is on screen.
  @MainActor
  static func shouldOpenSharePanel(
    tabID: UUID?, selectedTabID: UUID?, control: NSView?, menuWindow: NSWindow?
  ) -> Bool {
    guard tabID == nil || tabID == selectedTabID else { return false }
    guard let control, let window = control.window,
      menuWindow == nil || window === menuWindow,
      !control.isHiddenOrHasHiddenAncestor
    else { return false }
    return !control.bounds.intersection(control.visibleRect).isEmpty
  }
}

extension BrowserStore {
  func pageShare(tabID: UUID? = nil) -> PageShare? {
    guard !isPrivate, !showsHistoryPage, !commandIsOpen, sheet == nil else { return nil }
    if let tabID {
      guard selectedSplit?.tabIDs.contains(tabID) == true,
        let page = session.page(forTabID: tabID)
      else { return nil }
      return shareablePage(for: page.tab)
    }
    return session.selectedPage.flatMap { shareablePage(for: $0.tab) }
  }

  private func shareablePage(for tab: BrowserTab) -> PageShare? {
    if NavigationInput.isLocalFileURL(tab.url) {
      if engine?.inaccessibleFiles.contains(tab.id) == true { return nil }
      if case .message(let resolution) = engine?.nativeFileTabs.page(tab.id)?.state,
        resolution.engine == .message(.missing) || resolution.engine == .message(.unreadable)
      {
        return nil
      }
    }
    return PageShare(tab)
  }

  func sharePage(tabID: UUID? = nil, from source: WebShareAnchor? = nil, in owner: NSWindow? = nil)
  {
    guard pageShare(tabID: tabID) != nil else { return }
    if PageShare.shouldOpenSharePanel(
      tabID: tabID, selectedTabID: session.selectedPage?.tab.id,
      control: pageShareAnchor.view, menuWindow: owner),
      let window = pageShareAnchor.view?.window,
      window.isVisible, !window.isMiniaturized, window.attachedSheet == nil,
      let openPanel = pageShareAnchor.openPanel
    {
      pageShareAnchor.cancel()
      openPanel()
      return
    }
    sharePageWithSystemPicker(tabID: tabID, from: source, in: owner)
  }

  func sharePageWithSystemPicker(
    tabID: UUID? = nil, from source: WebShareAnchor? = nil, in owner: NSWindow? = nil
  ) {
    let anchor = source ?? pageShareAnchor
    guard let page = pageShare(tabID: tabID),
      let placement = PageShare.placement(at: anchor.view, menuWindow: owner),
      let window = placement.view.window,
      window.isVisible, !window.isMiniaturized, window.attachedSheet == nil
    else { return }

    anchor.cancel()
    let picker = WebShareSystemPicker(items: [page.url as NSURL], subject: page.title)
    anchor.picker = picker
    picker.outcome.onFinish = { [weak anchor] _ in anchor?.picker = nil }
    picker.show(from: placement.view, rect: placement.rect)
  }
}
