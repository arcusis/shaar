// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

/// The page of a private window in its own fullscreen window (#4094).
@Suite @MainActor
struct PrivateFullscreenWindowTests {
  @Test(arguments: [BrowserMenuCommand.closeTab, .closeWindow, .fullScreen])
  func commandsEndTheFullscreenAndKeepTheTab(command: BrowserMenuCommand) async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let own = try await fixture.enterFullscreen()
    #expect(fixture.page.window === own)
    #expect(fixture.host.activeOwner?.windowID == fixture.owner.windowID)
    #expect(!fixture.store.htmlFullscreenFillsWindow)
    #expect(fixture.store.pageWindowTabID == fixture.tab)

    fixture.host.perform(command)
    #expect(!fixture.store.isHTMLFullscreen)
    await mainQueueTurns()
    own.finishExit()
    await mainQueueTurns()
    #expect(fixture.owner.htmlFullscreen.pageWindow == nil)
    #expect(fixture.store.session.selectedPage?.tab.id == fixture.tab)
    #expect(fixture.host.windowCount == 1)
    #expect(!fixture.owner.pageWindows.isObserving)
    #expect(fixture.runtime.windows.isEmpty)
  }

  @Test func commandOfTheWindowRunsOnceThePageIsBack() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let own = try await fixture.enterFullscreen()
    fixture.host.perform(.newTab)
    #expect(!fixture.store.commandIsOpen)
    await mainQueueTurns()
    own.finishExit()
    await mainQueueTurns()
    #expect(fixture.store.commandIsOpen)
  }

  @Test func closedWindowLeavesNoPageWindowBehind() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let own = try await fixture.enterFullscreen()
    let owner = fixture.owner
    fixture.runtime.onPrivateWindowClosed?(owner.contextID, owner.windowID)
    #expect(fixture.host.windowCount == 0)
    #expect(owner.htmlFullscreen.pageWindow == nil)
    #expect(fixture.page.window == nil)
    #expect(fixture.runtime.windows.isEmpty)
    #expect(own.contentView?.subviews.contains { $0 === fixture.page } != true)
  }

  @Test func pageWindowTellsNoMoreThanItsBrowserWindow() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let own = try await fixture.enterFullscreen()
    // The browser window gets the title of its page when it is laid out, which can be later.
    #expect([ProductIdentity.name, fixture.owner.window.title].contains(own.title))
    #expect(!own.isRestorable)
    #expect(own.representedURL == nil)
  }
}

@MainActor
private final class Fixture {
  let runtime = PrivatePageWindowRuntime()
  let host: PrivateBrowserHost
  let owner: PrivateBrowserHost.Owner
  let tab: UUID
  var store: BrowserStore { owner.store }
  var page: NSView { runtime.page }

  init() throws {
    // The clock stands still, so a slow machine cannot run into a limit of the controller.
    let start = ContinuousClock.now
    host = PrivateBrowserHost(
      runtime: runtime, keyWindow: { [runtime] in runtime.newestKeyWindow },
      fullscreen: { HTMLFullscreenWindowController(host: $0.host, now: { start }) },
      sourceProfileID: { UUID().uuidString })
    host.installCallbacks()
    try host.openWindow()
    owner = try #require(host.ownedWindows.first)
    tab = try #require(owner.store.session.selectedPage?.tab.id)
  }

  func enterFullscreen() async throws -> OnScreenWindowDouble {
    store.receiveHTMLFullscreen(tab, active: true)
    await mainQueueTurns()
    let own = try #require(owner.htmlFullscreen.pageWindow as? OnScreenWindowDouble)
    runtime.privateWindow?.key = false
    own.finishEntry()
    await mainQueueTurns()
    #expect(store.htmlFullscreenPresented)
    return own
  }

  func cleanUp() {
    // A panel or text field in a window that claims to be key would take the focus elsewhere.
    store.dismissCommand()
    host.detach()
    for window in runtime.created + [runtime.privateWindow].compactMap({ $0 }) {
      window.key = false
      window.shown = false
      window.contentView = nil
      window.close()
    }
  }
}

private final class PrivatePageWindowRuntime: PageWindowRuntime, @unchecked Sendable {
  private(set) var privateWindow: OnScreenWindowDouble?
  let page = MainActor.assumeIsolated { NSView() }

  @MainActor var newestKeyWindow: NSWindow? {
    let browser = [privateWindow].compactMap { $0 }.filter(\.key)
    return (browser + windows.values.filter(\.key)).max { $0.keyOrder < $1.keyOrder }
  }

  override func createPrivateContextID(
    _ contextID: String, sourceProfileID: String,
    completion: @escaping @MainActor @Sendable (Bool, Error?) -> Void
  ) {
    MainActor.assumeIsolated { completion(true, nil) }
  }

  override func createPrivateWindowID(
    _ windowID: String, contextID: String, tabID: String, url: String
  ) throws {
    privateWindow = MainActor.assumeIsolated {
      let window = OnScreenWindowDouble(
        contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      return window
    }
  }

  override func window(forPrivateWindowID windowID: String, contextID: String) -> NSWindow? {
    privateWindow
  }

  override func hostView(forPrivateWindowID windowID: String, contextID: String) -> NSView? {
    MainActor.assumeIsolated { privateWindow?.contentView }
  }

  override func view(
    forPrivateTabID tabID: String, windowID: String, contextID: String
  ) -> NSView? { page }

  override func releasePrivateContextID(_ contextID: String) -> Bool { true }
}
