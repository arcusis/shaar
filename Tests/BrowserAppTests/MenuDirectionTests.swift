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
  private final class FakeWebSelectDelegate: NSObject, NSMenuDelegate {}

  @Test func hebrewShaarFlipsSidebarContextMenuAndSubmenuToRightToLeft() throws {
    MenuDirection.resetForTesting()
    defer { MenuDirection.resetForTesting() }

    MenuDirection.start(for: .hebrew)
    let observer = try #require(MenuDirection.observer)
    MenuDirection.start(for: .hebrew)
    #expect(MenuDirection.observer === observer)

    let menu = try makeSwiftUIContextMenu(layoutDirection: .rightToLeft)
    let submenu = try #require(menu.items.compactMap(\.submenu).first)
    #expect(MenuDirection.isSwiftUIMenu(menu))

    NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu)

    #expect(menu.userInterfaceLayoutDirection == .rightToLeft)
    #expect(submenu.userInterfaceLayoutDirection == .rightToLeft)
  }

  @Test func hebrewShaarDoesNotFlipChromiumSelectPopupMenus() {
    MenuDirection.resetForTesting()
    defer { MenuDirection.resetForTesting() }

    MenuDirection.start(for: .hebrew)

    // English web page <select> popup menu in Hebrew Shaar: must stay LTR.
    let englishSelect = NSMenu(title: "")
    englishSelect.userInterfaceLayoutDirection = .leftToRight
    let delegate = FakeWebSelectDelegate()
    englishSelect.delegate = delegate
    englishSelect.addItem(withTitle: "Option A", action: nil, keyEquivalent: "")
    #expect(!MenuDirection.isSwiftUIMenu(englishSelect))
    NotificationCenter.default.post(
      name: NSMenu.didBeginTrackingNotification, object: englishSelect)
    #expect(englishSelect.userInterfaceLayoutDirection == .leftToRight)

    // Delegate-less Chromium <select> popup menu on an English page: must stay LTR.
    let plainSelect = NSMenu(title: "")
    plainSelect.userInterfaceLayoutDirection = .leftToRight
    plainSelect.addItem(withTitle: "Option B", action: nil, keyEquivalent: "")
    NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: plainSelect)
    #expect(plainSelect.userInterfaceLayoutDirection == .leftToRight)

    // Hebrew web page <select> popup menu in Hebrew Shaar: preserves its RTL direction.
    let hebrewSelect = NSMenu(title: "")
    hebrewSelect.userInterfaceLayoutDirection = .rightToLeft
    hebrewSelect.addItem(withTitle: "אפשרות א", action: nil, keyEquivalent: "")
    NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: hebrewSelect)
    #expect(hebrewSelect.userInterfaceLayoutDirection == .rightToLeft)
  }

  @Test func shaarOwnedPageContextMenuFollowsAppLanguageNotPageDirection() throws {
    MenuDirection.resetForTesting()
    defer { MenuDirection.resetForTesting() }

    // Hebrew Shaar + LTR English page -> Shaar page context menu flips RTL.
    let ltrPage = ChromiumPageContainerView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    ltrPage.userInterfaceLayoutDirection = .leftToRight
    ltrPage.contextMenuActions = ChromiumPageContextMenuActions(
      canGoBack: { true }, currentURL: { URL(string: "https://en.example.test/") })
    let hebrewAppMenu = try #require(ltrPage.makeContextMenu())
    MenuDirection.apply(to: hebrewAppMenu, language: .hebrew)
    #expect(hebrewAppMenu.userInterfaceLayoutDirection == .rightToLeft)

    // English Shaar + RTL Hebrew page -> Shaar page context menu stays LTR.
    MenuDirection.start(for: .english)
    #expect(MenuDirection.observer == nil)
    let rtlPage = ChromiumPageContainerView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    rtlPage.userInterfaceLayoutDirection = .rightToLeft
    rtlPage.contextMenuActions = ChromiumPageContextMenuActions(
      canGoBack: { true }, currentURL: { URL(string: "https://he.example.test/") })
    let englishAppMenu = try #require(rtlPage.makeContextMenu())
    MenuDirection.apply(to: englishAppMenu, language: .english)
    NotificationCenter.default.post(
      name: NSMenu.didBeginTrackingNotification, object: englishAppMenu)
    #expect(englishAppMenu.userInterfaceLayoutDirection == .leftToRight)
  }

  @Test func englishShaarKeepsSidebarContextMenuLTRAndHebrewLeavesMainMenuUntouched() throws {
    MenuDirection.resetForTesting()
    defer { MenuDirection.resetForTesting() }

    MenuDirection.start(for: .english)
    let englishSidebar = try makeSwiftUIContextMenu(layoutDirection: .leftToRight)
    NotificationCenter.default.post(
      name: NSMenu.didBeginTrackingNotification, object: englishSidebar)
    #expect(englishSidebar.userInterfaceLayoutDirection == .leftToRight)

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
