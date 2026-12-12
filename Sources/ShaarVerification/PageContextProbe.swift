// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import ChromiumBridgeVerification
import ObjectiveC.runtime

@testable import ArcusisBrowser

@MainActor private var inspectPageMenu: (@MainActor (NSMenu, NSView) -> Void)?

/// Inspect while Chromium's controller and action targets are still alive. Never track a menu.
@MainActor private final class MenuInterceptor: NSObject {
  @objc static func capture(_ menu: NSMenu, withEvent event: NSEvent, forView view: NSView) {
    inspectPageMenu?(menu, view)
  }

  static var method: Method? {
    class_getClassMethod(self, #selector(capture(_:withEvent:forView:)))
  }
}

/// Chromium resolves its pasteboard in the browser process. Redirect the getter before
/// loading Chromium, and never restore it in this single-use process, even on failure.
private final class ProbePasteboard: NSObject {
  // Initialize once on the main thread. The Objective-C getter may run on another thread.
  nonisolated(unsafe) private static let board = NSPasteboard.withUniqueName()

  @objc static func redirectedBoard() -> NSPasteboard { ProbePasteboard.board }

  private typealias NamedGetter =
    @convention(c) (
      AnyObject, Selector, NSString
    ) -> Unmanaged<NSPasteboard>
  private static let namedSelector = NSSelectorFromString("pasteboardWithName:")
  private static var namedGetter: Method? {
    class_getClassMethod(NSPasteboard.self, namedSelector)
  }
  private static var namedReplacement: Method? {
    class_getClassMethod(self, #selector(redirectedNamedBoard(_:)))
  }
  private static let originalNamed: NamedGetter? = namedGetter.map {
    unsafeBitCast(method_getImplementation($0), to: NamedGetter.self)
  }

  @objc static func redirectedNamedBoard(_ name: NSString) -> NSPasteboard {
    guard (name as String) != NSPasteboard.Name.general.rawValue,
      let original = ProbePasteboard.originalNamed
    else { return ProbePasteboard.board }
    return original(NSPasteboard.self as AnyObject, ProbePasteboard.namedSelector, name)
      .takeUnretainedValue()
  }

  private static var getter: Method? {
    class_getClassMethod(NSPasteboard.self, NSSelectorFromString("generalPasteboard"))
  }

  private static var replacement: Method? {
    class_getClassMethod(self, #selector(redirectedBoard))
  }

  @MainActor static func install() -> Bool {
    guard Thread.isMainThread, let getter, let replacement,
      let namedGetter, let namedReplacement, method_getNumberOfArguments(namedGetter) == 3,
      originalNamed != nil,
      method_getNumberOfArguments(getter) == 2, let encoding = method_getTypeEncoding(getter),
      String(cString: encoding).hasPrefix("@"), board.name != .general
    else { return false }
    method_setImplementation(namedGetter, method_getImplementation(namedReplacement))
    method_setImplementation(getter, method_getImplementation(replacement))
    return verifiedBoard != nil
  }

  @MainActor static var verifiedBoard: NSPasteboard? {
    // Never resolve .general unless the class method points at our getter.
    guard let getter, let replacement, let namedGetter, let namedReplacement,
      unsafeBitCast(method_getImplementation(getter), to: UInt.self)
        == unsafeBitCast(method_getImplementation(replacement), to: UInt.self),
      unsafeBitCast(method_getImplementation(namedGetter), to: UInt.self)
        == unsafeBitCast(method_getImplementation(namedReplacement), to: UInt.self),
      board.name != .general, NSPasteboard.general === board,
      NSPasteboard(name: .general) === board
    else { return nil }
    return board
  }
}

/// Inspect actual renderer hit points and dispatch menu commands without displaying a menu.
@MainActor
struct PageContextProbe {
  let engine: BrowserEngine
  let store: BrowserStore
  let root: URL
  let fixture: URL

  private static var windowGuardActive = false

  private static var interceptionActive: Bool {
    let selector = NSSelectorFromString("popUpContextMenu:withEvent:forView:")
    guard let method = class_getClassMethod(NSMenu.self, selector),
      let replacement = MenuInterceptor.method
    else { return false }
    return unsafeBitCast(method_getImplementation(method), to: UInt.self)
      == unsafeBitCast(method_getImplementation(replacement), to: UInt.self)
  }

  static func permitsInterception(
    _ fixture: URL, bundleIdentifier: String?, environment: [String: String]
  ) -> Bool {
    bundleIdentifier == "com.arcusis.browser.verification"
      && environment["SHAAR_ENGINE_TESTING"] == "1" && environment["SHAAR_PAGE_MENU_PROBE"] == "1"
      && EngineProbeFixtureURL.isLoopback(fixture) && fixture.path == "/account"
      && fixture.user == nil && fixture.password == nil && fixture.query == nil
      && fixture.fragment == nil
  }

  /// Keep both guards in place through engine shutdown, including timeout and failure paths.
  static func prepare(_ fixture: URL) throws -> () -> Void {
    let selector = NSSelectorFromString("popUpContextMenu:withEvent:forView:")
    guard
      permitsInterception(
        fixture, bundleIdentifier: Bundle.main.bundleIdentifier,
        environment: ProcessInfo.processInfo.environment),
      let method = class_getClassMethod(NSMenu.self, selector),
      let replacement = MenuInterceptor.method,
      method_getNumberOfArguments(method) == 5, let encoding = method_getTypeEncoding(method),
      String(cString: encoding).hasPrefix("v"), !interceptionActive
    else { throw Failure("Cannot safely intercept the verification page menu") }
    let native = try usesNativeEngine()
    guard !native || ProbePasteboard.install() else {
      throw Failure("Native clipboard redirect is unavailable")
    }
    let guardWindows = try HiddenWindowOrderGuard.install()
    windowGuardActive = true
    let original = method_getImplementation(method)
    method_setImplementation(method, method_getImplementation(replacement))
    return {
      inspectPageMenu = nil
      windowGuardActive = false
      method_setImplementation(method, original)
      guardWindows.restore()
    }
  }

  func run() async throws -> [String] {
    // Releasing a pasteboard notifies Chromium's change observer synchronously.
    // Finish that work while its UI task runner still exists. Keep the redirect
    // installed for the remainder of the verification process.
    defer { ProbePasteboard.verifiedBoard?.releaseGlobally() }
    guard NSApp.windows.allSatisfy({ !$0.isVisible }) else { throw Failure("Visible window") }
    let native = try checkMenuProtocol()
    var checks = [
      native
        ? "Engine .58 registered the page menu protocol and synchronous extension selector"
        : "Engine .56 has no native page menu protocol and retains the fallback"
    ]
    let url = fixture.appending(path: "page-context")
    store.perform(.open(url))
    guard let tab = store.session.selectedPage?.tab.id else { throw Failure("No fixture tab") }
    let board = NSPasteboard.withUniqueName()
    guard board.name != .general else { throw Failure("Expected a unique fallback pasteboard") }
    defer { board.releaseGlobally() }
    let connection = InspectorConnection(engine: engine)
    try await wait("Loaded selected fixture tab") {
      guard let target = engine.siteControlTarget, target.tabID == tab, target.url == url else {
        return false
      }
      return connection.isReady(for: target)
    }
    guard let target = engine.siteControlTarget, target.tabID == tab, target.url == url else {
      throw Failure("Fixture selection changed")
    }
    let script = """
      (() => {
        const image = document.querySelector('#image');
        if (document.documentElement.dataset.arcusisFixture !== 'v1' ||
            image?.naturalWidth !== 1 || image?.naturalHeight !== 1) return null;
        const selection = getSelection();
        selection.selectAllChildren(document.querySelector('#parity-action'));
        window.menuHits = [];
        document.addEventListener('contextmenu', event => {
          if (event.isTrusted && event.button === 2 && event.target.id === 'parity-action')
            window.menuHits.push(event.target.tagName);
        }, true);
        function center(rect) {
          return [(rect.x + rect.width / 2) / innerWidth, (rect.y + rect.height / 2) / innerHeight];
        }
        return {
          points: {
            text: center(selection.getRangeAt(0).getBoundingClientRect()),
            image: center(image.getBoundingClientRect()),
            editor: center(document.querySelector('#editor').getBoundingClientRect())
          }
        };
      })()
      """
    let reply = try await connection.call(
      "Runtime.evaluate", params: ["expression": script, "returnByValue": true], target: target)
    @MainActor func menu(at key: String) async throws -> NSMenu {
      let point = try Self.fixturePoint(key, in: reply)
      guard let page = engine.runtime.view(forTabID: tab.uuidString),
        let context = ChromiumPage.contextMenuActions(
          engine: engine, tabID: tab, pasteboard: board
        ).pageContext(page), context.isCurrent
      else { throw Failure("No current page menu target at \(key)") }
      context.watchClick()
      let menu = NSMenu()
      menu.autoenablesItems = false
      guard await context.populate(menu, x: point.x, y: point.y) else {
        throw Failure("Menu unexpectedly suppressed at \(key)")
      }
      return menu
    }
    let text = try await menu(at: "text")
    try invoke("Copy as Plain Text", in: text)
    guard board.string(forType: .string) == "Shaar [text]" else { throw Failure("Plain text") }
    try invoke("Copy as Markdown", in: text)
    guard board.string(forType: .string) == #"Shaar \[text\]"# else { throw Failure("Markdown") }
    try invoke("Copy Quote with Source", in: text)
    guard board.string(forType: .string) == #"> Shaar \[text\]"# + "\n\n<\(url.absoluteString)>"
    else { throw Failure("Quote with source") }

    let editor = try await menu(at: "editor")
    guard editor.items.isEmpty else { throw Failure("Editor exposed page actions") }
    let image = try await menu(at: "image")
    guard image.item(withTitle: ShellL10n.string("Copy as Plain Text")) == nil else {
      throw Failure("Unrelated text selection leaked into image commands")
    }
    try invoke("Copy Clean Link", in: image)
    guard
      board.string(forType: .string)
        == URL(string: "/article?id=3", relativeTo: fixture)?.absoluteString
    else { throw Failure("Image hyperlink clean copy") }
    try invoke("Copy Image", in: image)
    try await wait("Image pixels on private pasteboard") {
      guard let data = board.data(forType: .tiff), let bitmap = NSBitmapImageRep(data: data) else {
        return false
      }
      return bitmap.pixelsWide == 1 && bitmap.pixelsHigh == 1
        && board.string(forType: .string) == nil
    }

    let folder = root.appending(path: "PageDownloads", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    store.preferences.setDownloadDirectory(folder, for: target.profileID)
    defer { store.preferences.setDownloadDirectory(nil, for: target.profileID) }
    guard
      store.preferences.downloadDirectory(for: target.profileID)?.resolvingSymlinksInPath().path
        == folder.resolvingSymlinksInPath().path
    else { throw Failure("Temporary download preference is unavailable") }
    if native {
      guard let expectedPixel = Self.pixel(on: board) else {
        throw Failure("Missing fixture pixel")
      }
      checks += try await verifyNativeMenus(
        target, connection: connection, fallback: image, expectedPixel: expectedPixel)
    } else {
      try invoke("Download Image", in: image)
    }
    try await wait("Download Image saves to the fixture profile folder") {
      store.toast == ShellL10n.string("Image downloaded")
        && FileManager.default.fileExists(atPath: folder.appending(path: "menu.png").path)
    }

    guard let other = store.session.spaces.first(where: { $0.profileID != target.profileID }) else {
      throw Failure("Missing second profile")
    }
    let count = board.changeCount
    store.perform(.space(other.id))
    try invoke("Copy as Plain Text", in: text)
    guard store.session.selectedSpace.profileID == other.profileID, board.changeCount == count,
      NSApp.windows.allSatisfy({ !$0.isVisible })
    else { throw Failure("Stale action or visible window") }
    return checks + [
      "Renderer selection copies plain text, Markdown and a quote with the fixture URL",
      "Editable controls and unrelated selections expose no selected-text commands",
      "Fallback image link drops tracking and Copy Image writes one pixel to a private pasteboard",
      "Download Image writes the selected profile's temporary directory",
      "Switching profiles invalidates the previous menu with all windows hidden",
    ]
  }

  static func fixturePoint(_ key: String, in reply: [String: Any]) throws -> (x: Double, y: Double)
  {
    guard let result = reply["result"] as? [String: Any],
      let value = result["value"] as? [String: Any],
      let points = value["points"] as? [String: [Double]]
    else { throw Failure("Could not measure the authored selection and loaded image") }
    guard let point = points[key], point.count == 2, point.allSatisfy({ (0...1).contains($0) })
    else { throw Failure("No current page menu target at \(key)") }
    return (point[0], point[1])
  }

  static func usesNativeEngine(resources: URL? = Bundle.main.resourceURL) throws -> Bool {
    guard let resources,
      let pin = try JSONSerialization.jsonObject(
        with: Data(contentsOf: resources.appending(path: "ChromiumEngine/pin.json"))
      ) as? [String: Any], let tag = pin["releaseTag"] as? String
    else { throw Failure("Missing verification engine pin") }
    switch tag {
    case "engine-157.0.8103.51-shaar.56": return false
    case "engine-157.0.8103.51-shaar.58": return true
    default: throw Failure("Unexpected page menu verification engine: \(tag)")
    }
  }

  private func checkMenuProtocol() throws -> Bool {
    let marker = NSProtocolFromString("ShaarPageMenuExtension")
    if try Self.usesNativeEngine() {
      let selector = #selector(ChromiumPageContainerView.extendPageMenu(_:from:context:))
      guard let marker,
        protocol_getMethodDescription(marker, selector, true, true).name == selector,
        ProbePasteboard.verifiedBoard != nil
      else { throw Failure("Missing native page menu extension on .58") }
      return true
    }
    guard marker == nil else { throw Failure("Unexpected native menu protocol on .56") }
    return false
  }

  private static func pixel(on board: NSPasteboard) -> [Int]? {
    guard board.name != .general, let data = board.data(forType: .png) ?? board.data(forType: .tiff)
    else { return nil }
    return pixel(in: data)
  }

  static func pixel(in data: Data) -> [Int]? {
    guard let bitmap = NSBitmapImageRep(data: data), bitmap.pixelsWide == 1, bitmap.pixelsHigh == 1,
      let color = bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB)
    else { return nil }
    return [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent]
      .map { Int(($0 * 255).rounded()) }
  }

  static func nativeActions(
    in items: [NSMenuItem], expected: [String], command: NSObject, selector: Selector
  ) -> ArraySlice<NSMenuItem>? {
    let actions = items.suffix(expected.count)
    guard actions.map(\.title) == expected.map(ShellL10n.string),
      items.dropLast(expected.count).last?.isSeparatorItem == true,
      actions.allSatisfy({ item in
        guard let owner = item.target as? NSObject else { return false }
        return item.isEnabled && item.action == selector && type(of: owner) == type(of: command)
          && (item.representedObject as? NSObject) === owner
      })
    else { return nil }
    return actions
  }

  static func chromiumCopyImage(
    in items: ArraySlice<NSMenuItem>, excluding selector: Selector
  ) -> (item: NSMenuItem, controller: NSObject, action: Selector)? {
    let stock = items.filter {
      ["Copy Image", ShellL10n.string("Copy Image")].contains($0.title)
    }
    guard stock.count == 1, let copy = stock.first, copy.isEnabled,
      let action = copy.action, action != selector,
      let controller = copy.target as? NSObject, controller.responds(to: action)
    else { return nil }
    return (copy, controller, action)
  }

  private func verifyNativeMenus(
    _ target: SiteControlTarget, connection: InspectorConnection, fallback: NSMenu,
    expectedPixel: [Int]
  ) async throws -> [String] {
    let tab = target.tabID.uuidString
    guard let board = ProbePasteboard.verifiedBoard,
      let runtime = engine.runtime as? ARCShaarRuntime,
      let page = runtime.view(forTabID: tab), let window = runtime.window,
      let reference = fallback.item(withTitle: ShellL10n.string("Download Image")),
      let command = reference.target as? NSObject, let selector = reference.action
    else { throw Failure("Missing native page or fallback command") }
    try await wait("Hidden Chromium page did not attach to its menu host") {
      runtime.hostView?.layoutSubtreeIfNeeded()
      guard let host = page.superview as? ChromiumPageContainerView else { return false }
      return page.window === window && host.pageView === page && !page.isHiddenOrHasHiddenAncestor
        && !host.usesFallbackMenu(for: page)
    }

    @MainActor func click(expected: [String], download: Bool) async throws -> String {
      guard Self.windowGuardActive, Self.interceptionActive,
        ProbePasteboard.verifiedBoard === board, engine.siteControlTarget == target,
        runtime.view(forTabID: tab) === page,
        NSApp.windows.allSatisfy({ !$0.isVisible }), inspectPageMenu == nil
      else { throw Failure("Page menu target changed or window became visible") }
      var result: Result<String, Error>?
      var imageRevision: Int?
      inspectPageMenu = { menu, source in
        guard result == nil, source === page || source.isDescendant(of: page),
          source.window === window, !window.isVisible, Self.windowGuardActive,
          Self.interceptionActive, ProbePasteboard.verifiedBoard === board,
          (try? Self.usesNativeEngine()) == true
        else {
          result = .failure(Failure("Unexpected menu or source view"))
          return
        }
        guard
          let actions = Self.nativeActions(
            in: menu.items, expected: expected, command: command, selector: selector)
        else {
          result = .failure(Failure("Missing Shaar menu actions: \(menu.items.map(\.title))"))
          return
        }
        if download {
          guard
            let copy = Self.chromiumCopyImage(
              in: menu.items.dropLast(expected.count), excluding: selector),
            let item = actions.last, let owner = item.target as? NSObject
          else {
            result = .failure(Failure("Expected one Chromium Copy Image action"))
            return
          }
          _ = owner.perform(selector, with: item)
          guard ProbePasteboard.verifiedBoard === board, Self.windowGuardActive,
            Self.interceptionActive, NSApp.windows.allSatisfy({ !$0.isVisible })
          else {
            result = .failure(Failure("Lost isolation before Chromium Copy Image"))
            return
          }
          imageRevision = board.clearContents()
          _ = copy.controller.perform(copy.action, with: copy.item)
        } else {
          let values = [
            "Shaar [text]", #"Shaar \[text\]"#,
            #"> Shaar \[text\]"# + "\n\n<\(target.url.absoluteString)>",
          ]
          for (item, value) in zip(actions, values) {
            guard ProbePasteboard.verifiedBoard === board, let owner = item.target as? NSObject
            else {
              result = .failure(Failure("Lost isolation before selection copy"))
              return
            }
            board.clearContents()
            _ = owner.perform(selector, with: item)
            guard board.string(forType: .string) == value else {
              result = .failure(Failure("Native selection copy failed for \(item.title)"))
              return
            }
          }
        }
        result = .success(expected.joined(separator: ", "))
      }
      defer { inspectPageMenu = nil }
      let submitted: Bool = await withCheckedContinuation { continuation in
        runtime.submitTrustedProbeClick(inTabID: tab, elementID: "parity-action") {
          continuation.resume(returning: $0)
        }
      }
      guard submitted else { throw Failure("Trusted menu click was rejected") }
      try await wait("Chromium never attempted to display the page menu") { result != nil }
      guard let result else { throw Failure("Missing intercepted menu") }
      let titles = try result.get()
      if download {
        guard let imageRevision else { throw Failure("Chromium Copy Image was not dispatched") }
        try await wait("Missing Chromium Copy Image pixels on the isolated pasteboard") {
          ProbePasteboard.verifiedBoard === board && board.changeCount != imageRevision
            && Self.pixel(on: board) == expectedPixel
        }
      }
      return titles
    }

    @MainActor func evaluate(_ expression: String) async throws -> String? {
      let reply = try await connection.call(
        "Runtime.evaluate", params: ["expression": expression, "returnByValue": true],
        target: target)
      return (reply["result"] as? [String: Any])?["value"] as? String
    }

    let text = try await click(
      expected: ["Copy as Plain Text", "Copy as Markdown", "Copy Quote with Source"],
      download: false)
    let swap = """
      (() => {
        getSelection().removeAllRanges();
        document.querySelector('#parity-action').id = 'selection';
        document.querySelector('#image').id = 'parity-action';
        return window.menuHits.join(',');
      })()
      """
    guard try await evaluate(swap) == "SPAN" else { throw Failure("Missing trusted text event") }
    let image = try await click(
      expected: ["Copy Clean Link", "Copy Link as Markdown", "Download Image"], download: true)
    guard try await evaluate("window.menuHits.join(',')") == "SPAN,IMG" else {
      throw Failure("Missing trusted image event")
    }
    return [
      "Trusted renderer right-click on selection produced native menu actions \(text)",
      "Trusted renderer right-click on image preserved Chromium Copy Image and appended \(image)",
      "Native selection commands copied plain text, Markdown and quote to the isolated pasteboard",
      "Chromium Copy Image wrote matching pixels to the isolated pasteboard",
      "Invoked Shaar Download Image in Chromium's intercepted image menu",
    ]
  }

  private func invoke(_ key: String, in menu: NSMenu) throws {
    guard let item = menu.item(withTitle: ShellL10n.string(key)), item.isEnabled,
      let action = item.action, let target = item.target as? NSObject
    else { throw Failure("Missing menu command: \(key)") }
    _ = target.perform(action, with: item)
  }

  private func wait(_ check: String, until ready: @MainActor () -> Bool) async throws {
    for _ in 0..<300 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(50))
    }
    throw Failure(check)
  }

  private struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
  }
}
