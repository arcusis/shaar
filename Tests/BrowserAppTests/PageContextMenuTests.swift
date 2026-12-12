// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import JavaScriptCore
import Testing

@testable import ArcusisBrowser

@MainActor
struct PageContextMenuTests {
  private let page = URL(string: "https://example.org/article?utm_source=news&id=7")!
  private let image = URL(string: "https://cdn.example.org/photo.png")!
  private let pixel =
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="

  @Test func checksClickedRangeAndRespectsSiteMenus() throws {
    let context = try #require(JSContext())
    let id = UUID()
    let script = PageContextHit.script(x: 0.25, y: 0.5, id: id)
    context.evaluateScript(
      """
      var window = this, innerWidth = 800, innerHeight = 600, location = {href: 'https://example.org/'};
      class HTMLImageElement {}
      const el = new HTMLImageElement();
      el.currentSrc = 'https://example.org/current.png';
      el.closest = () => null;
      const document = {elementFromPoint: (x, y) => x === 200 && y === 300 ? el : null};
      let right = 210;
      window.getSelection = () => ({
        rangeCount: 1, toString: () => 'clicked text', getRangeAt: () => ({
          getClientRects: () => [{left: 190, right, top: 295, bottom: 305}]
        })
      });
      let send;
      function addEventListener(name, callback) {send = callback}
      function removeEventListener() {}
      function setTimeout() {}
      """)
    context.evaluateScript(PageContextHit.watchClick(id: id))
    context.evaluateScript(
      """
      const event = {isTrusted:true, target:el, defaultPrevented:false};
      send(event);
      event.defaultPrevented = true;
      """)
    let handled = context.evaluateScript(script)?.toDictionary()
    #expect(handled?["siteMenu"] as? Bool == true)
    #expect(handled?["selection"] == nil)
    let hit = context.evaluateScript(script)?.toDictionary()
    #expect(hit?["image"] as? String == "https://example.org/current.png")
    #expect(hit?["selection"] as? String == "clicked text")
    context.evaluateScript("right = 199")
    #expect(context.evaluateScript(script)?.toDictionary()?["selection"] as? String == "")
    context.evaluateScript(PageContextHit.watchClick(id: id))
    context.evaluateScript(
      """
      const menu = {};
      el.closest = selector => {
        if (selector.includes('[role="menu"]')) return menu;
        if (selector.includes('a[href]')) return {href: 'https://example.org/navigation'};
        return null;
      };
      send({isTrusted:false, target:el, defaultPrevented:true});
      send({isTrusted:true, target:menu, composedPath: () => [el, menu]});
      """)
    let navigation = context.evaluateScript(script)?.toDictionary()
    #expect(navigation?["link"] as? String == "https://example.org/navigation")
    #expect(navigation?["siteMenu"] == nil)
    context.evaluateScript(PageContextHit.watchClick(id: id))
    context.evaluateScript("send({isTrusted:true, target:{}})")
    let overlay = context.evaluateScript(script)?.toDictionary()
    #expect(overlay?["siteMenu"] as? Bool == true)
    #expect(overlay?["link"] == nil)
    #expect(context.exception == nil)
  }

  @Test func delayedLookupKeepsClickedImageLinkSelectionAndEditor() throws {
    let context = try #require(JSContext())
    let id = UUID()
    let watch = PageContextHit.watchClick(id: id)
    let lookup = PageContextHit.script(x: 0.5, y: 0.5, id: id)
    context.evaluateScript(
      """
      var window = this, innerWidth = 200, innerHeight = 100, location = {href: 'https://example.org/'};
      class HTMLImageElement {}
      const link = {href: 'https://example.org/first'};
      const image = new HTMLImageElement();
      image.currentSrc = 'https://example.org/first.png';
      image.closest = selector => selector.includes('a[href]') ? link : null;
      const document = {elementFromPoint: () => image};
      let text = 'first', send;
      window.getSelection = () => ({
        rangeCount: 1, toString: () => text, getRangeAt: () => ({
          getClientRects: () => [{left: 90, right: 110, top: 40, bottom: 60}]
        })
      });
      function addEventListener(name, callback) {send = callback}
      function removeEventListener() {}
      function setTimeout() {}
      """)
    context.evaluateScript(watch)
    context.evaluateScript(
      """
      send({isTrusted: true, target: image, clientX: 100, clientY: 50});
      image.currentSrc = 'https://example.org/second.png';
      link.href = 'https://example.org/second';
      text = 'second';
      """)
    let hit = context.evaluateScript(lookup)?.toDictionary()
    #expect(hit?["image"] as? String == "https://example.org/first.png")
    #expect(hit?["link"] as? String == "https://example.org/first")
    #expect(hit?["selection"] as? String == "first")
    context.evaluateScript(watch)
    context.evaluateScript(
      "send({isTrusted: true, target: {closest: selector => selector.includes('input')}})")
    let editor = context.evaluateScript(lookup)?.toDictionary()
    #expect(editor?["editable"] as? Bool == true)
    #expect(editor?["image"] == nil)
    #expect(editor?["selection"] == nil)
    let unrecorded = context.evaluateScript(lookup)?.toDictionary()
    #expect(unrecorded?["image"] as? String == "https://example.org/second.png")
    #expect(context.exception == nil)
  }

