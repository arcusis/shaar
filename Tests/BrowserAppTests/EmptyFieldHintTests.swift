// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import XCTest

@testable import ArcusisBrowser

/// The windows here are never shown.
@MainActor
final class EmptyFieldHintTests: XCTestCase {
  private let language = BrowserLanguage.currentLaunchLanguage

  func testAnEmptyFieldShowsItsWholeHintAfterALongText() throws {
    let (first, second) = (FieldWindow(), FieldWindow())
    try first.typeLongText()
    try first.expectWholeHint(language, "emptied")
    try first.typeLongText()
    first.content.id += 1
    try first.expectWholeHint(language, "another field")
    let editor = try first.typeLongText()
    let other = try second.expectWholeHint(language, "another window")
    XCTAssertTrue(editor === other, "SwiftUI gives one editor to all windows")
  }

  /// One test, because the observer stays for the whole process.
  func testOneObserverServesARightToLeftLanguage() throws {
    _ = Text("").shellLocalization()
    XCTAssertEqual(EmptyFieldHint.observer != nil, language.isRightToLeft)

    EmptyFieldHint.start(for: .hebrew)
    let observer = try XCTUnwrap(EmptyFieldHint.observer)
    // In a left-to-right language no other test may meet it.
    defer { if !language.isRightToLeft { NotificationCenter.default.removeObserver(observer) } }
    let (clip, editor) = wideEditor()
    editor.string = "harbour"
    clip.scroll(to: .zero)
    editor.string = ""
    XCTAssertGreaterThan(clip.bounds.minX, 0, "emptying the field changes the selection")

    EmptyFieldHint.start(for: .hebrew)
    XCTAssertTrue(EmptyFieldHint.observer === observer)
  }

  func testOnlyAnEmptyFieldOfTheAppScrolls() {
    XCTAssertGreaterThan(positionAfterShowing { _ in }, 0)
    XCTAssertEqual(positionAfterShowing { $0.string = "harbour" }, 0, "a field with a text")
    XCTAssertEqual(
      positionAfterShowing {
        $0.setMarkedText(
          "ha", selectedRange: NSRange(location: 2, length: 0),
          replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue($0.hasMarkedText())
      }, 0, "an input method is composing")
    XCTAssertEqual(
      positionAfterShowing {
        $0.alignment = .natural
        $0.baseWritingDirection = .rightToLeft
      }, 0, "a panel of macOS")
    XCTAssertEqual(positionAfterShowing { $0.isFieldEditor = false }, 0, "a text view")
  }

  /// Where the editor stands in its field, which shows its left end at first.
  private func positionAfterShowing(_ change: (NSTextView) -> Void) -> CGFloat {
    let (clip, editor) = wideEditor()
    change(editor)
    clip.scroll(to: .zero)
    EmptyFieldHint.show(in: editor)
    return clip.bounds.minX
  }

  /// An editor of 800 points in a field of 200.
  private func wideEditor() -> (clip: NSClipView, editor: NSTextView) {
    let clip = NSClipView(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
    let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 24))
    editor.isFieldEditor = true
    editor.alignment = .right
    clip.documentView = editor
    return (clip, editor)
  }
}

/// A window with one text field.
@MainActor
private struct FieldWindow {
  let content = FieldContent()
  private let host: NSView
  private let window: NSWindow

  init() {
    host = NSHostingView(rootView: HintedField(content: content).shellLocalization())
    host.frame.size = NSSize(width: 200, height: 30)
    window = NSWindow(
      contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
    window.contentView = host
  }

  @discardableResult
  func typeLongText() throws -> NSTextView {
    content.text = String(repeating: "a long address ", count: 20)
    return try editor()
  }

  @discardableResult
  func expectWholeHint(_ language: BrowserLanguage, _ name: String) throws -> NSTextView {
    content.text = ""
    let editor = try editor()
    XCTAssertEqual(editor.string, "", name)
    XCTAssertGreaterThan(editor.frame.width, host.frame.width, "\(name): the editor is not wide")
    guard language.isRightToLeft else { return editor }
    let margin = try XCTUnwrap(editor.textContainer).lineFragmentPadding
    XCTAssertGreaterThanOrEqual(editor.visibleRect.maxX, editor.bounds.maxX - margin, name)
    return editor
  }

  /// Gives the field the keyboard inside its window.
  private func editor() throws -> NSTextView {
    settle()
    let field = try XCTUnwrap(textField(in: host))
    if field.currentEditor() == nil { XCTAssertTrue(window.makeFirstResponder(field)) }
    settle()
    return try XCTUnwrap(field.currentEditor() as? NSTextView)
  }

  private func settle() {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    host.layoutSubtreeIfNeeded()
  }

  private func textField(in view: NSView) -> NSTextField? {
    view as? NSTextField ?? view.subviews.lazy.compactMap { self.textField(in: $0) }.first
  }
}

@MainActor @Observable
private final class FieldContent {
  var text = ""
  var id = 0
}

private struct HintedField: View {
  @Bindable var content: FieldContent

  var body: some View {
    TextField("Hint", text: $content.text).textFieldStyle(.plain).id(content.id)
  }
}
