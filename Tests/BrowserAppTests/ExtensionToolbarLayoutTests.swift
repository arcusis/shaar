// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import SwiftUI
import XCTest

@testable import ArcusisBrowser

/// Where the pinned extensions stand in the toolbar of a page. No window is on a screen.
@MainActor final class ExtensionToolbarLayoutTests: XCTestCase {
  /// The toolbar of a wide window, and of the narrowest window beside the sidebar.
  private static let wide: CGFloat = 1200
  private static let narrow: CGFloat = 560

  func testAFewPinnedExtensionsAreAllShown() throws {
    for width in [Self.wide, Self.narrow] {
      for direction in [LayoutDirection.leftToRight, .rightToLeft] {
        let toolbar = try Toolbar(pinned: 3, width: width, direction: direction)
        defer { toolbar.close() }
        XCTAssertEqual(toolbar.shownExtensions, toolbar.pinned, toolbar.place)
        toolbar.assertControlsStandApart()
      }
    }
  }

  func testExtensionsWithoutRoomStayBehindTheExtensionsButton() throws {
    for pinned in [8, 20, 60] {
      for direction in [LayoutDirection.leftToRight, .rightToLeft] {
        let toolbar = try Toolbar(pinned: pinned, width: Self.narrow, direction: direction)
        defer { toolbar.close() }
        let shown = toolbar.shownExtensions
        XCTAssertEqual(shown, Array(toolbar.pinned.prefix(shown.count)), toolbar.place)
        XCTAssertGreaterThanOrEqual(shown.count, 3, toolbar.place)
        toolbar.assertControlsStandApart()
        XCTAssertGreaterThanOrEqual(try toolbar.addressWidth(), 120, toolbar.place)
      }
    }
  }

  func testAWiderWindowShowsMoreExtensions() throws {
    let narrow = try Toolbar(pinned: 20, width: Self.narrow)
    defer { narrow.close() }
    let wide = try Toolbar(pinned: 20, width: Self.wide)
    defer { wide.close() }
    XCTAssertLessThan(narrow.shownExtensions.count, 20)
    XCTAssertEqual(wide.shownExtensions, wide.pinned)
    wide.assertControlsStandApart()
  }

  func testSplitViewKeepsTheControlsApart() throws {
    for pinned in [3, 8, 20] {
      for direction in [LayoutDirection.leftToRight, .rightToLeft] {
        let toolbar = try Toolbar(
          pinned: pinned, width: Self.narrow, direction: direction, isSplit: true)
        defer { toolbar.close() }
        XCTAssertGreaterThanOrEqual(toolbar.shownExtensions.count, min(pinned, 8), toolbar.place)
        toolbar.assertControlsStandApart()
      }
    }
  }

  func testNoPinnedExtensionLeavesOnlyTheExtensionsButton() throws {
    let toolbar = try Toolbar(pinned: 0, width: Self.narrow)
    defer { toolbar.close() }
    XCTAssertEqual(toolbar.shownExtensions, [])
    toolbar.assertControlsStandApart()
  }

  /// The toolbar of a page whose profile has pinned extensions.
  @MainActor private final class Toolbar {
    let pinned: [String]
    let place: String
    private let store: BrowserStore
    private let engine: BrowserEngine
    private let page: UnseenPage

    init(
      pinned count: Int, width: CGFloat, direction: LayoutDirection = .leftToRight,
      isSplit: Bool = false
    ) throws {
      let items = (0..<count).map(Self.item)
      pinned = items.map(\.name)
      place = "\(count) pinned, \(width) points, \(direction), split \(isSplit)"
      var session = BrowserSession.fresh()
      let first = try XCTUnwrap(session.open(try XCTUnwrap(URL(string: "https://mail.example"))))
      let second = try XCTUnwrap(session.open(try XCTUnwrap(URL(string: "https://news.example"))))
      if isSplit {
        XCTAssertTrue(session.splitTabs(first, second, in: session.selectedSpaceID))
      }
      store = BrowserStore(session: session)
      for item in items {
        store.preferences.setExtension(
          item.id, pinned: true, for: store.session.selectedSpace.profileID)
      }
      engine = try BrowserEngine(
        events: BrowserRuntimeEvents(runtime: Runtime(try Self.json(items))), windowID: "window",
        store: store)
      page = UnseenPage(
        BrowserChromeSurface(store: store, engine: engine)
          .environment(\.layoutDirection, direction),
        size: NSSize(width: width, height: BrowserChromeLayout.toolbarRowHeight))
      for _ in 0..<40 where shownExtensions.isEmpty && count > 0 { page.settle() }
    }

    func close() {
      page.close()
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
    }

    var shownExtensions: [String] { page.elements.map(\.text).filter(pinned.contains) }

    func addressWidth() throws -> CGFloat {
      try XCTUnwrap(page.element("browser.chrome.address")).frame.width
    }

    /// No control covers another one or reaches over the edge of the toolbar.
    func assertControlsStandApart(file: StaticString = #filePath, line: UInt = #line) {
      let controls = page.elements.filter { $0.role == .button || $0.role == .menuButton }
      let extensions = ExtensionToolbar.accessibilityLabel(profileName: store.profileName)
      XCTAssertTrue(controls.contains { $0.text == extensions }, place, file: file, line: line)
      for (index, control) in controls.enumerated() {
        XCTAssertTrue(
          page.host.bounds.insetBy(dx: -0.5, dy: -0.5).contains(control.frame),
          "\(control.text) reaches over the edge: \(control.frame), \(place)",
          file: file, line: line)
        for other in controls.dropFirst(index + 1) {
          let shared = control.frame.intersection(other.frame)
          XCTAssertLessThan(
            shared.isNull ? 0 : shared.width, 0.5,
            "\(control.text) and \(other.text) cover each other, \(place)", file: file, line: line)
        }
      }
    }

    private static func item(_ index: Int) -> (id: String, name: String) {
      let letters = Array("abcdefghijklmnop")
      let id = String(repeating: "a", count: 30) + [letters[index / 16], letters[index % 16]]
      return (id, "Example \(index + 1)")
    }

    private static func json(_ items: [(id: String, name: String)]) throws -> String {
      let list: [[String: Any]] = items.map {
        [
          "id": $0.id, "name": $0.name, "version": "1.0", "description": "", "enabled": true,
          "mayDisable": true, "permissions": [String](), "hostPermissions": [String](),
        ]
      }
      return String(decoding: try JSONSerialization.data(withJSONObject: list), as: UTF8.self)
    }
  }
}

private final class Runtime: ARCChromiumRuntime {
  private let extensionList: String

  init(_ extensionList: String) {
    self.extensionList = extensionList
    super.init()
  }

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {}
  override func extensions(forProfileID profileID: String) -> [[String: Any]] { [] }
  override func extensionActionTitle(forID extensionID: String, tabID: String) -> String? { nil }
  override func extensionsDirectory(forProfileID profileID: String) -> URL? { nil }
  override func manageExtensions(
    forProfileID profileID: String, operation: ARCExtensionManagementOperation,
    extensionID: String?, enabled: Bool, completion: @escaping (String?) -> Void
  ) {
    completion(extensionList)
  }
}
