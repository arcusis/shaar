// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import SwiftUI
import Testing

@testable import ArcusisBrowser

/// Keys typed right after Command-T, before the field has the keyboard, go to the field.
@Suite(.serialized, .keyboardTurn, .timeLimit(.minutes(1))) @MainActor
struct EarlyKeysTests {
  @Test(arguments: [1, 2])
  func typingDuringFocusRecoveryReachesTheCommandField(losses: Int) async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    try fixture.press("t", .command)
    _ = try await fixture.field(CommandPanel.searchPrompt)
    let window = try #require(fixture.window as? EarlyKeysWindow)
    fixture.store.earlyKeys.deliver { fixture.store.keyboardHolder }
    window.losses = losses
    window.onLoss = { try fixture.type("x") }
    defer { window.onLoss = nil }
    _ = window.makeFirstResponder(nil)
    #expect(await fixture.eventually { fixture.store.commandQuery == "x" })
    #expect(fixture.page.keys.isEmpty)
  }

  @Test(arguments: [false, true], [false, true])
  func findYieldsToThePageImmediately(isPrivate: Bool, tab: Bool) async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    if isPrivate { try fixture.openPrivateWindow() }
    fixture.store.showPageFind()
    let editor = try await fixture.field(PanelsL10n.string("Find in page"))
    let field = try #require(editor.delegate as? NSTextField)
    fixture.store.earlyKeys.deliver { fixture.store.keyboardHolder }
    field.nextKeyView = fixture.page
    _ = fixture.window.makeFirstResponder(nil)
    try fixture.type("a")
    if tab {
      fixture.window.selectKeyView(following: field)
    } else {
      _ = fixture.window.makeFirstResponder(fixture.page)
    }
    try #require(fixture.window.firstResponder === fixture.page)
    try fixture.type("bc")
    #expect(fixture.page.keys == ["down a", "up a", "down b", "up b", "down c", "up c"])
    #expect(fixture.store.pageFind?.query == "")
  }

  @Test(arguments: [false, true])
  func escapeDuringRecoveryClosesTheFieldImmediately(find: Bool) async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    if find {
      fixture.store.showPageFind()
      _ = try await fixture.field(PanelsL10n.string("Find in page"))
    } else {
      try fixture.press("t", .command)
      _ = try await fixture.field(CommandPanel.searchPrompt)
    }
    fixture.store.earlyKeys.deliver { fixture.store.keyboardHolder }
    _ = fixture.window.makeFirstResponder(nil)
    try fixture.type("a")
    try fixture.press("\u{1B}", code: 53)
    #expect(!fixture.store.commandIsOpen && fixture.store.pageFind == nil)
    #expect(fixture.page.keys.isEmpty)
  }

  @Test(arguments: [false, true])
  func aClickBeforeTheFieldSettlesLetsThePageType(find: Bool) async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    if find {
      fixture.store.showPageFind()
      _ = try await fixture.field(PanelsL10n.string("Find in page"))
    } else {
      try fixture.press("t", .command)
      _ = try await fixture.field(CommandPanel.searchPrompt)
    }
    // Recreate the pending first delivery even if the editor already settled.
    fixture.store.earlyKeys.start(for: fixture.store.keyboardHolder)
    try fixture.type("x")
    try #require(fixture.window.makeFirstResponder(fixture.page))
    try fixture.type("abc")
    #expect(fixture.page.keys == ["down a", "up a", "down b", "up b", "down c", "up c"])
  }

  @Test func aTransientResponderDoesNotEndFocusRecovery() async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    try fixture.press("t", .command)
    let editor = try await fixture.field(CommandPanel.searchPrompt)
    let field = try #require(editor.delegate as? NSTextField)
    try #require(fixture.window.makeFirstResponder(fixture.page))
    try #require(fixture.window.makeFirstResponder(field))
    await Task.yield()
    _ = fixture.window.makeFirstResponder(nil)
    #expect(await fixture.eventually { fixture.window.firstResponder === field.currentEditor() })
  }

  @Test func recoveryReplaysShortcutsOnceInOrder() async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    try fixture.press("t", .command)
    _ = try await fixture.field(CommandPanel.searchPrompt)
    let keys = fixture.store.earlyKeys
    keys.deliver { fixture.store.keyboardHolder }
    var replay: [UInt16] = []
    keys.send = { replay.append($0.keyCode) }
    _ = fixture.window.makeFirstResponder(nil)
    try fixture.press("t", .command, code: 17)
    try fixture.press("w", .command, code: 13)
    #expect(replay.isEmpty)
    #expect(await fixture.eventually { replay == [17, 13] })
    keys.deliver { fixture.store.keyboardHolder }
    #expect(replay == [17, 13])
    #expect(fixture.page.keys.isEmpty)
  }

  @Test func findKeepsTypingDuringFocusRecovery() async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    fixture.store.showPageFind()
    _ = try await fixture.field(PanelsL10n.string("Find in page"))
    fixture.store.earlyKeys.deliver { fixture.store.keyboardHolder }
    _ = fixture.window.makeFirstResponder(nil)
    try fixture.type("xy")
    #expect(await fixture.eventually { fixture.store.pageFind?.query == "xy" })
    #expect(fixture.page.keys.isEmpty)
  }

  @Test func commandLauncherFilterSwitchesKeepKeysWaitingForTheField() async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    try fixture.press("t", .command)
    try fixture.type("he")
    fixture.store.commandFilter = .tabs
    fixture.store.resumeCommandTyping()
    try fixture.type("ro")
    fixture.store.commandFilter = .history
    fixture.store.resumeCommandTyping()
    try fixture.type("n")
    #expect(await fixture.eventually { fixture.store.commandQuery == "heron" })
    #expect(fixture.store.commandFilter == .history)
    #expect(fixture.page.keys.isEmpty)
  }

  @Test(arguments: [1, 1000]) func typingAtOnceOpensTheAddress(tabs: Int) async throws {
    let fixture = try EarlyKeysFixture(tabs: tabs)
    defer { fixture.cleanUp() }
    let address = "http://127.0.0.1:49168/titled.html?name=heron"

    try fixture.press("t", .command)
    #expect(fixture.store.commandIsOpen)
    try fixture.type(address)
    #expect(fixture.page.keys.isEmpty && fixture.store.commandQuery.isEmpty)
    _ = try await fixture.field(CommandPanel.searchPrompt)
    #expect(await fixture.eventually { fixture.store.commandQuery == address })

    try fixture.press("t", .command)
    try fixture.type(address + "\r")
    #expect(await fixture.eventually { !fixture.store.commandIsOpen })
    #expect(fixture.selected == address)
    #expect(!fixture.store.commandIsOpen && fixture.page.keys.isEmpty)
  }

  @Test func everyKeyTakesItsTurn() async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    try fixture.press("t", .command)
    try fixture.type("herox")
    try fixture.press("\u{7F}", code: 51)
    try fixture.type("n")
    try fixture.press("\u{F702}", [.function, .numericPad], code: 123)
    try fixture.type("-")
    #expect(await fixture.eventually { fixture.store.commandQuery == "hero-n" })
    #expect(fixture.page.keys.isEmpty)
  }

  @Test func lettersOfOtherLanguagesReachTheField() async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    try fixture.press("t", .command)
    try fixture.type("שלום é日本")
    #expect(await fixture.eventually { fixture.store.commandQuery == "שלום é日本" })
    #expect(fixture.page.keys.isEmpty)
  }

  /// The clipboard belongs to whoever runs the tests, so Paste in the menu gives a word of its own.
  @Test func pasteTakesItsTurn() async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    let paste = PasteOfAWord(window: fixture.window)
    let item = try #require(fixture.pasteItem)
    item.target = paste
    item.action = #selector(PasteOfAWord.insert)
    try fixture.press("t", .command)
    try fixture.type("a")
    try fixture.press("v", .command, code: 9)
    try fixture.type("b")
    #expect(await fixture.eventually { fixture.store.commandQuery == "aheronb" })
    #expect(fixture.page.keys.isEmpty)
  }

  /// The app reads the text of a key before the field gets it. The accent has to stay all the same.
  @Test(.enabled { await EarlyKeysFixture.optionEIsADeadKey })
  func aDeadKeyGivesItsLetter() async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    let send = fixture.store.earlyKeys.send
    fixture.store.earlyKeys.send = {
      // macOS does this for the app in front, which no test is.
      (fixture.window.firstResponder as? NSTextView)?.inputContext?.activate()
      send($0)
    }
    try fixture.press("t", .command)
    for (code, flags) in [(CGKeyCode(45), CGEventFlags()), (14, .maskAlternate), (14, [])] {
      let key = try fixture.systemKey(code, flags)
      _ = key.characters
      fixture.send(key)
    }
    let hasAccent = await fixture.eventually { fixture.store.commandQuery == "n\u{E9}" }
    // The layout belongs to the whole Mac. Somebody can change it while the test runs.
    if !hasAccent && !EarlyKeysFixture.optionEIsADeadKey {
      try Test.cancel("The keyboard layout of this Mac changed during the test.")
    }
    #expect(hasAccent, "\(fixture.whatHappened)")
    #expect(fixture.page.keys.isEmpty)
  }

  /// While WebKit has a page in fullscreen, keys come from the application and not from AppKit's
  /// monitor. The page of another window can be the one in fullscreen.
  @Test func keysWaitWhileWebKitHasAPageInFullscreen() async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    try fixture.showWebKitFullscreen()
    fixture.store.earlyKeys.send = { [weak fixture] in fixture?.sendToApplication($0) }
    fixture.store.showCommand()
    for letter in "heron" {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        fixture.sendToApplication(try fixture.key(type, String(letter)))
      }
    }
    #expect(fixture.page.keys.isEmpty && fixture.store.commandQuery.isEmpty)
    #expect(await fixture.eventually { fixture.store.commandQuery == "heron" })
    #expect(fixture.page.keys.isEmpty)
  }

  /// The panel opens only once the page is back in the browser window. Until then its own window has
  /// the keyboard.
  @Test func keysWaitWhileThePageLeavesFullscreen() async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    let view = try fixture.showWebKitWindow()
    for address in ["https://heron.example/", "https://ibis.example/"] {
      try fixture.press("t", .command)
      try fixture.type(address + "\r")
    }
    #expect(!fixture.store.commandIsOpen && fixture.page.keys.isEmpty)
    view.move(to: .notInFullscreen)
    #expect(await fixture.eventually { fixture.selected == "https://ibis.example/" })
    let urls = fixture.store.session.selectedSpace.tabs.map(\.url.absoluteString)
    #expect(urls.contains("https://heron.example/"))
    #expect(fixture.page.keys.isEmpty)
  }

  @Test func findGetsItsWordAfterFullscreen() async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    let view = try fixture.showWebKitWindow()
    try fixture.press("f", .command, code: 3)
    try fixture.type("heron")
    view.move(to: .notInFullscreen)
    #expect(await fixture.eventually { fixture.store.pageFind?.query == "heron" })
    #expect(fixture.page.keys.isEmpty)
  }

  /// The panel is asked for while keys are still on their way. They name the window that the page had,
  /// or none.
  @Test(arguments: [true, false])
  func keysOnTheirWayWhenThePanelOpensReachTheField(nameThePagesWindow: Bool) async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    let view = try fixture.showWebKitWindow()
    try fixture.press("t", .command)
    try fixture.type("h")
    let late = try fixture.keysOnTheirWay("ero", nameThePagesWindow: nameThePagesWindow)
    view.move(to: .notInFullscreen)
    #expect(await eventually { fixture.store.commandIsOpen })
    #expect(fixture.store.commandQuery.isEmpty, "The field must not have the keyboard yet")
    late.forEach(fixture.send)
    try fixture.type("n")
    #expect(
      await fixture.eventually { fixture.store.commandQuery == "heron" }, "\(fixture.whatHappened)")
    #expect(fixture.page.keys.isEmpty)
  }

  /// For a moment WebKit's window still has the keyboard, but the page has left it. No browser window
  /// is active then. The window can also be gone before its key arrives.
  @Test(arguments: [false, true])
  func aKeyForTheWindowThatThePageHasLeftReachesTheField(windowIsGone: Bool) async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    let view = try fixture.showWebKitWindow()
    try fixture.press("t", .command)
    try fixture.type("he")
    let late = try fixture.keysOnTheirWay("r", nameThePagesWindow: true)
    fixture.takePageOutOfItsWindow(view)
    #expect(fixture.host.activeContext == nil)
    if windowIsGone { fixture.closeWebKitWindow() }
    late.forEach(fixture.send)
    view.move(to: .notInFullscreen)
    #expect(await eventually { fixture.store.commandIsOpen })
    try fixture.type("on")
    #expect(
      await fixture.eventually { fixture.store.commandQuery == "heron" }, "\(fixture.whatHappened)")
    #expect(fixture.page.keys.isEmpty)
  }

  /// The second Command-T comes while the first one still waits, for the window that the page has left.
  @Test func aSecondAddressWaitsWithTheFirstWhenThePageHasLeftItsWindow() async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    let view = try fixture.showWebKitWindow()
    try fixture.press("t", .command)
    try fixture.type("https://heron.example/\r")
    fixture.takePageOutOfItsWindow(view)
    try fixture.press("t", .command)
    try fixture.type("https://ibis.example/\r")
    #expect(!fixture.store.commandIsOpen)
    view.move(to: .notInFullscreen)
    #expect(await fixture.eventually { fixture.selected == "https://ibis.example/" })
    let urls = fixture.store.session.selectedSpace.tabs.map(\.url.absoluteString)
    #expect(urls.contains("https://heron.example/"), "\(urls)")
  }

  /// Another window that gets the keyboard on the way keeps its own keys.
  @Test func aKeyOfAnotherWindowDoesNotWaitForTheField() throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    let view = try fixture.showWebKitWindow()
    try fixture.press("t", .command)
    fixture.takePageOutOfItsWindow(view)
    let other = try fixture.showOtherWindow()
    #expect(!fixture.host.takesKey(try fixture.key(.keyDown, "a", window: other.windowNumber)))
    #expect(fixture.host.takesKey(try fixture.key(.keyDown, "a", window: 0)))
  }

  @Test func aLateKeyOfThePageIsNotTypedOnceThePanelIsClosed() async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    let view = try fixture.showWebKitWindow()
    try fixture.press("t", .command)
    let late = try fixture.keysOnTheirWay("a", nameThePagesWindow: true)
    view.move(to: .notInFullscreen)
    try #require(await eventually { fixture.store.commandIsOpen })
    fixture.window.contentView?.layoutSubtreeIfNeeded()
    fixture.store.dismissCommand()
    try #require(late.allSatisfy { $0.window?.firstResponder === fixture.page })
    late.forEach(fixture.send)
    #expect(fixture.page.keys == ["down a", "up a"], "\(fixture.whatHappened)")
    fixture.store.showCommand()
    try fixture.type("heron")
    #expect(await fixture.eventually { fixture.store.commandQuery == "heron" })
  }

  /// As in an ordinary window: the panel opens, gets the letters before Escape, and closes.
  @Test func escapeWhileThePageLeavesFullscreenClosesThePanel() async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    let view = try fixture.showWebKitWindow()
    try fixture.press("t", .command)
    try fixture.type("he")
    try fixture.press("\u{1B}", code: 53)
    try fixture.type("ron")
    view.move(to: .notInFullscreen)
    #expect(
      await fixture.eventually {
        fixture.store.commandQuery == "he" && !fixture.store.commandIsOpen
      },
      "\(fixture.whatHappened)")
    #expect(fixture.page.keys.isEmpty)
  }

  /// Shortcuts that open no field still go where they went before.
  @Test func keysOfThePageDoNotWaitForTheEndOfFullscreen() throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    _ = try fixture.showWebKitWindow()
    try fixture.press("t", .command)
    #expect(!fixture.host.takesKey(try fixture.key(.keyDown, "k", .command, code: 40)))
    #expect(fixture.host.takesKey(try fixture.key(.keyDown, "a")))
  }

  @Test func aShortcutWithoutAFieldKeepsNoKeys() throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    _ = try fixture.showWebKitWindow()
    for command in [BrowserMenuCommand.reload, .sidebar] {
      fixture.host.perform(command)
      #expect(!fixture.host.takesKey(try fixture.key(.keyDown, "a")))
    }
  }

  @Test func aPageThatStaysInFullscreenGetsItsKeysAgain() async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    _ = try fixture.showWebKitWindow(limit: .milliseconds(100))
    try fixture.press("t", .command)
    try fixture.type("a")
    #expect(
      await fixture.eventually {
        (try? fixture.key(.keyDown, "b")).map { !fixture.host.takesKey($0) } == true
      })
    #expect(!fixture.store.commandIsOpen && fixture.page.keys.isEmpty)
  }

  /// The tab switcher closes when Control is let go. If it opened later, nothing would close it.
  @Test func controlTabDoesNotWait() throws {
    let fixture = try EarlyKeysFixture(tabs: 3)
    defer { fixture.cleanUp() }
    fixture.store.showPageFind()
    try fixture.press("\t", .control, code: 48)
    #expect(!fixture.store.tabSwitcher.choices.isEmpty)
    fixture.store.tabSwitcher.cancel()
  }

  @Test func aClosedPanelOrFindLetsGoOfItsKeys() throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    let ways: [(open: () -> Void, close: () -> Void)] = [
      (fixture.store.showCommand, fixture.store.dismissCommand),
      (fixture.store.showPageFind, fixture.store.dismissPageFind),
    ]
    for way in ways {
      weak var kept: NSEvent?
      try autoreleasepool {
        way.open()
        let key = try fixture.key(.keyDown, "s", code: 1)
        kept = key
        #expect(fixture.host.takesKey(key))
      }
      #expect(kept != nil)
      way.close()
      #expect(kept == nil)
    }
  }

  @Test func twoAddressesInARowBothOpen() async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    for address in ["https://heron.example/", "https://ibis.example/"] {
      try fixture.press("t", .command)
      try fixture.type(address + "\r")
    }
    #expect(await fixture.eventually { fixture.selected == "https://ibis.example/" })
    let urls = fixture.store.session.selectedSpace.tabs.map(\.url.absoluteString)
    #expect(urls.contains("https://heron.example/"))
    #expect(fixture.page.keys.isEmpty)
  }

  /// The field editor can take keys before SwiftUI installs its exit command. Stop at the
  /// application boundary for Escape so a working responder chain cannot hide that ordering.
  @Test func aKeptEscapeClosesThePanelBeforeItNeedsSwiftUI() async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    var reachedHost = false
    fixture.store.earlyKeys.send = { [weak fixture] event in
      guard let fixture else { return }
      if event.keyCode == 53 {
        reachedHost = true
        fixture.send(event, passToWindow: false)
      } else {
        fixture.send(event)
      }
    }
    try fixture.press("t", .command)
    try fixture.type("he")
    try fixture.press("\u{1B}", code: 53)
    try fixture.type("ron")
    #expect(await fixture.eventually { reachedHost }, "\(fixture.whatHappened)")
    #expect(!fixture.store.commandIsOpen, "\(fixture.whatHappened)")
    #expect(fixture.store.commandQuery == "he")
    #expect(fixture.page.keys.isEmpty)
  }

  @Test func escapeDismissesThePanelWithoutStoppingThePageBehindIt() async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    try fixture.press("t", .command)
    try fixture.type("he")
    #expect(await fixture.eventually { fixture.store.commandQuery == "he" })
    let tab = try #require(fixture.store.session.selectedPage?.tab.id)
    fixture.store.engine?.setPage(
      PageState(loading: true, canGoBack: false, canGoForward: false), for: tab)
    #expect(fixture.store.canStopCurrentPage)
    fixture.store.onStopPage = { _, _ in
      Issue.record("Escape reached the loading page behind the command panel")
      return true
    }
    try fixture.press("\u{1B}", code: 53)
    #expect(!fixture.store.commandIsOpen, "\(fixture.whatHappened)")
  }

  @Test func nothingIsTypedAnywhereAfterEscape() async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    for round in 1...10 {
      fixture.wayOfKeys = []
      try fixture.press("t", .command)
      try fixture.type("he")
      try fixture.press("\u{1B}", code: 53)
      try fixture.type("ron")
      let closed = await fixture.eventually { !fixture.store.commandIsOpen }
      var atFailure = ""
      if !closed {
        atFailure = fixture.whatHappened
        // Tells a lost Escape from a panel that no longer closes.
        try fixture.press("\u{1B}", code: 53)
        atFailure += ". A second one: \(fixture.wayOfKeys.last ?? "not sent")"
      }
      #expect(closed, "round \(round): \(atFailure)")
      #expect(fixture.store.commandQuery == "he", "round \(round): \(fixture.whatHappened)")
      #expect(fixture.page.keys.isEmpty, "round \(round): \(fixture.whatHappened)")
      fixture.store.dismissCommand()
    }
  }

  @Test func findGetsItsWord() async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    fixture.store.showPageFind()
    try fixture.type("heron")
    #expect(await fixture.eventually { fixture.store.pageFind?.query == "heron" })
    #expect(fixture.page.keys.isEmpty)
  }

  /// Two windows, one of them private. The other one never sees a key, also when it gets the keyboard
  /// before the field is there.
  @Test(arguments: [false, true])
  func keysOfAPrivateWindowStayThere(userLeaves: Bool) async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    let (ordinary, page) = (fixture.store, fixture.page)
    try fixture.openPrivateWindow()
    #expect(fixture.store !== ordinary && fixture.store.isPrivate)
    try fixture.press("t", .command)
    #expect(fixture.store.commandIsOpen && !ordinary.commandIsOpen)
    try fixture.type("heron")
    #expect(fixture.page.keys.isEmpty && fixture.store.commandQuery.isEmpty)
    if userLeaves {
      fixture.giveKeyboard(to: page.window)
      ordinary.showCommand()
    }
    fixture.window.contentView?.layoutSubtreeIfNeeded()
    let arrives = await fixture.eventually { fixture.store.commandQuery == "heron" }
    #expect(arrives == !userLeaves)
    #expect(ordinary.commandQuery.isEmpty && page.keys.isEmpty && fixture.page.keys.isEmpty)
    #expect(userLeaves || !ordinary.commandIsOpen)
  }

  @Test func aSheetEndsTheKeeping() throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    try fixture.press("t", .command)
    fixture.store.sheet = .downloads(profileID: fixture.store.session.selectedSpace.profileID)
    try fixture.type("a")
    #expect(fixture.page.keys == ["down a", "up a"])
    fixture.store.sheet = nil
    try fixture.type("b")
    #expect(fixture.page.keys.contains("down b"))
  }

  @Test func slowFieldStillReceivesItsKeys() async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    try fixture.press("t", .command)
    try fixture.type("x")
    let keys = fixture.store.earlyKeys
    for _ in 0..<25 { keys.advanceLimit() }
    #expect(await fixture.eventually { fixture.store.commandQuery == "x" })
    #expect(fixture.page.keys.isEmpty)
  }

  @Test func deliveryWaitsForTheSameWindowToBecomeKeyAgain() async throws {
    let fixture = try EarlyKeysFixture()
    defer { fixture.cleanUp() }
    try fixture.press("t", .command)
    _ = try await fixture.field(CommandPanel.searchPrompt)
    let keys = fixture.store.earlyKeys
    keys.start(for: .commandPanel)
    try fixture.type("x")
    fixture.giveKeyboard(to: nil)
    keys.deliver { fixture.store.keyboardHolder }
    #expect(fixture.store.commandQuery.isEmpty)
    fixture.giveKeyboard(to: fixture.window)
    NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: fixture.window)
    #expect(await fixture.eventually { fixture.store.commandQuery == "x" })
    #expect(fixture.page.keys.isEmpty)
  }

  @Test func theKeepingEndsWhenNoFieldTakesTheKeyboard() throws {
    let keys = EarlyKeys()
    let sent = Counter()
    keys.send = { _ in sent.count += 1 }
    let key = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false,
        keyCode: 0))
    #expect(!keys.keep(key, holder: .commandPanel))
    keys.start(for: .commandPanel)
    #expect(keys.keep(key, holder: .commandPanel))
    // A field that never appears must release the keyboard after ten responsive seconds.
    for _ in 0..<99 { keys.advanceLimit() }
    #expect(keys.keep(key, holder: .commandPanel))
    keys.advanceLimit()
    #expect(!keys.keep(key, holder: .commandPanel))
    keys.deliver { .commandPanel }
    #expect(sent.count == 0)
  }
}

