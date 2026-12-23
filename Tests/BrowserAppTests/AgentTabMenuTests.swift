// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import BrowserCore
  import SwiftUI
  import Testing

  @testable import ArcusisBrowser

  /// Opens the menus of the sidebar as a right click does, wherever their items come from.
  @MainActor
  @Suite struct AgentTabMenuTests {
    private let store = BrowserStore(sessionFile: nil)

    /// The titles in each menu that a right click opens somewhere in the sidebar.
    private func menus() -> Set<[String]> {
      let host = NSHostingView(rootView: BrowserSidebar(store: store))
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 240, height: 600), styleMask: .borderless,
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = host
      defer {
        window.contentView = nil
        window.close()
      }
      host.layoutSubtreeIfNeeded()
      var found: Set<[String]> = []
      for y in stride(from: 4.0, to: 600, by: 8) {
        for x in [60.0, 180] {
          guard
            let click = NSEvent.mouseEvent(
              with: .rightMouseDown, location: NSPoint(x: x, y: y), modifierFlags: [],
              timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
              clickCount: 1, pressure: 1),
            let menu = menu(for: click, at: host.hitTest(click.locationInWindow))
          else { continue }
          menu.update()
          found.insert(menu.items.map(\.title))
        }
      }
      return found
    }

    /// The view under the mouse or the first one around it that has a menu.
    private func menu(for click: NSEvent, at view: NSView?) -> NSMenu? {
      var view = view
      while let current = view {
        if let menu = current.menu(for: click) { return menu }
        view = current.superview
      }
      return nil
    }

    /// Whether there are menus of tabs and all of them are like this.
    private func menusOfTabs(_ expected: ([String]) -> Bool) -> Bool {
      let menus = menus().filter { $0.contains(ShellL10n.string("Duplicate Tab")) }
      return !menus.isEmpty && menus.allSatisfy(expected)
    }

    @Test(arguments: [false, true])
    func everyTabThatAnAgentUsesCanBeTakenBack(isSplit: Bool) throws {
      let opened = ["https://one.example", "https://two.example"].map {
        store.session.open(URL(string: $0)!)
      }
      let (first, second) = (try #require(opened[0]), try #require(opened[1]))
      if isSplit { store.splitTabs(first, second) }
      let use = AgentTabUse.shared
      let (stop, allow) = (
        ShellL10n.string("Stop AI in this tab"), ShellL10n.string("Let AI use this tab again")
      )
      #expect(menusOfTabs { !$0.contains(stop) && !$0.contains(allow) })

      for tab in [first, second] { use.mark(tab, by: "Helper") }
      defer { for tab in [first, second] { use.allow(tab) } }
      #expect(menusOfTabs { $0.contains(stop) })
      for tab in [first, second] { use.stop(tab) }
      #expect(menusOfTabs { $0.contains(allow) && !$0.contains(stop) })
    }
  }
#endif
