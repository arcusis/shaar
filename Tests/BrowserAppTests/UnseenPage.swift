// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI

/// A page in a window that is never on a screen, read the way a screen reader reads it.
///
/// Do not press what opens a menu or a question. macOS would put that on the screen.
@MainActor final class UnseenPage {
  struct Element {
    fileprivate let node: any NSAccessibilityProtocol
    let role: NSAccessibility.Role?
    let text: String
    let identifier: String?
    let isEnabled: Bool
    /// In points from the lower left corner of the page.
    let frame: NSRect

    @MainActor var value: Any? { node.accessibilityValue() }
    @MainActor var isOn: Bool { (value as? NSNumber)?.boolValue == true }
    @MainActor var isSelected: Bool { node.isAccessibilitySelected() }
    @MainActor var actions: [NSAccessibilityCustomAction] {
      node.accessibilityCustomActions() ?? []
    }
  }

  private static let assistiveAccess = NSAccessibility.Attribute(
    rawValue: "AXEnhancedUserInterface")
  private static var openPages = 0
  /// The sizes of text in Settings with the height of one line.
  private static let fonts: [(size: CGFloat, line: CGFloat)] = [(13, 16), (11, 14), (10, 13)]

  let host: NSView
  /// How long a step may take to come to rest. No other test goes on meanwhile, so a page without
  /// animations should take less.
  private let pause: TimeInterval
  private let window: NSWindow
  private var isClosed = false

  init(
    _ view: some View, size: NSSize, appearance: NSAppearance.Name = .aqua,
    in ownWindow: NSWindow? = nil, pause: TimeInterval = 0.05
  ) {
    self.pause = pause
    // SwiftUI describes its elements only while something asks for them.
    if Self.openPages == 0 {
      NSApplication.shared.accessibilitySetValue(true, forAttribute: Self.assistiveAccess)
    }
    Self.openPages += 1
    window =
      ownWindow
      ?? NSWindow(
        contentRect: NSRect(origin: .zero, size: size), styleMask: [], backing: .buffered,
        defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: appearance)
    host = NSHostingView(rootView: view)
    window.contentView = host
    host.frame = NSRect(origin: .zero, size: size)
    settle()
  }

  func close() {
    guard !isClosed else { return }
    isClosed = true
    window.contentView = nil
    window.close()
    Self.openPages = max(0, Self.openPages - 1)
    if Self.openPages == 0 {
      NSApplication.shared.accessibilitySetValue(false, forAttribute: Self.assistiveAccess)
    }
  }