@MainActor
private final class PasteOfAWord: NSObject {
  private let window: NSWindow

  init(window: NSWindow) { self.window = window }

  @objc func insert() {
    let editor = window.firstResponder as? NSTextView
    editor?.insertText("heron", replacementRange: NSRange(location: NSNotFound, length: 0))
  }
}

@MainActor
private final class Counter {
  var count = 0
}

@MainActor
private final class EarlyKeysFixture {
  let host: NativeBrowserHost
  private(set) var store: BrowserStore
  private(set) var window: NSWindow
  private let menu: NSMenu
  private(set) var page = EarlyKeysPage(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
  /// What became of each key that went down, for the message of a test that fails.
  var wayOfKeys: [String] = []
  private let runtime = EarlyKeysRuntime()
  private let root = FileManager.default.temporaryDirectory.appending(path: "keys-\(UUID())")

  var selected: String? { store.session.selectedPage?.tab.url.absoluteString }

  var pasteItem: NSMenuItem? {
    menu.items.compactMap(\.submenu).flatMap(\.items).first {
      $0.action == #selector(NSText.paste(_:))
    }
  }

  init(tabs: Int = 1) throws {
    var session = BrowserSession.fresh()
    for number in 0..<tabs { _ = session.open(URL(string: "https://tab.example/\(number)")!) }
    let runtime = runtime
    host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime),
      workspace: try BrowserWorkspaceStore(
        file: WorkspaceFile(
          url: root.appending(path: "workspace.json"),
          legacySessionURL: root.appending(path: "session.json")),
        initialSession: session),
      presentation: .hiddenProbe, usesPrimaryWindow: false,
      keyWindow: { runtime.windows.values.first(where: \.isKeyWindow) })
    try host.restore()
    menu = try #require(NSApp.mainMenu)
    store = try #require(host.contexts.values.first).store
    window = try #require(runtime.windows.values.first)
    try #require(window.contentView).addSubview(page)
    #expect(window.makeFirstResponder(page))
    store.earlyKeys.send = { [weak self] in self?.send($0) }
  }

  /// A private window with the keyboard. From now on keys go there.
  func openPrivateWindow() throws {
    host.perform(.newPrivateWindow)
    let owner = try #require(host.privateWindowOwners.first)
    (store, window) = (owner.store, owner.window)
    page = EarlyKeysPage(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    try #require(window.contentView).addSubview(page)
    #expect(window.makeFirstResponder(page))
    store.earlyKeys.send = { [weak self] in self?.send($0) }
    giveKeyboard(to: window)
  }

  func giveKeyboard(to window: NSWindow?) {
    for case let other as EarlyKeysWindow in runtime.windows.values {
      other.hasKeyboard = other === window
    }
  }

  func type(_ text: String) throws {
    for letter in text { try press(String(letter), code: letter == "\r" ? 36 : 0) }
  }

  /// A key the way macOS delivers it to the app, which tells no release while Command is down.
  func press(_ characters: String, _ flags: NSEvent.ModifierFlags = [], code: UInt16 = 0) throws {
    for type in flags.contains(.command) ? [NSEvent.EventType.keyDown] : [.keyDown, .keyUp] {
      send(try key(type, characters, flags, code: code))
    }
  }

  /// Keys that macOS has sent already, to the window that has the keyboard now or to none.
  func keysOnTheirWay(_ text: String, nameThePagesWindow: Bool) throws -> [NSEvent] {
    try text.flatMap { letter in
      try [NSEvent.EventType.keyDown, .keyUp].map {
        try key($0, String(letter), window: nameThePagesWindow ? nil : 0)
      }
    }
  }

  func key(
    _ type: NSEvent.EventType, _ characters: String, _ flags: NSEvent.ModifierFlags = [],
    code: UInt16 = 0, window number: Int? = nil
  ) throws -> NSEvent {
    try #require(
      NSEvent.keyEvent(
        with: type, location: .zero, modifierFlags: flags, timestamp: 0,
        windowNumber: number ?? keyboardWindow.windowNumber, context: nil, characters: characters,
        charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
  }

  static var optionEIsADeadKey: Bool {
    ["com.apple.keylayout.ABC", "com.apple.keylayout.US"].contains(keyboardLayout)
  }

  static var keyboardLayout: String? {
    NSTextInputContext(client: NSTextView()).selectedKeyboardInputSource
  }

  /// A key without text. macOS works that out from the keyboard layout, as for a real key.
  func systemKey(_ code: CGKeyCode, _ flags: CGEventFlags) throws -> NSEvent {
    let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
    key.flags = flags
    // The field without a public name that holds the number of the window.
    key.setIntegerValueField(CGEventField(rawValue: 51)!, value: Int64(keyboardWindow.windowNumber))
    return try #require(NSEvent(cgEvent: key))
  }

  /// The hosts of other tests put their own menu in place of this one.
  func send(_ event: NSEvent) {
    send(event, passToWindow: true)
  }

  func send(_ event: NSEvent, passToWindow: Bool) {
    let other = NSApp.mainMenu
    NSApp.mainMenu = menu
    defer { NSApp.mainMenu = other }
    let (kept, receiver, wasOpen) = (keptKeys, keyboardOwner, store.commandIsOpen)
    let isTaken = host.takesKey(event)
    if !isTaken && passToWindow { event.window?.sendEvent(event) }
    guard event.type == .keyDown else { return }
    let way = !isTaken ? "to \(receiver)" : keptKeys > kept ? "kept" : "taken by the app"
    let closed = wasOpen && !store.commandIsOpen ? ", closed the panel" : ""
    let isEscape = event.keyCode == 53
    let after = isEscape ? ", then the keyboard belongs to \(keyboardOwner)" : ""
    wayOfKeys.append("\(isEscape ? "Escape" : event.characters ?? "") \(way)\(closed)\(after)")
  }

  var whatHappened: String {
    """
    the panel is \(store.commandIsOpen ? "open" : "closed") and holds "\(store.commandQuery)", \
    the keyboard belongs to \(keyboardOwner) and is meant for \(store.keyboardHolder), \
    the window is \(window.isKeyWindow ? "" : "not ")key, \(keptKeys) keys are kept, \
    \(commandFields(in: window.contentView).count) command fields are in the window. \
    Keys: \(wayOfKeys.joined(separator: "; "))
    """
  }

  private var keptKeys: Int {
    (Mirror(reflecting: store.earlyKeys).descendant("keys") as? [NSEvent])?.count ?? -1
  }

  private var keyboardOwner: String {
    guard let editor = window.firstResponder as? NSTextView else {
      return window.firstResponder.map { $0.className } ?? "nobody"
    }
    let fields = commandFields(in: window.contentView)
    let number = fields.firstIndex { $0 === editor.delegate }.map { "command field \($0 + 1)" }
    return "\(number ?? "another field") with \"\(editor.string)\""
  }

  /// Two for a moment, when a panel opens while the last one still fades out.
  private func commandFields(in view: NSView?) -> [NSTextField] {
    guard let view else { return [] }
    let own = (view as? NSTextField).map { [$0] } ?? []
    return own.filter { $0.placeholderString == CommandPanel.searchPrompt }
      + view.subviews.flatMap { commandFields(in: $0) }
  }

  /// The way of a real key, through the application. A window that is not on screen gets the rest here.
  func sendToApplication(_ event: NSEvent) {
    let other = NSApp.mainMenu
    NSApp.mainMenu = menu
    defer { NSApp.mainMenu = other }
    if event.type == .keyUp ? !host.takesKey(event) : !host.routeFullscreenShortcut(event) {
      window.sendEvent(event)
    }
  }

  /// A page that WebKit shows in fullscreen, of a tab that is not in front.
  func showWebKitFullscreen() throws {
    let context = try #require(host.contexts.values.first)
    let tab = try #require(store.session.selectedSpace.tabs.first)
    context.engine.webKitTabs.add(
      WebKitPage(
        tabID: tab.id, profileID: store.session.selectedSpace.profileID, address: tab.url,
        view: FullscreenView(state: .inFullscreen)))
  }

  /// The page in front in the window that WebKit makes for fullscreen, which has the keyboard.
  func showWebKitWindow(limit: Duration = .seconds(600)) throws -> FullscreenView {
    let context = try #require(host.contexts.values.first)
    let tab = try #require(store.session.selectedPage?.tab)
    let view = FullscreenView(state: .inFullscreen)
    let shown = WebKitPage(
      tabID: tab.id, profileID: store.session.selectedSpace.profileID, address: tab.url, view: view)
    shown.longestFullscreenExit = limit
    context.engine.webKitTabs.add(shown)
    try runtime.createWindowID("webkit")
    let own = try #require(runtime.windows["webkit"])
    // Layout can move the WebKit view back to the browser as soon as fullscreen ends.
    // Queued events still name this window, so its recording responder must stay here.
    let content = try #require(own.contentView)
    view.frame = content.bounds
    content.addSubview(view)
    content.addSubview(page)
    #expect(own.makeFirstResponder(page))
    giveKeyboard(to: own)
    return view
  }

  /// WebKit puts the page back before the browser window gets the keyboard.
  func takePageOutOfItsWindow(_ view: FullscreenView) {
    view.move(to: .exitingFullscreen)
    page.removeFromSuperview()
    view.window?.contentView = NSView()
  }

  func closeWebKitWindow() {
    runtime.windows.removeValue(forKey: "webkit")?.close()
  }

  func showOtherWindow() throws -> NSWindow {
    try runtime.createWindowID("other")
    let other = try #require(runtime.windows["other"])
    giveKeyboard(to: other)
    return other
  }

  private var keyboardWindow: NSWindow {
    runtime.windows.values.first(where: \.isKeyWindow) ?? window
  }

  /// Lays the window out while it waits: macOS does not update windows while the screen is off.
  func eventually(_ condition: () -> Bool) async -> Bool {
    await BrowserTestSupport.eventually(within: .seconds(5)) {
      window.contentView?.layoutSubtreeIfNeeded()
      return condition()
    }
  }

  /// The editor of the field with this prompt, once it has the keyboard.
  func field(_ prompt: String) async throws -> NSTextView {
    var editor: NSTextView?
    while editor == nil {
      window.contentView?.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(5))
      editor = window.firstResponder as? NSTextView
      if (editor?.delegate as? NSTextField)?.placeholderString != prompt { editor = nil }
    }
    return try #require(editor)
  }

  func cleanUp() {
    giveKeyboard(to: nil)
    host.detach()
    for window in runtime.windows.values { window.close() }
    try? FileManager.default.removeItem(at: root)
  }
}