  @Test func rendersSelectionAndSafeLinksOnly() throws {
    let hit = try #require(
      PageContextHit(
        value: [
          "page": page.absoluteString, "selection": "one [two]\nthree",
          "link": "https://example.org/other?utm_medium=ad&id=3", "label": "A [link]",
          "image": image.absoluteString,
        ], page: page))
    #expect(hit.selection == "one [two]\nthree")
    #expect(hit.markdown == #"one \[two\]"# + "  \nthree")
    #expect(hit.quote == "> one \\[two\\]\n> three\n\n<https://example.org/article?id=7>")
    #expect(hit.markdownLink == #"[A \[link\]](<https://example.org/other?id=3>)"#)
    #expect(hit.image == image)
    for unsafe in [
      "file:///tmp/item", "javascript:alert(1)", "https://secret@host.org", "//remote",
    ] {
      let rejected = try #require(
        PageContextHit(
          value: ["page": page.absoluteString, "link": unsafe, "image": unsafe], page: page))
      #expect(rejected.link == nil)
      #expect(rejected.image == nil)
    }
    #expect(PageContextHit(value: ["page": "https://other.org/"], page: page) == nil)
    #expect(
      PageContextHit(
        value: ["page": page.absoluteString, "editable": true, "selection": "secret"], page: page)
        == nil)
  }

  @Test func clipboardUsesSnapshotAndRejectsChangedTarget() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let hit = try #require(
      PageContextHit(
        value: [
          "page": page.absoluteString, "selection": "one [two]", "image": image.absoluteString,
          "link": "https://example.org/other?utm_medium=ad&id=3", "label": "A [link]",
        ],
        page: page))
    @MainActor final class Target {
      var current = true
      var opened: URL?
      var transfers: [PageContextImage.Action] = []
    }
    let target = Target()
    let menu = NSMenu()
    hit.appendItems(
      to: menu, pasteboard: board, isCurrent: { target.current }, open: { target.opened = $0 },
      export: { url, action in
        #expect(url == image)
        target.transfers.append(action)
      })
    @MainActor func invoke(_ title: String) throws {
      let item = try #require(menu.item(withTitle: ShellL10n.string(title)))
      _ = (item.target as? NSObject)?.perform(item.action, with: item)
    }
    try invoke("Copy Link Address")
    #expect(board.string(forType: .string) == "https://example.org/other?utm_medium=ad&id=3")
    try invoke("Copy Clean Link")
    #expect(board.string(forType: .string) == "https://example.org/other?id=3")
    try invoke("Copy Link as Markdown")
    #expect(board.string(forType: .string) == hit.markdownLink)
    try invoke("Copy as Plain Text")
    #expect(board.string(forType: .string) == hit.selection)
    try invoke("Copy as Markdown")
    #expect(board.string(forType: .string) == hit.markdown)
    try invoke("Copy Quote with Source")
    #expect(board.string(forType: .string) == hit.quote)
    try invoke("Open Image in New Tab")
    #expect(target.opened == image)
    #expect(target.transfers.isEmpty)
    try invoke("Copy Image")
    try invoke("Download Image")
    target.current = false
    try invoke("Download Image")
    #expect(target.transfers == [.copy, .download])
    try invoke("Copy Image Address")
    #expect(board.string(forType: .string) == hit.quote)
  }

  @Test func latePageReplyFallsBackAndTimelySiteMenuWins() async {
    let (blocked, release) = AsyncStream<Void>.makeStream()
    let result = await PageContextLookup.limited(to: .milliseconds(10)) {
      var next = blocked.makeAsyncIterator()
      _ = await next.next()
      return .siteMenu
    }
    release.finish()
    guard case .page = result else {
      Issue.record("Late context result must leave the standard page menu available")
      return
    }
    guard case .siteMenu = await PageContextLookup.limited(operation: { .siteMenu }) else {
      Issue.record("A timely page-owned menu must suppress fallback")
      return
    }
  }

  @Test func onlyReadsImageInOriginalFrame() throws {
    let frame: [String: Any] = ["url": page.absoluteString, "id": "root"]
    func tree(_ type: String) -> [String: Any] {
      ["frameTree": ["frame": frame, "resources": [["url": image.absoluteString, "type": type]]]]
    }
    #expect(PageContextImage.frameID(in: tree("Image"), page: page, image: image) == "root")
    #expect(PageContextImage.frameID(in: tree("Script"), page: page, image: image) == nil)
    #expect(PageContextImage.frameID(in: tree("Image"), page: image, image: image) == nil)
    #expect(PageContextImage.frameID(in: tree("Image"), page: page, image: page) == nil)
  }

  @Test func imageCopiesPixelsAndDownloadsWithoutOverwriting() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = try #require(PageContextImage(encoded: pixel))
    #expect(
      PageContextImage(encoded: Data("<script>bad</script>".utf8).base64EncodedString()) == nil)
    let previous = board.changeCount
    board.clearContents()
    board.setString("newer copy", forType: .string)
    #expect(!file.copy(to: board, ifUnchangedSince: previous))
    #expect(board.string(forType: .string) == "newer copy")
    #expect(file.copy(to: board, ifUnchangedSince: board.changeCount))
    #expect(NSImage(pasteboard: board)?.size.width == 1)
    #expect(board.string(forType: .string) == nil)
    let first = try await file.save(in: directory, source: image)
    let next = try await file.save(in: directory, source: image)
    #expect(first != next)
    #expect(first.lastPathComponent == "photo.png")
    #expect(try Data(contentsOf: first) == Data(base64Encoded: pixel))
    #expect(try Data(contentsOf: next) == Data(base64Encoded: pixel))
  }
}
