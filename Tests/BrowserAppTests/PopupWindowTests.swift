// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import SwiftUI
import Testing

@testable import ArcusisBrowser

/// A `window.open` popup that names a size gets a window around a page of that size (#3949).
@Suite @MainActor
struct PopupWindowTests {
  @Test func sizedPopupWindowFitsThePageAndHidesTheSidebar() throws {
    let fixture = try PopupFixture()
    defer { fixture.cleanUp() }
    let popup = try fixture.request(
      bounds: ARCRequestedWindowBounds(
        contentSize: NSSize(width: 360, height: 600), hasOrigin: true,
        origin: NSPoint(x: 200, y: 150)))
    let window = popup.window
    let titlebar = window.frame.height - window.contentLayoutRect.height
    let chrome = BrowserChromeLayout.popupChromeSize(titlebarHeight: titlebar)
    #expect(window.frame.width == 360 + chrome.width)
    #expect(window.frame.height == 600 + chrome.height)
    #expect(window.minSize.width <= window.frame.width)
    #expect(!popup.store.sidebarIsVisible)

    // A popup is smaller than the smallest window Shaar restores, which must not be an error.
    fixture.host.persistQuitSnapshot()
    #expect(fixture.host.lastError == nil)
    #expect(fixture.workspace.workspace.window(popup.id)?.geometry == nil)
  }

  @Test func requestWithoutBoundsKeepsTheFullWindow() throws {
    let fixture = try PopupFixture()
    defer { fixture.cleanUp() }
    for type in ["popup", "normal"] {
      let opened = try fixture.request(type: type, bounds: nil)
      #expect(opened.window.frame.size == NSSize(width: 1200, height: 700))
      #expect(opened.store.sidebarIsVisible)
    }
  }

  @Test(arguments: [
    NSSize(width: 360, height: 600), NSSize(width: 240, height: 320),
    NSSize(width: 1000, height: 640),
  ])
  func windowChromeLeavesThePageItsRequestedSize(page: NSSize) throws {
    let store = BrowserStore.preview(showCommand: false)
    store.sidebarIsVisible = false
    // The titlebar height is only known from a window, so measure one before sizing it.
    let sample = TitledWindowCapture(EmptyView(), size: NSSize(width: 400, height: 400))
    let chrome = BrowserChromeLayout.popupChromeSize(titlebarHeight: sample.titlebarHeight)
    sample.close()
    let size = NSSize(width: page.width + chrome.width, height: page.height + chrome.height)
    let capture = TitledWindowCapture(
      BrowserWindow(store: store).transaction { $0.disablesAnimations = true }, size: size)
    defer { capture.close() }
    let image = FileManager.default.temporaryDirectory.appending(path: "popup-\(UUID()).png")
    defer { try? FileManager.default.removeItem(at: image) }
    let bitmap = try capture.render(to: image)
    #expect(!capture.window.isVisible)
    #expect(capture.window.frame.size == size)

    // The card's border covers up to one point of the page on each edge.
    let inset = BrowserChromeLayout.pageCardInset
    let row = size.height - inset - 24
    let extent = try #require(
      PageContentExtent(in: bitmap, column: size.width - inset - 12, startingAt: row))
    #expect(abs(extent.height - page.height) <= 2)
    #expect(abs(extent.bottom - (size.height - inset)) <= 1)
    #expect(isPage(bitmap, x: inset + 2, y: row))
    #expect(!isPage(bitmap, x: inset - 2, y: row))
    #expect(isPage(bitmap, x: size.width - inset - 2, y: row))
    #expect(!isPage(bitmap, x: size.width - inset + 2, y: row))
  }

  private func isPage(_ bitmap: NSBitmapImageRep, x: CGFloat, y: CGFloat) -> Bool {
    let color = bitmap.colorAt(x: Int(x * 2), y: Int(y * 2))?.usingColorSpace(.deviceRGB)
    return color.map { min($0.redComponent, $0.greenComponent, $0.blueComponent) > 0.99 } ?? false
  }
}

@MainActor
private final class PopupFixture {
  let root = FileManager.default.temporaryDirectory.appending(path: "popup-\(UUID())")
  let workspace: BrowserWorkspaceStore
  let runtime = PopupRuntime()
  let host: NativeBrowserHost

  init() throws {
    workspace = try BrowserWorkspaceStore(
      file: WorkspaceFile(
        url: root.appending(path: "workspace.json"),
        legacySessionURL: root.appending(path: "session.json")),
      initialSession: BrowserSession.fresh())
    host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
      presentation: .hiddenProbe, usesPrimaryWindow: false,
      screens: { [NSRect(x: 0, y: 0, width: 1600, height: 1000)] })
    try host.restore()
    host.contexts.values.first?.window.setFrame(
      NSRect(x: 100, y: 200, width: 1200, height: 700), display: false)
  }

  func request(type: String = "popup", bounds: ARCRequestedWindowBounds?) throws
    -> NativeBrowserContext
  {
    let source = try #require(host.contexts.values.first)
    let profile = source.store.session.selectedSpace.profileID.uuidString
    let nativeID = try #require(runtime.onWindowRequest?(profile, type, true, bounds))
    return try #require(host.contexts.values.first { $0.nativeID == nativeID })
  }

  func cleanUp() {
    host.detach()
    for window in runtime.windows.values { window.close() }
    try? FileManager.default.removeItem(at: root)
  }
}

private final class PopupRuntime: ARCShaarRuntime, @unchecked Sendable {
  var windows: [String: NSWindow] = [:]

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {}
  override func createWindowID(_ windowID: String) throws {
    MainActor.assumeIsolated {
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720),
        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      windows[windowID] = window
    }
  }
  override func closeWindowID(_ windowID: String) -> Bool { true }
  override func isWindowOpenID(_ windowID: String) -> Bool { windows[windowID] != nil }
  override func window(forID windowID: String) -> NSWindow? { windows[windowID] }
  override func hostView(forWindowID windowID: String) -> NSView? {
    MainActor.assumeIsolated { windows[windowID]?.contentView }
  }
}
