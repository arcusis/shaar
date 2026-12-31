// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Testing

@testable import ArcusisBrowser

@Suite(.serialized, .keyboardTurn, .timeLimit(.minutes(1))) @MainActor
struct FocusRestorationTests {
  @Test(arguments: [false, true])
  func repeatedLossCannotKeepTheMainThreadBusy(nextTurn: Bool) async throws {
    let window = RestoreWindow()
    defer { window.finish() }
    try await window.start()
    window.nextTurn = nextTurn
    window.losses = 2000
    _ = window.makeFirstResponder(nil)
    try await Task.sleep(for: .seconds(1))
    #expect(window.attempts > 0)
    #expect(window.attempts <= 120)
    try await Task.sleep(for: .seconds(2))
    #expect(window.attempts <= 120)
    window.losses = 0
    window.requestFocus()
    try await window.waitForEditor()
  }

  @Test func anotherLossAfterAQuietSecondIsImmediateAndResetsTheLimit() async throws {
    let window = RestoreWindow()
    defer { window.finish() }
    try await window.start()
    _ = window.makeFirstResponder(nil)
    try await window.waitForEditor()
    try await Task.sleep(for: .seconds(1))
    // One attempt still leaves the next restore on the immediate path.
    #expect(window.coordinator.restoreAttempts == 1)
    _ = window.makeFirstResponder(nil)
    try await window.waitForEditor()
    #expect(window.attempts == 2)
    for _ in 0..<100 where window.coordinator.restoreAttempts != 0 {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(window.coordinator.restoreAttempts == 0)
  }

  @Test(arguments: [0, 1, 2])
  func keepsTheKeyboardAfterTemporaryLoss(losses: Int) async throws {
    let window = RestoreWindow()
    defer { window.finish() }
    try await window.start()
    window.losses = losses
    _ = window.makeFirstResponder(nil)
    try await window.waitForEditor()
    #expect(window.attempts == losses + 1)
  }
}

@MainActor
private final class RestoreWindow: NSWindow {
  let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 30))
  let anchor = WindowTextFieldFocusAnchor.AnchorView()
  let coordinator = WindowTextFieldFocusAnchor.Coordinator()
  var losses = 0
  var nextTurn = false
  var attempts = 0

  init() {
    super.init(
      contentRect: field.frame, styleMask: .borderless, backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    field.identifier = NSUserInterfaceItemIdentifier("search")
    contentView?.addSubview(field)
    contentView?.addSubview(anchor)
  }

  override var isKeyWindow: Bool { true }

  func requestFocus() {
    coordinator.configure(
      focusRequest: UUID(), identifier: "search", label: "Search", canFocus: { true },
      expectedText: nil, selection: nil, onFocused: nil, onFieldFocus: nil, view: anchor)
  }

  func start() async throws {
    requestFocus()
    try await waitForEditor()
    attempts = 0
  }

  func waitForEditor() async throws {
    for _ in 0..<100 {
      try await Task.sleep(for: .milliseconds(20))
      if let editor = field.currentEditor(), firstResponder === editor { return }
    }
    Issue.record("Field did not regain the keyboard")
  }

  func finish() {
    coordinator.cancel()
    contentView = nil
    close()
  }

  override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
    let accepted = super.makeFirstResponder(responder)
    guard responder === field else { return accepted }
    attempts += 1
    guard accepted, losses > 0 else { return accepted }
    losses -= 1
    if nextTurn {
      DispatchQueue.main.async { [weak self] in _ = self?.makeFirstResponder(nil) }
    } else {
      super.makeFirstResponder(nil)
    }
    return accepted
  }
}
