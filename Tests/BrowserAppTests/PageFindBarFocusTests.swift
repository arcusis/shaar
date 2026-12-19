// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite(.serialized) @MainActor struct PageFindBarFocusTests {
  @Test func findBarReclaimsAndRetainsFocusCorrectlyOffscreen() async throws {
    var session = BrowserSession.fresh()
    _ = session.open(URL(string: "https://example.com")!)
    let store = BrowserStore(session: session)
    let size = NSSize(width: 900, height: 600)
    let container = NSView(frame: NSRect(origin: .zero, size: size))
    let host = NSHostingView(rootView: BrowserWindow(store: store))
    host.frame = NSRect(origin: .zero, size: size)
    let pageView = FocusablePageView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    container.addSubview(host)
    container.addSubview(pageView)

    let window = FindBarFocusTestWindow(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = container
    defer {
      window.contentView = nil
      window.close()
    }
    host.layoutSubtreeIfNeeded()

    // Simulate Chromium's non-SwiftUI page view owning first responder.
    #expect(window.makeFirstResponder(pageView))
    #expect(window.firstResponder === pageView)

    // Initial Cmd-F claims first responder offscreen.
    store.showPageFind()
    let findPrompt = PanelsL10n.string("Find in page")
    let firstField = try await waitForFocusedField(
      in: window, host: host, placeholder: findPrompt)
    #expect(firstField.placeholderString == findPrompt)

    // Moving focus back to the page and receiving find updates must NOT steal focus.
    #expect(window.makeFirstResponder(pageView))
    store.updatePageFindQuery("needle")
    store.receiveFindResult(
      tabID: try #require(store.pageFind?.tabID),
      requestID: try #require(store.pageFind?.requestID),
      count: 3, active: 1, final: true)
    await pumpRunLoop(host: host)
    #expect(window.firstResponder === pageView)

    // Repeat Cmd-F (same pageFind.id, new focusRequest) reclaims first responder.
    let originalID = try #require(store.pageFind?.id)
    store.showPageFind()
    #expect(store.pageFind?.id == originalID)
    let repeatField = try await waitForFocusedField(
      in: window, host: host, placeholder: findPrompt)
    #expect(repeatField.placeholderString == findPrompt)
  }

  @Test func sameTurnFindThenCommandKeepsCommandFocus() async throws {
    var session = BrowserSession.fresh()
    _ = session.open(URL(string: "https://example.com")!)
    let store = BrowserStore(session: session)
    let size = NSSize(width: 900, height: 600)
    let host = NSHostingView(rootView: BrowserWindow(store: store))
    let window = FindBarFocusTestWindow(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    host.layoutSubtreeIfNeeded()

    store.showPageFind()
    store.showCommand()

    let field = try await waitForFocusedField(
      in: window, host: host, placeholder: CommandPanel.searchPrompt)
    #expect(store.commandIsOpen)
    #expect(store.pageFind == nil)
    #expect(field.placeholderString == CommandPanel.searchPrompt)
  }

  private func waitForFocusedField(
    in window: NSWindow, host: NSView, placeholder: String
  ) async throws -> NSTextField {
    for _ in 0..<40 {
      host.layoutSubtreeIfNeeded()
      if let editor = window.firstResponder as? NSTextView,
        let field = editor.delegate as? NSTextField,
        field.currentEditor() === editor,
        field.placeholderString == placeholder
      {
        return field
      }
      try await Task.sleep(for: .milliseconds(25))
    }
    let editor = try #require(window.firstResponder as? NSTextView)
    let field = try #require(editor.delegate as? NSTextField)
    #expect(field.placeholderString == placeholder)
    return field
  }

  private func pumpRunLoop(host: NSView) async {
    for _ in 0..<4 {
      host.layoutSubtreeIfNeeded()
      try? await Task.sleep(for: .milliseconds(25))
    }
  }
}

private final class FocusablePageView: NSView {
  override var acceptsFirstResponder: Bool { true }
}

private final class FindBarFocusTestWindow: NSWindow {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }
}