private final class EarlyKeysPage: NSView {
  var keys: [String] = []
  override var acceptsFirstResponder: Bool { true }
  override var canBecomeKeyView: Bool { true }
  override func keyDown(with event: NSEvent) { keys.append("down \(event.characters ?? "")") }
  override func keyUp(with event: NSEvent) { keys.append("up \(event.characters ?? "")") }
}

private final class EarlyKeysWindow: FieldTestWindow {
  var losses = 0
  var onLoss: (() throws -> Void)?

  override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
    let accepted = super.makeFirstResponder(responder)
    if accepted, responder is NSTextField, losses > 0 {
      losses -= 1
      _ = super.makeFirstResponder(nil)
      if losses == 0 {
        let action = onLoss
        onLoss = nil
        do { try action?() } catch { Issue.record(error) }
      }
    }
    return accepted
  }

  /// Only one window at a time: the fields of two would take the keyboard from each other for ever.
  var hasKeyboard = true
  override var claimsKeyboard: Bool { hasKeyboard }
  var others: () -> [NSWindow] = { [] }
  /// Takes the keyboard without coming on the screen.
  override func makeKeyAndOrderFront(_ sender: Any?) {
    for case let other as EarlyKeysWindow in others() { other.hasKeyboard = false }
    hasKeyboard = true
  }
}

