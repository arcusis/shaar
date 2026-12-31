// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite(.serialized)
@MainActor
struct MenuDirectionTests {
  @Test func contextMenuAndSubmenuFlipToRightToLeftWhenTrackingInHebrew() throws {
    MenuDirection.resetForTesting()
    defer { MenuDirection.resetForTesting() }

    MenuDirection.start(for: .hebrew)
    let observer = try #require(MenuDirection.observer)
    MenuDirection.start(for: .hebrew)
    #expect(MenuDirection.observer === observer)

    let menu = try makeSwiftUIContextMenu(layoutDirection: .rightToLeft)
    let submenu = try #require(menu.items.compactMap(\.submenu).first)

    NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu)

    #expect(menu.userInterfaceLayoutDirection == .rightToLeft)
    #expect(submenu.userInterfaceLayoutDirection == .rightToLeft)
  }

  @Test func englishShaarKeepsChromeAndRTLWebPageMenusLeftToRight() throws {
    MenuDirection.resetForTesting()
    defer { MenuDirection.resetForTesting() }

    MenuDirection.start(for: .english)
    #expect(MenuDirection.observer == nil)

    // Shaar chrome context menu in English stays LTR.
    let chromeMenu = try makeSwiftUIContextMenu(layoutDirection: .leftToRight)
    NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: chromeMenu)
    #expect(chromeMenu.userInterfaceLayoutDirection == .leftToRight)

    // An RTL web page inside English Shaar must NOT flip the browser context menu to RTL.
    let pageView = ChromiumPageContainerView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    pageView.userInterfaceLayoutDirection = .rightToLeft
    pageView.contextMenuActions = ChromiumPageContextMenuActions(
      canGoBack: { true }, currentURL: { URL(string: "https://he.example.test/") })
    let pageMenu = try #require(pageView.makeContextMenu())
    NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: pageMenu)
    #expect(pageMenu.userInterfaceLayoutDirection == .leftToRight)
  }

  @Test func hebrewShaarFlipsLTRWebPageContextMenuToRightToLeft() throws {
    MenuDirection.resetForTesting()
    defer { MenuDirection.resetForTesting() }

    MenuDirection.start(for: .hebrew)

    // An LTR web page inside Hebrew Shaar still gets RTL browser menus because Shaar UI is Hebrew.
    let pageView = ChromiumPageContainerView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    pageView.userInterfaceLayoutDirection = .leftToRight
    pageView.contextMenuActions = ChromiumPageContextMenuActions(
      canGoBack: { true }, currentURL: { URL(string: "https://en.example.test/") })
    let pageMenu = try #require(pageView.makeContextMenu())
    NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: pageMenu)
    #expect(pageMenu.userInterfaceLayoutDirection == .rightToLeft)
  }

  @Test func hebrewShaarLeavesMainMenuBarUntouched() {
    MenuDirection.resetForTesting()
    defer { MenuDirection.resetForTesting() }

    MenuDirection.start(for: .hebrew)
    let previousMain = NSApp.mainMenu
    let main = NSMenu(title: "Main")
    main.userInterfaceLayoutDirection = .leftToRight
    NSApp.mainMenu = main
    defer { NSApp.mainMenu = previousMain }

    NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: main)
    #expect(main.userInterfaceLayoutDirection == .leftToRight)
  }

  private func makeSwiftUIContextMenu(layoutDirection: LayoutDirection) throws -> NSMenu {
    let view = Text("Tab")
      .frame(width: 200, height: 40)
      .contextMenu {
        Button("Duplicate", systemImage: "plus.square.on.square") {}
        Menu("Move to Space") {
          Button("Work", systemImage: "briefcase") {}
        }
      }
      .environment(\.layoutDirection, layoutDirection)

    let host = NSHostingView(rootView: view)
    let window = NSWindow(
      contentRect: NSRect(x: -10000, y: -10000, width: 200, height: 40),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    host.layoutSubtreeIfNeeded()

    let event = try #require(
      NSEvent.mouseEvent(
        with: .rightMouseDown, location: NSPoint(x: 100, y: 20), modifierFlags: [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil,
        eventNumber: 1, clickCount: 1, pressure: 1))
    let hit = host.hitTest(NSPoint(x: 100, y: 20)) ?? host
    return try #require(hit.menu(for: event))
  }
}
