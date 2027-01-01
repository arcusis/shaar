// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite(.serialized, .keyboardTurn, .timeLimit(.minutes(1))) @MainActor
struct TextFieldFocusHandoffTests {
  @Test func findBarReclaimsAndRetainsFocusFromChromiumPageOffscreen() async throws {
    let fixture = makeFixture()
    defer { fixture.cleanUp() }

    // Simulate Chromium's non-SwiftUI page view owning first responder.
    #expect(fixture.window.makeFirstResponder(fixture.pageView))
    #expect(fixture.window.firstResponder === fixture.pageView)

    // Initial Command-F reclaims first responder offscreen.
    fixture.store.showPageFind()
    let findPrompt = PanelsL10n.string("Find in page")
    let firstField = try await waitForFocusedField(
      in: fixture.window, host: fixture.host, placeholder: findPrompt)
    #expect(firstField.placeholderString == findPrompt)

    // Returning focus to the page and receiving find updates must not steal focus back.
    #expect(fixture.window.makeFirstResponder(fixture.pageView))
    fixture.store.updatePageFindQuery("needle")
    fixture.store.receiveFindResult(
      tabID: try #require(fixture.store.pageFind?.tabID),
      requestID: try #require(fixture.store.pageFind?.requestID),
      count: 3, active: 1, final: true)
    await pumpRunLoop(host: fixture.host)
    #expect(fixture.window.firstResponder === fixture.pageView)

    // Repeat Command-F (same pageFind.id, new focusRequest) reclaims first responder.
    let originalID = try #require(fixture.store.pageFind?.id)
    fixture.store.showPageFind()
    #expect(fixture.store.pageFind?.id == originalID)
    let repeatField = try await waitForFocusedField(
      in: fixture.window, host: fixture.host, placeholder: findPrompt)
    #expect(repeatField.placeholderString == findPrompt)
  }

  @Test func commandPanelReclaimsFocusRepeatedlyFromPageAndSelectsURL() async throws {
    let url = URL(string: "https://example.com/article")!
    let fixture = makeFixture(url: url)
    defer { fixture.cleanUp() }

    // Mirror #4026: four consecutive Command-T / Escape cycles with the page holding focus.
    for _ in 0..<4 {
      #expect(fixture.window.makeFirstResponder(fixture.pageView))
      #expect(fixture.window.firstResponder === fixture.pageView)

      fixture.store.showCommand()
      let field = try await waitForFocusedField(
        in: fixture.window, host: fixture.host, placeholder: CommandPanel.searchPrompt)
      #expect(field.placeholderString == CommandPanel.searchPrompt)

      fixture.store.dismissCommand()
      await pumpRunLoop(host: fixture.host)
    }

    // Command-L from the page reclaims first responder and selects the full URL.
    #expect(fixture.window.makeFirstResponder(fixture.pageView))
    fixture.store.showAddressEditor()
    let addressField = try await waitForFocusedField(
      in: fixture.window, host: fixture.host, placeholder: CommandPanel.searchPrompt)
    let editor = try #require(addressField.currentEditor() as? NSTextView)
    #expect(editor.string == url.absoluteString)
    #expect(
      editor.selectedRange()
        == NSRange(location: 0, length: (url.absoluteString as NSString).length)
    )

    // Moving focus back to the page while the launcher stays open must not steal on filter updates.
    #expect(fixture.window.makeFirstResponder(fixture.pageView))
    fixture.store.commandFilter = .tabs
    await pumpRunLoop(host: fixture.host)
    #expect(fixture.window.firstResponder === fixture.pageView)