private final class EarlyKeysRuntime: ARCShaarRuntime, @unchecked Sendable {
  var windows: [String: NSWindow] = [:]

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {}
  override func createWindowID(_ windowID: String) throws {
    MainActor.assumeIsolated {
      let window = EarlyKeysWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720), styleMask: [.titled, .closable],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.others = { [weak self] in self.map { Array($0.windows.values) } ?? [] }
      windows[windowID] = window
    }
  }
  override func createPrivateContextID(
    _ contextID: String, sourceProfileID: String,
    completion: @escaping @MainActor @Sendable (Bool, Error?) -> Void
  ) {
    MainActor.assumeIsolated { completion(true, nil) }
  }
  override func createPrivateWindowID(
    _ windowID: String, contextID: String, tabID: String, url: String
  ) throws {
    try createWindowID(windowID)
  }
  override func window(forPrivateWindowID windowID: String, contextID: String) -> NSWindow? {
    windows[windowID]
  }
  override func hostView(forPrivateWindowID windowID: String, contextID: String) -> NSView? {
    hostView(forWindowID: windowID)
  }
  override func closeWindowID(_ windowID: String) -> Bool { true }
  override func isWindowOpenID(_ windowID: String) -> Bool { windows[windowID] != nil }
  override func window(forID windowID: String) -> NSWindow? { windows[windowID] }
  override func hostView(forWindowID windowID: String) -> NSView? {
    MainActor.assumeIsolated { windows[windowID]?.contentView }
  }
}
