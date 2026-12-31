// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore

enum PageContextLookup: Sendable {
  case page, siteMenu
  case hit(PageContextHit)

  /// The per-tab command queue may take seconds to reply. Close the one-shot stream
  /// at the menu deadline so uncancellable native replies cannot mutate a live menu.
  @MainActor static func limited(
    to budget: Duration = .milliseconds(200), operation: @escaping @MainActor () async -> Self
  ) async -> Self {
    let (answers, sender) = AsyncStream<Self>.makeStream()
    let query = Task {
      guard !Task.isCancelled else { return }
      sender.yield(await operation())
      sender.finish()
    }
    let deadline = Task {
      try? await Task.sleep(for: budget)
      sender.finish()
    }
    defer {
      query.cancel()
      deadline.cancel()
    }
    var iterator = answers.makeAsyncIterator()
    return await iterator.next() ?? .page
  }
}

/// Page answers are untrusted. Only offer actions for the clicked document and web URLs.
struct PageContextHit {
  let page: URL
  let selection: String?
  let link: URL?
  let image: URL?
  let isSubframe: Bool
  private let label: String?

  init?(value: [String: Any], page: URL) {
    guard NavigationInput.isWebURL(page), value["page"] as? String == page.absoluteString,
      value["editable"] as? Bool != true
    else { return nil }
    self.page = page
    let isSubframe = value["subframe"] as? Bool == true
    self.isSubframe = isSubframe
    func webURL(_ key: String) -> URL? {
      guard let text = value[key] as? String, text.utf8.count <= 8192,
        let url = URL(string: text, encodingInvalidCharacters: false), NavigationInput.isWebURL(url)
      else { return nil }
      return url
    }
    link = isSubframe ? nil : webURL("link")
    image = isSubframe ? nil : webURL("image")
    label = isSubframe ? nil : (value["label"] as? String).map { String($0.prefix(512)) }
    if let text = value["selection"] as? String, text.utf8.count <= 256 * 1024,
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      selection = text
    } else {
      selection = nil
    }
  }

  private static let snapshot = """
    function snapshot(el, x, y) {
      if (typeof el?.closest !== 'function' || el.isContentEditable ||
          el.closest('input, textarea, select, [role=textbox]')) return {editable: true};
      const a = el.closest('a[href],area[href]');
      const s = window.getSelection();
      const selected = s && !s.isCollapsed && s.rangeCount &&
        Array.from(s.getRangeAt(0).getClientRects()).some(r =>
          x >= r.left && x <= r.right && y >= r.top && y <= r.bottom);
      const text = selected ? s.toString() : '';
      const image = el instanceof HTMLImageElement ? el.currentSrc || el.src : '';
      return {page: location.href, selection: text.length <= 262144 ? text : '',
        link: a?.href?.length <= 8192 ? a.href : '',
        label: a?.innerText?.trim().slice(0, 512), image: image.length <= 8192 ? image : ''};
    }
    """

  /// Capture values before a carousel or page handler replaces the clicked content.
  /// Keep the event so a later preventDefault still wins over the fallback.
  static func watchClick(id: UUID) -> String {
    """
    (() => {
      \(snapshot)
      const key = '__shaarMenu\(id.uuidString)';
      let click;
      const record = event => {
        if (!event.isTrusted || click) return;
        const target = event.composedPath?.()[0] ?? event.target;
        click = {event, target, hit: {editable: true}};
        click.hit = snapshot(target, event.clientX, event.clientY);
      };
      const clear = () => {
        window.removeEventListener('contextmenu', record, true);
        delete window[key];
      };
      window[key] = () => { clear(); return click; };
      window.addEventListener('contextmenu', record, true);
      setTimeout(clear, 500);
      return true;
    })()
    """
  }

  /// AppKit view coordinates normalized to the viewport account for Retina and page zoom.
  static func script(x: Double, y: Double, id: UUID) -> String {
    """
    (() => {
      \(snapshot)
      const click = window['__shaarMenu\(id.uuidString)']?.();
      if (click?.event.defaultPrevented) return {siteMenu: true};
      const x = innerWidth * \(x), y = innerHeight * \(y);
      let el = document.elementFromPoint(x, y);
      for (let depth = 0; depth < 16 && el?.shadowRoot; ++depth) {
        const nested = el.shadowRoot.elementFromPoint(x, y);
        if (!nested || nested === el) break;
        el = nested;
      }
      // A menu already under the click can be site navigation. Yield to a newly opened menu.
      if (el !== click?.target && el?.closest('[role="menu"], [popover]:popover-open'))
        return {siteMenu: true};
      return click ? click.hit : snapshot(el, x, y);
    })()
    """
  }

  private static func escape(_ text: String) -> String {
    var output = ""
    for character in text {
      if #"\`*_{}[]<>()#+-.!|~&"#.contains(character) { output.append("\\") }
      output.append(character)
    }
    return output
  }

  private var lines: [String]? {
    selection?.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
      .map { Self.escape(String($0)) }
  }

  var markdown: String? { lines?.joined(separator: "  \n") }

  var quote: String? {
    guard let lines else { return nil }
    return lines.map { "> " + $0 }.joined(separator: "\n")
      + "\n\n<\(CleanLink.clean(page).absoluteString)>"
  }

  var markdownLink: String? {
    guard let link else { return nil }
    let destination = CleanLink.clean(link).absoluteString
    let text = label?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
    return "[\(Self.escape(text.isEmpty ? destination : text))](<\(destination)>)"
  }

  @MainActor
  func appendItems(
    to menu: NSMenu, pasteboard: NSPasteboard, nativeCopyPageURL: (@MainActor () -> Void)? = nil,
    readAloud: (@MainActor (String) -> Void)? = nil,
    isCurrent: @escaping @MainActor () -> Bool,
    open: @escaping @MainActor (URL) -> Void,
    export: @escaping @MainActor (URL, PageContextImage.Action) -> Void
  ) {
    let augmentNativeMenu = nativeCopyPageURL != nil
    var items = PageMenuItems(
      menu: menu, isCurrent: isCurrent, augmentNativeMenu: augmentNativeMenu)
    if isSubframe {
      #if !SHAAR_APPSTORE
        if let selection, let readAloud {
          items.add(ZermReadAloudService.serviceName) { readAloud(selection) }
        }
      #endif
      return
    }
    @MainActor func copy(_ text: String?) {
      guard let text else { return }
      pasteboard.clearContents()
      pasteboard.setString(text, forType: .string)
    }
    if selection == nil, link == nil, image == nil, let nativeCopyPageURL {
      items.add("Copy URL", nativeCopyPageURL)
    }
    if let selection {
      items.add("Copy as Plain Text") { copy(selection) }
      items.add("Copy as Markdown") { copy(markdown) }
      items.add("Copy Quote with Source") { copy(quote) }
      #if !SHAAR_APPSTORE
        if let readAloud {
          items.add(ZermReadAloudService.serviceName) { readAloud(selection) }
        }
      #endif
      if !augmentNativeMenu { menu.addItem(.separator()) }
    }
    if let link {
      if !augmentNativeMenu {
        items.add("Open Link in New Tab") { open(link) }
        items.add("Copy Link Address") { copy(link.absoluteString) }
      }
      let clean = CleanLink.clean(link)
      if clean != link { items.add("Copy Clean Link") { copy(clean.absoluteString) } }
      items.add("Copy Link as Markdown") { copy(markdownLink) }
      if !augmentNativeMenu { menu.addItem(.separator()) }
    }
    if let image {
      if !augmentNativeMenu {
        items.add("Open Image in New Tab") { open(image) }
        items.add("Copy Image") { export(image, .copy) }
        items.add("Copy Image Address") { copy(image.absoluteString) }
      }
      items.add("Download Image") { export(image, .download) }
      if !augmentNativeMenu { menu.addItem(.separator()) }
    }
  }
}