  func settle() {
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(pause))
    host.layoutSubtreeIfNeeded()
  }

  // MARK: - Reading

  var elements: [Element] { elements(below: host) }

  var texts: [String] {
    elements.filter { $0.role == .staticText || $0.role?.rawValue == "AXHeading" }.map(\.text)
  }

  func has(_ text: String) -> Bool { texts.contains(text) }

  /// Whether anything has this name, also a control such as a row that opens.
  func names(_ text: String) -> Bool { elements.contains { $0.text == text } }

  func button(_ text: String) -> Element? {
    elements.first { $0.role == .button && $0.text == text }
  }

  func element(_ identifier: String) -> Element? {
    elements.first { $0.identifier == identifier }
  }

  /// What a screen reader has for each button with a menu: the title, then the label. Each name once.
  var menuNames: [[String]] {
    elements.filter { $0.role == .menuButton }.map { element in
      [
        #selector(NSAccessibilityProtocol.accessibilityTitle),
        #selector(NSAccessibilityProtocol.accessibilityLabel),
      ]
      .map { Self.text(of: element.node, $0) }
      .reduce(into: []) { if !$1.isEmpty, !$0.contains($1) { $0.append($1) } }
    }
  }

  /// macOS 27 answers with an attributed text where the protocol promises a string.
  private static func text(of node: AnyObject, _ question: Selector) -> String {
    let answer = node.perform(question)?.takeUnretainedValue()
    return (answer as? NSAttributedString)?.string ?? answer as? String ?? ""
  }

  /// SwiftUI may run the action later, on a busy Mac also after the pause. A test that closes the
  /// page or reads the result at once says what it waits for.
  func press(_ element: Element, until isDone: () -> Bool = { true }) {
    // A switch answers "no" and changes all the same.
    _ = element.node.accessibilityPerformPress()
    settle()
    let limit = Date().addingTimeInterval(5)
    while !isDone(), Date() < limit { settle() }
  }

  /// The menu of a right click, with "-" for a line. The menu is made, but never shown.
  func menuTitles(of element: Element) -> [String] {
    menuTitles(at: NSPoint(x: element.frame.midX, y: element.frame.midY))
  }

  /// The same for a place in the page, from its lower left corner.
  func menuTitles(at place: NSPoint) -> [String] {
    guard let menu = contextMenu(at: place) else { return [] }
    menu.update()
    return menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
  }

  private func contextMenu(of element: Element) -> NSMenu? {
    contextMenu(at: NSPoint(x: element.frame.midX, y: element.frame.midY))
  }

  private func contextMenu(at place: NSPoint) -> NSMenu? {
    NSEvent.mouseEvent(
      with: .rightMouseDown, location: place, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
    ).flatMap(host.menu(for:))
  }

  /// Chooses from the menu of a right click, or from a menu in it. The menu is made, but never shown.
  func choose(_ path: String..., fromMenuOf element: Element) -> Bool {
    guard var menu = contextMenu(of: element) else { return false }
    for title in path.dropLast() {
      menu.update()
      guard let inner = menu.item(withTitle: title)?.submenu else { return false }
      menu = inner
    }
    menu.update()
    let index = menu.indexOfItem(withTitle: path.last ?? "")
    guard index >= 0, menu.item(at: index)?.isEnabled == true else { return false }
    menu.performActionForItem(at: index)
    settle()
    return true
  }

  /// Replaces the text of the only text field, as the keyboard does.
  func type(_ text: String) {
    guard let editor = fieldEditor else { return }
    editor.selectAll(nil)
    editor.insertText(text, replacementRange: editor.selectedRange())
    settle()
  }

  /// Presses Return in the only text field.
  func pressReturn() {
    fieldEditor?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    settle()
  }

  private var fieldEditor: NSTextView? {
    guard let field = Self.textField(in: host) else { return nil }
    if field.currentEditor() == nil { window.makeFirstResponder(field) }
    return field.currentEditor() as? NSTextView
  }

  private static func textField(in view: NSView) -> NSTextField? {
    if let field = view as? NSTextField, field.isEditable { return field }
    return view.subviews.lazy.compactMap(textField(in:)).first
  }

  // MARK: - System lists

  /// What the rows of the only system list show, from the top. macOS tells a screen reader about
  /// them only while the window is on the screen, so they come from the list itself.
  var listRows: [[Element]] {
    guard let list = Self.list(in: host) else { return [] }
    return (0..<list.numberOfRows).map { row in
      list.rowView(atRow: row, makeIfNecessary: true).map(elements(below:)) ?? []
    }
  }

  /// Chooses the row with this identifier in whichever system list owns it, as a click or the
  /// arrow keys do.
  /// Returns false only when the row is absent, so callers can wait without selecting twice.
  @discardableResult
  func selectListRow(_ identifier: String) -> Bool {
    for list in Self.lists(in: host) {
      for row in 0..<list.numberOfRows {
        let cells = list.rowView(atRow: row, makeIfNecessary: true).map(elements(below:)) ?? []
        if cells.contains(where: { $0.identifier == identifier }) {
          list.selectRowIndexes([row], byExtendingSelection: false)
          settle()
          return true
        }
      }
    }
    return false
  }

  private static func list(in view: NSView) -> NSTableView? {
    lists(in: view).first
  }

  private static func lists(in view: NSView) -> [NSTableView] {
    if let table = view as? NSTableView { return [table] }
    return view.subviews.flatMap(lists(in:))
  }

  private func elements(below parent: Any) -> [Element] {
    guard let node = Self.node(parent) else { return [] }
    let children = (node.accessibilityChildren() ?? []).flatMap(elements(below:))
    let label = node.accessibilityLabel() ?? ""
    let text = label.isEmpty ? node.accessibilityValue() as? String ?? "" : label
    return [
      Element(
        node: node, role: node.accessibilityRole(), text: text,
        identifier: node.accessibilityIdentifier(), isEnabled: node.isAccessibilityEnabled(),
        frame: window.convertFromScreen(node.accessibilityFrame()))
    ] + children
  }

  /// The elements of SwiftUI have all the methods, but do not declare the protocol.
  private static func node(_ element: Any) -> (any NSAccessibilityProtocol)? {
    if let node = element as? any NSAccessibilityProtocol { return node }
    let object = element as AnyObject
    guard object.responds(to: #selector(NSAccessibilityProtocol.accessibilityChildren)) else {
      return nil
    }
    return unsafeBitCast(object, to: (any NSAccessibilityProtocol).self)
  }

  // MARK: - What a user could not read

  /// Texts that have less room than they need, and everything that reaches over the edge.
  var cutOffTexts: [String] {
    let visible = elements.filter { !$0.text.isEmpty }
    let outside = visible.filter { !host.bounds.insetBy(dx: -1, dy: -1).contains($0.frame) }
    let cramped = visible.filter {
      $0.role == .staticText && !Self.fits($0.text, in: $0.frame.size)
    }
    return (outside + cramped).map(\.text)
  }

  static func fits(_ text: String, in room: NSSize) -> Bool {
    let possible = fonts.filter { font in
      let lines = room.height / font.line
      return lines > 0.9 && abs(lines - lines.rounded()) * font.line <= 1
    }
    return (possible.isEmpty ? [fonts[2]] : possible).contains { font in
      let needed = (text as NSString).boundingRect(
        with: NSSize(width: room.width + 2, height: .greatestFiniteMagnitude),
        options: .usesLineFragmentOrigin, attributes: [.font: NSFont.systemFont(ofSize: font.size)])
      return needed.height <= room.height + 3
    }
  }

  /// Texts whose place in the picture has only one color.
  func invisibleTexts(in picture: NSBitmapImageRep) -> [String] {
    elements.filter { $0.role == .staticText && !Self.isDrawn(at: $0.frame, in: picture) }
      .map(\.text)
  }

  private static func isDrawn(at frame: NSRect, in picture: NSBitmapImageRep) -> Bool {
    guard let bytes = picture.bitmapData else { return false }
    let place = NSRect(
      x: frame.minX, y: CGFloat(picture.pixelsHigh) - frame.maxY, width: frame.width,
      height: frame.height
    ).integral.intersection(
      NSRect(x: 0, y: 0, width: picture.pixelsWide, height: picture.pixelsHigh))
    guard !place.isEmpty else { return false }
    var (darkest, brightest) = (UInt8.max, UInt8.min)
    for y in Int(place.minY)..<Int(place.maxY) {
      for x in Int(place.minX)..<Int(place.maxX) {
        let green = bytes[y * picture.bytesPerRow + x * picture.samplesPerPixel + 1]
        (darkest, brightest) = (min(darkest, green), max(brightest, green))
      }
    }
    return brightest > darkest && brightest - darkest > 40
  }
}
