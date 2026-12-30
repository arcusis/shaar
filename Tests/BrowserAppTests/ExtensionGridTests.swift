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

  func testShowsFocusRingOnOpenDistinguishesMouseKeyboardAndVoiceOver() throws {
    let mouseDown = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    let mouseUp = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
    let keyDown = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false,
        keyCode: 49))
    let keyUp = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false,
        keyCode: 49))

    XCTAssertFalse(ExtensionGrid.showsFocusRingOnOpen(event: mouseDown, isVoiceOverEnabled: false))
    XCTAssertFalse(ExtensionGrid.showsFocusRingOnOpen(event: mouseUp, isVoiceOverEnabled: false))
    XCTAssertFalse(ExtensionGrid.showsFocusRingOnOpen(event: mouseUp, isVoiceOverEnabled: true))
    XCTAssertTrue(ExtensionGrid.showsFocusRingOnOpen(event: keyDown, isVoiceOverEnabled: false))
    XCTAssertTrue(ExtensionGrid.showsFocusRingOnOpen(event: keyUp, isVoiceOverEnabled: false))
    XCTAssertFalse(ExtensionGrid.showsFocusRingOnOpen(event: nil, isVoiceOverEnabled: false))
    XCTAssertTrue(ExtensionGrid.showsFocusRingOnOpen(event: nil, isVoiceOverEnabled: true))
  }

  func testMouseOpenHidesFocusRingAndKeyboardOpenShowsIt() throws {
    let items = (1...3).map { item($0) }
    let folder = URL(fileURLWithPath: "build/Verification/extensions-panel/4594", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    for (theme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
      let log = Log()
      let mouseWindow = FocusableTestWindow(size: NSSize(width: 320, height: 130))
      let mousePage = page(
        items, run: { log.lines.append($0.name) }, height: 130, appearance: appearance,
        showsFocusRingInitially: false, in: mouseWindow)
      defer { mousePage.close() }
      focusFirstTile(in: mousePage, window: mouseWindow)

      let keyboardWindow = FocusableTestWindow(size: NSSize(width: 320, height: 130))
      let keyboardPage = page(
        items, run: { log.lines.append($0.name) }, height: 130, appearance: appearance,
        showsFocusRingInitially: true, in: keyboardWindow)
      defer { keyboardPage.close() }
      focusFirstTile(in: keyboardPage, window: keyboardWindow)

      let mouseBitmap = try VisualCapture.bitmap(of: mousePage.host)
      let keyboardBitmap = try VisualCapture.bitmap(of: keyboardPage.host)
      try XCTUnwrap(mouseBitmap.representation(using: .png, properties: [:]))
        .write(to: folder.appending(path: "4594-mouse-\(theme).png"))
      try XCTUnwrap(keyboardBitmap.representation(using: .png, properties: [:]))
        .write(to: folder.appending(path: "4594-keyboard-\(theme).png"))

      let firstTile = try XCTUnwrap(mousePage.button("Example 1"))
      let secondTile = try XCTUnwrap(mousePage.button("Example 2"))

      XCTAssertGreaterThan(
        differingBorderPixels(around: firstTile.frame, in: mouseBitmap, and: keyboardBitmap), 50,
        "Keyboard open should draw the focus ring on the first tile in \(theme) mode")
      XCTAssertEqual(
        differingBorderPixels(around: secondTile.frame, in: mouseBitmap, and: keyboardBitmap), 0,
        "Unfocused tile should match between mouse and keyboard open in \(theme) mode")
      XCTAssertEqual(
        differingBorderPixels(
          first: firstTile.frame, second: secondTile.frame, in: mouseBitmap), 0,
        "Mouse open should draw no focus ring on the first tile in \(theme) mode")

      mousePage.press(firstTile)
      XCTAssertEqual(log.lines, ["Example 1"])
    }
  }

  private func focusFirstTile(in page: UnseenPage, window: FocusableTestWindow) {
    window.makeKey()
    window.recalculateKeyViewLoop()
    if let initial = page.host.nextValidKeyView {
      window.makeFirstResponder(initial)
    } else {
      window.makeFirstResponder(page.host)
      window.selectNextKeyView(nil)
    }
    page.settle()
  }

  private func page(
    _ items: [ManagedExtension], run: @escaping (ManagedExtension) -> Void = { _ in },
    menu: @escaping (ManagedExtension) -> [ExtensionMenuItem] = { _ in [] },
    canRun: Bool = true, withoutRoom: Set<String> = [], height: CGFloat = 560,
    direction: LayoutDirection = .leftToRight, appearance: NSAppearance.Name = .aqua,
    showsFocusRingInitially: Bool = false, in ownWindow: NSWindow? = nil
  ) -> UnseenPage {
    UnseenPage(
      VStack(alignment: .leading, spacing: 0) {
        ExtensionGrid(
          extensions: items, withoutRoom: withoutRoom, profileName: "Work", hasManyProfiles: true,
          icons: [:], canRun: canRun, showsFocusRingInitially: showsFocusRingInitially,
          run: run, menu: menu)
      }
      .frame(width: 320)
      .frame(maxHeight: .infinity, alignment: .top)
      .background(Color(nsColor: .windowBackgroundColor))
      .environment(\.layoutDirection, direction),
      size: NSSize(width: 320, height: height), appearance: appearance, in: ownWindow)
  }

  private func differingBorderPixels(
    around frame: NSRect, in first: NSBitmapImageRep, and second: NSBitmapImageRep
  ) -> Int {
    guard let a = first.bitmapData, let b = second.bitmapData else { return 0 }
    let rect = pixelRect(for: frame, in: first)
    let inset = rect.insetBy(dx: 4, dy: 4)
    var count = 0
    for y in Int(rect.minY)..<Int(rect.maxY) {
      for x in Int(rect.minX)..<Int(rect.maxX) {
        if inset.contains(NSPoint(x: x, y: y)) { continue }
        let offsetA = y * first.bytesPerRow + x * first.samplesPerPixel
        let offsetB = y * second.bytesPerRow + x * second.samplesPerPixel
        if abs(Int(a[offsetA]) - Int(b[offsetB])) > 12
          || abs(Int(a[offsetA + 1]) - Int(b[offsetB + 1])) > 12
          || abs(Int(a[offsetA + 2]) - Int(b[offsetB + 2])) > 12
        {
          count += 1
        }
      }
    }
    return count
  }

  private func differingBorderPixels(
    first: NSRect, second: NSRect, in bitmap: NSBitmapImageRep
  ) -> Int {
    guard let bytes = bitmap.bitmapData else { return 0 }
    let rectA = pixelRect(for: first, in: bitmap)
    let rectB = pixelRect(for: second, in: bitmap)
    let width = min(Int(rectA.width), Int(rectB.width))
    let height = min(Int(rectA.height), Int(rectB.height))
    var count = 0
    for dy in 0..<height {
      for dx in 0..<width {
        if dx >= 4 && dx < width - 4 && dy >= 4 && dy < height - 4 { continue }
        let offsetA =
          (Int(rectA.minY) + dy) * bitmap.bytesPerRow
          + (Int(rectA.minX) + dx) * bitmap.samplesPerPixel
        let offsetB =
          (Int(rectB.minY) + dy) * bitmap.bytesPerRow
          + (Int(rectB.minX) + dx) * bitmap.samplesPerPixel
        if abs(Int(bytes[offsetA]) - Int(bytes[offsetB])) > 12
          || abs(Int(bytes[offsetA + 1]) - Int(bytes[offsetB + 1])) > 12
          || abs(Int(bytes[offsetA + 2]) - Int(bytes[offsetB + 2])) > 12
        {
          count += 1
        }
      }
    }
    return count
  }

  private func pixelRect(for frame: NSRect, in bitmap: NSBitmapImageRep) -> NSRect {
    let scale = CGFloat(bitmap.pixelsWide) / max(1, bitmap.size.width)
    return NSRect(
      x: frame.minX * scale,
      y: CGFloat(bitmap.pixelsHigh) - frame.maxY * scale,
      width: frame.width * scale,
      height: frame.height * scale
    ).integral.intersection(
      NSRect(x: 0, y: 0, width: bitmap.pixelsWide, height: bitmap.pixelsHigh))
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

/// Offscreen window that can become key so SwiftUI `@FocusState` updates without showing on screen.
private final class FocusableTestWindow: NSWindow {
  init(size: NSSize) {
    super.init(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [], backing: .buffered,
      defer: false)
  }

  override var canBecomeKey: Bool { true }
  override var isKeyWindow: Bool { true }
}