    // Repeat Command-T while the launcher is already open reclaims first responder.
    fixture.store.showCommand()
    let repeatField = try await waitForFocusedField(
      in: fixture.window, host: fixture.host, placeholder: CommandPanel.searchPrompt)
    #expect(repeatField.placeholderString == CommandPanel.searchPrompt)
  }

  @Test func focusAnchorRetriesWhenMakeFirstResponderTemporarilyRejects() async throws {
    let window = FlakyFirstResponderTestWindow(
      contentRect: NSRect(origin: .zero, size: NSSize(width: 900, height: 600)),
      styleMask: .borderless, backing: .buffered, defer: false)
    let fixture = makeFixture(window: window)
    defer { fixture.cleanUp() }

    // FindFloatingBar retries after transient makeFirstResponder rejections.
    #expect(window.makeFirstResponder(fixture.pageView))
    window.remainingFieldRejections = 2
    window.rejectedFieldAttempts = 0
    fixture.store.showPageFind()
    let findField = try await waitForFocusedField(
      in: window, host: fixture.host, placeholder: PanelsL10n.string("Find in page"))
    #expect(window.rejectedFieldAttempts == 2)
    #expect(findField.placeholderString == PanelsL10n.string("Find in page"))

    // CommandPanel also retries after transient makeFirstResponder rejections.
    fixture.store.dismissPageFind()
    await pumpRunLoop(host: fixture.host)
    #expect(window.makeFirstResponder(fixture.pageView))
    window.remainingFieldRejections = 2
    window.rejectedFieldAttempts = 0
    fixture.store.showCommand()
    let commandField = try await waitForFocusedField(
      in: window, host: fixture.host, placeholder: CommandPanel.searchPrompt)
    #expect(window.rejectedFieldAttempts == 2)
    #expect(commandField.placeholderString == CommandPanel.searchPrompt)
  }

  @Test func focusAnchorDefersWhileSheetAttachedAndClaimsWhenSheetEnds() async throws {
    let window = AttachedSheetTestWindow(
      contentRect: NSRect(origin: .zero, size: NSSize(width: 900, height: 600)),
      styleMask: .borderless, backing: .buffered, defer: false)
    let sheet = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 320, height: 180),
      styleMask: .borderless, backing: .buffered, defer: false)
    sheet.isReleasedWhenClosed = false
    defer { sheet.close() }

    let fixture = makeFixture(window: window)
    defer { fixture.cleanUp() }

    #expect(window.makeFirstResponder(fixture.pageView))
    window.simulatedAttachedSheet = sheet

    fixture.store.showCommand()
    await pumpRunLoop(host: fixture.host)
    // Must not steal focus while a sheet is still attached.
    #expect(window.firstResponder === fixture.pageView)

    // Once the sheet finishes dismissing, didEndSheet completes the pending focus handoff.
    window.simulatedAttachedSheet = nil
    NotificationCenter.default.post(name: NSWindow.didEndSheetNotification, object: window)
    let field = try await waitForFocusedField(
      in: window, host: fixture.host, placeholder: CommandPanel.searchPrompt)
    #expect(field.placeholderString == CommandPanel.searchPrompt)

    // Same sheet deferral applies to FindFloatingBar.
    fixture.store.dismissCommand()
    await pumpRunLoop(host: fixture.host)
    #expect(window.makeFirstResponder(fixture.pageView))
    window.simulatedAttachedSheet = sheet
    fixture.store.showPageFind()
    await pumpRunLoop(host: fixture.host)
    #expect(window.firstResponder === fixture.pageView)

    window.simulatedAttachedSheet = nil
    NotificationCenter.default.post(name: NSWindow.didEndSheetNotification, object: window)
    let findField = try await waitForFocusedField(
      in: window, host: fixture.host, placeholder: PanelsL10n.string("Find in page"))
    #expect(findField.placeholderString == PanelsL10n.string("Find in page"))
  }

  @Test func sameTurnSurfaceSwitchesKeepWinningFieldFocused() async throws {
    let fixture = makeFixture()
    defer { fixture.cleanUp() }

    #expect(fixture.window.makeFirstResponder(fixture.pageView))
    fixture.store.showPageFind()
    fixture.store.showCommand()
    let commandField = try await waitForFocusedField(
      in: fixture.window, host: fixture.host, placeholder: CommandPanel.searchPrompt)
    #expect(fixture.store.commandIsOpen)
    #expect(fixture.store.pageFind == nil)
    #expect(commandField.placeholderString == CommandPanel.searchPrompt)

    #expect(fixture.window.makeFirstResponder(fixture.pageView))
    fixture.store.showCommand()
    fixture.store.showPageFind()
    let findPrompt = PanelsL10n.string("Find in page")
    let findField = try await waitForFocusedField(
      in: fixture.window, host: fixture.host, placeholder: findPrompt)
    #expect(!fixture.store.commandIsOpen)
    #expect(fixture.store.pageFind != nil)
    #expect(findField.placeholderString == findPrompt)
  }

  @Test func reclaimsFocusIfSameTurnTeardownResetsFirstResponderToWindow() async throws {
    let window = TeardownResetTestWindow(
      contentRect: NSRect(origin: .zero, size: NSSize(width: 900, height: 600)),
      styleMask: .borderless, backing: .buffered, defer: false)
    let fixture = makeFixture(window: window)
    defer { fixture.cleanUp() }

    #expect(window.makeFirstResponder(fixture.pageView))
    window.resetOnceOnNextFieldFocus = true
    fixture.store.showCommand()
    while !window.didResetToWindow {
      fixture.host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(10))
    }
    let field = try await waitForFocusedField(
      in: window, host: fixture.host, placeholder: CommandPanel.searchPrompt)
    #expect(field.placeholderString == CommandPanel.searchPrompt)
  }

  @Test func doesNotStealFocusIfAnotherViewClaimsFirstResponderAfterFocus() async throws {
    let fixture = makeFixture()
    defer { fixture.cleanUp() }

    #expect(fixture.window.makeFirstResponder(fixture.pageView))
    fixture.store.showCommand()
    _ = try await waitForFocusedField(
      in: fixture.window, host: fixture.host, placeholder: CommandPanel.searchPrompt)
    #expect(fixture.window.makeFirstResponder(fixture.pageView))
    await pumpRunLoop(host: fixture.host)
    #expect(fixture.window.firstResponder === fixture.pageView)
  }

  /// SwiftUI text fields in all windows share one field editor.
  @Test func panelGetsTheKeyboardBackWhenItsWindowBecomesKeyAgain() async throws {
    let first = makeFixture()
    let second = makeFixture()
    defer {
      first.cleanUp()
      second.cleanUp()
    }
    let prompt = CommandPanel.searchPrompt

    first.store.showCommand()
    let field = try await waitForFocusedField(
      in: first.window, host: first.host, placeholder: prompt)
    first.store.commandQuery = "draft"
    while field.stringValue != "draft" { await pumpRunLoop(host: first.host) }

    first.window.simulatedKey = false
    second.store.showCommand()
    _ = try await waitForFocusedField(in: second.window, host: second.host, placeholder: prompt)
    #expect(first.window.firstResponder === first.window)
    let focusCount = first.window.fieldFocusCount
    await pumpRunLoop(host: first.host)
    #expect(first.window.fieldFocusCount == focusCount)
    _ = try await waitForFocusedField(in: second.window, host: second.host, placeholder: prompt)

    second.window.simulatedKey = false
    first.window.simulatedKey = true
    NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: first.window)
    let restored = try await waitForFocusedField(
      in: first.window, host: first.host, placeholder: prompt)
    #expect(restored.stringValue == "draft")
    #expect(restored.currentEditor()?.selectedRange == NSRange(location: 5, length: 0))
  }

  @Test func fieldsGetTheKeyboardBackHoweverLateTheWindowTakesIt() async throws {
    let url = URL(string: "https://example.com/article")!
    let fixture = makeFixture(url: url)
    defer { fixture.cleanUp() }

    fixture.store.showAddressEditor()
    for _ in 0..<2 {
      let field = try await waitForFocusedField(
        in: fixture.window, host: fixture.host, placeholder: CommandPanel.searchPrompt)
      #expect(
        field.currentEditor()?.selectedRange
          == NSRange(location: 0, length: (url.absoluteString as NSString).length))
      await pumpRunLoop(host: fixture.host)
      #expect(fixture.window.makeFirstResponder(nil))
      #expect(fixture.window.firstResponder === fixture.window)
    }
    _ = try await waitForFocusedField(
      in: fixture.window, host: fixture.host, placeholder: CommandPanel.searchPrompt)

    fixture.store.showPageFind()
    let findPrompt = PanelsL10n.string("Find in page")
    _ = try await waitForFocusedField(
      in: fixture.window, host: fixture.host, placeholder: findPrompt)
    await pumpRunLoop(host: fixture.host)
    #expect(fixture.window.makeFirstResponder(nil))
    _ = try await waitForFocusedField(
      in: fixture.window, host: fixture.host, placeholder: findPrompt)
  }

  @Test func fieldLeavesTheKeyboardAloneAfterAClickElsewhere() async throws {
    let fixture = makeFixture()
    defer { fixture.cleanUp() }
    let window = fixture.window

    fixture.store.showCommand()
    _ = try await waitForFocusedField(
      in: window, host: fixture.host, placeholder: CommandPanel.searchPrompt)
    #expect(window.makeFirstResponder(fixture.pageView))
    await pumpRunLoop(host: fixture.host)
    #expect(window.makeFirstResponder(nil))
    await pumpRunLoop(host: fixture.host)
    #expect(window.firstResponder === window)
  }

  @Test func fieldLeavesTheKeyboardAloneAfterItsPanelCloses() async throws {
    let panel = PanelState()
    let host = NSHostingView(
      rootView: TextField("Search", text: .constant(""))
        .background(
          WindowTextFieldFocusAnchor(
            focusRequest: UUID(), identifier: "search", label: "Search",
            canFocus: { panel.isOpen })))
    let window = FocusHandoffTestWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 60),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    _ = try await waitForFocusedField(in: window, host: host, placeholder: "Search")

    panel.isOpen = false
    #expect(window.makeFirstResponder(nil))
    await pumpRunLoop(host: host)
    #expect(window.firstResponder === window)
  }

  @Test func fieldWaitsForASheetBeforeTakingTheKeyboardBack() async throws {
    let window = AttachedSheetTestWindow(
      contentRect: NSRect(origin: .zero, size: NSSize(width: 900, height: 600)),
      styleMask: .borderless, backing: .buffered, defer: false)
    let sheet = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 320, height: 180),
      styleMask: .borderless, backing: .buffered, defer: false)
    sheet.isReleasedWhenClosed = false
    defer { sheet.close() }
    let fixture = makeFixture(window: window)
    defer { fixture.cleanUp() }

    fixture.store.showCommand()
    _ = try await waitForFocusedField(
      in: window, host: fixture.host, placeholder: CommandPanel.searchPrompt)
    window.simulatedAttachedSheet = sheet
    #expect(window.makeFirstResponder(nil))
    await pumpRunLoop(host: fixture.host)
    #expect(window.firstResponder === window)

    window.simulatedAttachedSheet = nil
    NotificationCenter.default.post(name: NSWindow.didEndSheetNotification, object: window)
    _ = try await waitForFocusedField(
      in: window, host: fixture.host, placeholder: CommandPanel.searchPrompt)
  }

  /// History and titles that arrive while somebody types write nothing into the
  /// field: neither between two letters nor after the last one.
  @Test(arguments: [1, 7, 100])
  func everyLetterStaysWhileResultsArriveLate(burst: Int) async throws {
    let fixture = makeFixture()
    defer { fixture.cleanUp() }
    let store = fixture.store
    let profile = store.session.selectedSpace.profileID
    for number in 0..<300 {
      _ = store.session.open(URL(string: "https://tab.example/engine.html?name=\(number)")!)
    }
    let page = try #require(store.session.selectedPage?.tab)
    var version = 0
    store.library.onLoad = { _, _, done in
      let rows: [[String: Any]] = (0..<200).map { row in
        let address = "http://127.0.0.1:49168/engine.html?name=player&row=\(row)"
        return ["u": address, "t": "Page \(version)", "n": 1, "v": [1_766_000_000_000 + version]]
      }
      done(.success(rows))
    }
    func lateChange() {
      version += 1
      store.library.refresh(profile, section: .history)
      store.nativeTabChanged(page.id, url: page.url, title: "Title \(version)")
    }

    store.showCommand()
    let field = try await waitForFocusedField(
      in: fixture.window, host: fixture.host, placeholder: CommandPanel.searchPrompt)
    let address = "http://127.0.0.1:49168/engine.html?name=player&colour=8ecae6"
    var typed = ""
    for letter in address {
      try press(letter, in: fixture.window)
      typed.append(letter)
      #expect(field.currentEditor()?.string == typed && store.commandQuery == typed)
      guard typed.count.isMultiple(of: burst) else { continue }
      lateChange()
      fixture.host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(2))
      #expect(field.currentEditor()?.string == typed && store.commandQuery == typed)
    }
    for _ in 0..<3 {
      lateChange()
      await pumpRunLoop(host: fixture.host)
    }
    #expect(store.library.history[profile]?.first?.title == "Page \(version)")
    #expect(store.session.selectedPage?.tab.title == "Title \(version)")
    #expect(!store.results.isEmpty)
    #expect(field.stringValue == address && store.commandQuery == address)
  }

  /// A key as macOS delivers it to the window in front.
  private func press(_ letter: Character, in window: NSWindow) throws {
    for type in [NSEvent.EventType.keyDown, .keyUp] {
      let event = NSEvent.keyEvent(
        with: type, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: String(letter),
        charactersIgnoringModifiers: String(letter), isARepeat: false, keyCode: 0)
      window.sendEvent(try #require(event))
    }
  }

  private struct Fixture {
    let store: BrowserStore
    let host: NSHostingView<BrowserWindow>
    let pageView: FocusablePageView
    let window: FocusHandoffTestWindow

    @MainActor func cleanUp() {
      window.contentView = nil
      window.close()
    }
  }

  private func makeFixture(
    url: URL = URL(string: "https://example.com")!,
    window customWindow: FocusHandoffTestWindow? = nil
  ) -> Fixture {
    var session = BrowserSession.fresh()
    _ = session.open(url)
    let store = BrowserStore(session: session)
    let size = NSSize(width: 900, height: 600)
    let container = NSView(frame: NSRect(origin: .zero, size: size))
    let host = NSHostingView(rootView: BrowserWindow(store: store))
    host.frame = NSRect(origin: .zero, size: size)
    let pageView = FocusablePageView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    container.addSubview(host)
    container.addSubview(pageView)

    let window =
      customWindow
      ?? FocusHandoffTestWindow(
        contentRect: NSRect(origin: .zero, size: size),
        styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = container
    host.layoutSubtreeIfNeeded()
    return Fixture(store: store, host: host, pageView: pageView, window: window)
  }

  /// Looks again each time the window's first responder changes. The suite's time limit ends the wait.
  private func waitForFocusedField(
    in window: FocusHandoffTestWindow, host: NSView, placeholder: String
  ) async throws -> NSTextField {
    host.layoutSubtreeIfNeeded()
    if let field = focusedField(in: window, placeholder: placeholder) { return field }
    for await _ in window.responderChanges {
      host.layoutSubtreeIfNeeded()
      if let field = focusedField(in: window, placeholder: placeholder) { return field }
    }
    throw CancellationError()
  }

  private func focusedField(in window: NSWindow, placeholder: String) -> NSTextField? {
    guard let editor = window.firstResponder as? NSTextView,
      let field = editor.delegate as? NSTextField,
      field.currentEditor() === editor,
      field.placeholderString == placeholder
    else { return nil }
    return field
  }

  private func pumpRunLoop(host: NSView) async {
    for _ in 0..<4 {
      host.layoutSubtreeIfNeeded()
      try? await Task.sleep(for: .milliseconds(25))
    }
  }
}

@MainActor private final class PanelState {
  var isOpen = true
}

private final class FocusablePageView: NSView {
  override var acceptsFirstResponder: Bool { true }
}

private class FocusHandoffTestWindow: FieldTestWindow {
  var simulatedKey = true
  private(set) var fieldFocusCount = 0
  let responderChanges: AsyncStream<Void>
  private let responderChanged: AsyncStream<Void>.Continuation

  override init(
    contentRect: NSRect, styleMask: NSWindow.StyleMask, backing: NSWindow.BackingStoreType,
    defer flag: Bool
  ) {
    (responderChanges, responderChanged) = AsyncStream.makeStream()
    super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
  }

  override var claimsKeyboard: Bool { simulatedKey }

  override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
    if responder is NSTextField { fieldFocusCount += 1 }
    defer { responderChanged.yield() }
    return super.makeFirstResponder(responder)
  }

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }
}

private final class FlakyFirstResponderTestWindow: FocusHandoffTestWindow {
  var remainingFieldRejections = 0
  var rejectedFieldAttempts = 0

  override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
    if responder is NSTextField, remainingFieldRejections > 0 {
      remainingFieldRejections -= 1
      rejectedFieldAttempts += 1
      return false
    }
    return super.makeFirstResponder(responder)
  }
}

private final class AttachedSheetTestWindow: FocusHandoffTestWindow {
  var simulatedAttachedSheet: NSWindow?

  override var attachedSheet: NSWindow? { simulatedAttachedSheet }
}

private final class TeardownResetTestWindow: FocusHandoffTestWindow {
  var resetOnceOnNextFieldFocus = false
  var didResetToWindow = false

  override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
    let accepted = super.makeFirstResponder(responder)
    if accepted, responder is NSTextField, resetOnceOnNextFieldFocus {
      resetOnceOnNextFieldFocus = false
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.didResetToWindow = true
        _ = self.makeFirstResponder(nil)
      }
    }
    return accepted
  }
}
