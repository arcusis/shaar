// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import XCTest

@testable import ArcusisBrowser

/// The panel of the Extensions button. No window is on a screen and no menu is shown.
@MainActor final class ExtensionGridTests: XCTestCase {
  func testPinnedExtensionsWithoutRoomComeFirst() {
    let items = (1...6).map { item($0, enabled: $0 != 5) }
    let groups = ExtensionGrid.groups(
      items, withoutRoom: [items[3].id, items[4].id], profileName: "Work")

    XCTAssertEqual(groups.map(\.id), ["hidden", "on", "off"])
    XCTAssertEqual(groups[0].items.map(\.name), ["Example 4"])
    XCTAssertEqual(
      groups[1].items.map(\.name), ["Example 1", "Example 2", "Example 3", "Example 6"])
    XCTAssertEqual(groups[2].items.map(\.name), ["Example 5"])
  }

  func testOneGroupNeedsNoTitle() {
    let groups = ExtensionGrid.groups([item(1)], withoutRoom: [], profileName: "Work")
    XCTAssertEqual(groups.map(\.title), [nil])
  }

  func testTheArrowKeysFollowTheRows() {
    let groups = [["a", "b"], ["c", "d", "e", "f", "g"]]
    func next(_ id: String, _ direction: MoveCommandDirection, rightToLeft: Bool = false) -> String?
    {
      ExtensionGrid.neighbor(of: id, in: groups, direction, isRightToLeft: rightToLeft)
    }
    XCTAssertEqual(next("a", .right), "b")
    XCTAssertEqual(next("b", .right), "c")
    XCTAssertEqual(next("b", .down), "d")
    XCTAssertEqual(next("f", .down), "g")
    XCTAssertEqual(next("g", .up), "c")
    XCTAssertEqual(next("f", .up), "b")
    XCTAssertEqual(next("a", .left, rightToLeft: true), "b")
    XCTAssertNil(next("a", .up))
    XCTAssertNil(next("a", .left))
    XCTAssertNil(next("g", .down))
  }

  func testTheArrowKeysStopAtTheEdges() {
    let groups = [["a", "b", "c", "d", "e"], ["f"]]
    func next(_ id: String, _ direction: MoveCommandDirection, rightToLeft: Bool = false) -> String?
    {
      ExtensionGrid.neighbor(of: id, in: groups, direction, isRightToLeft: rightToLeft)
    }
    XCTAssertEqual(next("d", .right), "e")
    XCTAssertEqual(next("e", .left), "d")
    XCTAssertEqual(next("d", .down), "e")
    XCTAssertEqual(next("e", .right), "f")
    XCTAssertNil(next("f", .right))
    XCTAssertNil(next("f", .left, rightToLeft: true))
    XCTAssertNil(next("a", .right, rightToLeft: true))
    XCTAssertNil(next("gone", .down))
  }

  func testAClickOpensAndTheMenuHasTheRest() {
    let log = Log()
    let menu = { (item: ManagedExtension) -> [ExtensionMenuItem] in
      [
        ExtensionMenuItem(title: "Pin to toolbar") { log.lines.append("pin \(item.name)") },
        .divider(1),
        ExtensionMenuItem(title: "Remove…", kind: .destructive) {
          log.lines.append("remove \(item.name)")
        },
      ]
    }
    let page = page(
      (1...3).map { item($0) }, run: { log.lines.append("open \($0.name)") }, menu: menu)
    defer { page.close() }

    let second = page.button("Example 2")
    XCTAssertNotNil(second)
    if let second {
      page.press(second)
      XCTAssertEqual(log.lines, ["open Example 2"])
      XCTAssertTrue(page.choose("Remove…", fromMenuOf: second))
      XCTAssertEqual(log.lines.last, "remove Example 2")
    }
  }

  func testTheMenuForTheKeyboardIsTheSame() {
    let log = Log()
    let menu = ExtensionNativeMenu.make([
      ExtensionMenuItem(title: "Pin to toolbar") { log.lines.append("pin") }, .divider(1),
      ExtensionMenuItem(title: "Details…") { log.lines.append("details") },
    ])
    XCTAssertEqual(menu.items.map(\.isSeparatorItem), [false, true, false])
    menu.performActionForItem(at: 2)
    XCTAssertEqual(log.lines, ["details"])
  }