@MainActor
private struct PageMenuItems {
  let menu: NSMenu
  let isCurrent: @MainActor () -> Bool
  let augmentNativeMenu: Bool
  private var addedGroup = false

  init(menu: NSMenu, isCurrent: @escaping @MainActor () -> Bool, augmentNativeMenu: Bool) {
    self.menu = menu
    self.isCurrent = isCurrent
    self.augmentNativeMenu = augmentNativeMenu
  }

  mutating func add(_ title: String, _ action: @escaping @MainActor () -> Void) {
    let title = ShellL10n.string(title)
    if augmentNativeMenu, menu.item(withTitle: title) != nil { return }
    if augmentNativeMenu, !addedGroup, menu.items.last?.isSeparatorItem == false {
      menu.addItem(.separator())
    }
    addedGroup = true
    let command = PageMenuCommand { [isCurrent] in
      guard isCurrent() else { return }
      action()
    }
    let item = menu.addItem(
      withTitle: title, action: #selector(PageMenuCommand.invoke(_:)), keyEquivalent: "")
    item.representedObject = command
    item.target = command
  }
}

@MainActor
private final class PageMenuCommand: NSObject {
  let action: @MainActor () -> Void

  init(_ action: @escaping @MainActor () -> Void) { self.action = action }

  @objc func invoke(_ sender: NSMenuItem) { action() }
}