  func testOnlyALongListHasASearchField() {
    for (count, isSearched) in [(3, false), (30, true)] {
      let page = page((1...count).map { item($0) })
      defer { page.close() }
      XCTAssertEqual(page.element("extensions.search") != nil, isSearched)
    }
  }

  func testReturnInTheSearchFieldOpensTheFirstThatIsOn() {
    let log = Log()
    let page = page(
      (1...12).map { item($0, enabled: $0 != 1) }, run: { log.lines.append($0.name) })
    defer { page.close() }

    page.type("example 1")
    XCTAssertEqual(tiles(of: page), ["Example 10", "Example 11", "Example 12", "Example 1"])
    page.pressReturn()
    XCTAssertEqual(log.lines, ["Example 10"])
  }

  func testASearchWithoutAResultSaysSo() {
    let log = Log()
    let page = page((1...12).map { item($0) }, run: { log.lines.append($0.name) })
    defer { page.close() }

    page.type("nothing like it")
    XCTAssertEqual(tiles(of: page), [])
    XCTAssertTrue(page.has(PanelsL10n.string("No extensions found")))
    page.pressReturn()
    XCTAssertEqual(log.lines, [])

    page.type("")
    XCTAssertEqual(tiles(of: page).count, 12)
  }

  func testAPageThatRunsNoExtensionsOpensNone() throws {
    let log = Log()
    let page = page([item(1)], run: { log.lines.append($0.name) }, canRun: false)
    defer { page.close() }

    page.press(try XCTUnwrap(page.button("Example 1")))
    XCTAssertEqual(log.lines, [])
  }

  func testPicturesOfThePanel() throws {
    let language = BrowserLanguage.currentLaunchLanguage
    let folder = URL(
      fileURLWithPath: "build/Verification/extensions-panel/\(language.localeIdentifier)",
      isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for (count, height) in [(0, 210.0), (3, 130), (30, 500)] {
      let items = (0..<count).map { item($0 + 1, enabled: $0 < 27) }
      for appearance in [NSAppearance.Name.aqua, .darkAqua] {
        let page = page(
          items, withoutRoom: Set(items.dropFirst(8).prefix(2).map(\.id)), height: height,
          direction: language.isRightToLeft ? .rightToLeft : .leftToRight, appearance: appearance)
        defer { page.close() }
        let name = "\(count)-\(appearance == .aqua ? "light" : "dark").png"
        try XCTUnwrap(
          VisualCapture.bitmap(of: page.host).representation(using: .png, properties: [:])
        ).write(to: folder.appending(path: name))
      }
    }
  }

  private func page(
    _ items: [ManagedExtension], run: @escaping (ManagedExtension) -> Void = { _ in },
    menu: @escaping (ManagedExtension) -> [ExtensionMenuItem] = { _ in [] },
    canRun: Bool = true, withoutRoom: Set<String> = [], height: CGFloat = 560,
    direction: LayoutDirection = .leftToRight, appearance: NSAppearance.Name = .aqua
  ) -> UnseenPage {
    UnseenPage(
      VStack(alignment: .leading, spacing: 0) {
        ExtensionGrid(
          extensions: items, withoutRoom: withoutRoom, profileName: "Work", hasManyProfiles: true,
          icons: [:], canRun: canRun, run: run, menu: menu)
      }
      .frame(width: 320)
      .frame(maxHeight: .infinity, alignment: .top)
      .background(Color(nsColor: .windowBackgroundColor))
      .environment(\.layoutDirection, direction),
      size: NSSize(width: 320, height: height), appearance: appearance)
  }

  private func tiles(of page: UnseenPage) -> [String] {
    page.elements.filter { $0.role == .button }.map(\.text)
  }

  private func item(_ number: Int, enabled: Bool = true) -> ManagedExtension {
    let letters = Array("abcdefghijklmnop")
    return ManagedExtension(
      id: String(repeating: "a", count: 30) + [letters[number / 16], letters[number % 16]],
      name: "Example \(number)", version: "1.0", description: "", enabled: enabled,
      mayDisable: true, permissions: [], hostPermissions: [])
  }
}

/// What a test has pressed.
@MainActor private final class Log {
  var lines: [String] = []
}
