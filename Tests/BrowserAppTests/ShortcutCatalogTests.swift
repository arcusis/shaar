// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Testing

@testable import ArcusisBrowser

@Test func clearHistoryShortcutDisplaysTheDeleteKey() {
  #expect(ShortcutCatalog.displayKeys(for: .clearHistory) == "⇧⌘⌫")
}

@Test @MainActor func shortcutCatalogContainsEveryMenuKeyEquivalent() {
  let menu = NativeBrowserHost.makeMenu(target: NSApplication.shared)
  let expected = menu.items.compactMap(\.submenu).flatMap { section in
    section.items.filter { !$0.keyEquivalent.isEmpty || $0.representedObject is String }.map {
      "\(section.title):\($0.title)"
    }
  }
  let actual = ShortcutCatalog(menu: menu).entries.map { "\($0.menu):\($0.title)" }
  #expect(actual == expected)
}

@MainActor private final class ShortcutTestTarget: NSObject {
  var invoked: [String] = []
  @objc func invoke(_ sender: NSMenuItem?) {
    invoked.append(sender?.title ?? "")
  }
}

@Test @MainActor func disabledMenuShortcutDoesNotInvokeItsAction() {
  _ = NSApplication.shared
  let target = ShortcutTestTarget()
  let menu = NSMenu()
  let group = NSMenuItem()
  let section = NSMenu(title: "File")
  let item = NSMenuItem(
    title: "Unavailable", action: #selector(ShortcutTestTarget.invoke(_:)), keyEquivalent: "u")
  item.target = target
  item.representedObject = "unavailable"
  item.isEnabled = false
  section.addItem(item)
  group.submenu = section
  menu.addItem(group)
  let event = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: .command,
    timestamp: 0, windowNumber: 0, context: nil, characters: "u", charactersIgnoringModifiers: "u",
    isARepeat: false, keyCode: 32)!

  #expect(!ShortcutPageRouting.route(event, menu: menu, responder: NSView()))
  #expect(target.invoked.isEmpty)
}

@MainActor private final class ValidatingShortcutTarget: NSObject, NSMenuItemValidation {
  var isAvailable = true
  var invocations = 0
  @objc func invoke(_ sender: NSMenuItem?) { invocations += 1 }
  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { isAvailable }
}

/// AppKit refreshes isEnabled only when it looks at the menu, so the state can be out of date.
@Test @MainActor func shortcutsFollowTheirTargetAndNotAnOldMenuState() {
  _ = NSApplication.shared
  let target = ValidatingShortcutTarget()
  let section = NSMenu(title: "View")
  let item = section.addItem(
    withTitle: "Reload", action: #selector(ValidatingShortcutTarget.invoke(_:)), keyEquivalent: "r")
  item.target = target
  let menu = NSMenu()
  menu.addItem(NSMenuItem())
  menu.items[0].submenu = section
  let event = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: .command,
    timestamp: 0, windowNumber: 0, context: nil, characters: "r", charactersIgnoringModifiers: "r",
    isARepeat: false, keyCode: 15)!

  item.isEnabled = false
  #expect(ShortcutPageRouting.route(event, menu: menu, responder: nil))
  #expect(target.invocations == 1)

  item.isEnabled = true
  target.isAvailable = false
  #expect(!ShortcutPageRouting.route(event, menu: menu, responder: nil))
  #expect(target.invocations == 1)
}

private final class ShortcutFocusableView: NSView {
  override var acceptsFirstResponder: Bool { true }
}

@MainActor private final class ShortcutEditablePageView: NSView {
  var invokedActions: [String] = []
  nonisolated let supportsPasteAsPlainText: Bool

  init(supportsPasteAsPlainText: Bool = false) {
    self.supportsPasteAsPlainText = supportsPasteAsPlainText
    super.init(frame: .zero)
  }

  required init?(coder: NSCoder) { nil }

  override var acceptsFirstResponder: Bool { true }

  override func responds(to aSelector: Selector!) -> Bool {
    if aSelector == NSSelectorFromString("pasteAsPlainText:") {
      return supportsPasteAsPlainText
    }
    return super.responds(to: aSelector)
  }

  @objc func undo(_ sender: Any?) { invokedActions.append("undo:") }
  @objc func redo(_ sender: Any?) { invokedActions.append("redo:") }
  @objc func cut(_ sender: Any?) { invokedActions.append("cut:") }
  @objc func copy(_ sender: Any?) { invokedActions.append("copy:") }
  @objc func paste(_ sender: Any?) { invokedActions.append("paste:") }
  @objc override func selectAll(_ sender: Any?) { invokedActions.append("selectAll:") }
  @objc func pasteAsPlainText(_ sender: Any?) { invokedActions.append("pasteAsPlainText:") }
  @objc func pasteAndMatchStyle(_ sender: Any?) { invokedActions.append("pasteAndMatchStyle:") }
}

@Test @MainActor func pageResponderRoutesMenuEquivalentAndStandardEditActions() {
  _ = NSApplication.shared
  let target = ShortcutTestTarget()
  let menu = NSMenu()
  let group = NSMenuItem()
  let section = NSMenu(title: "File")
  let item = NSMenuItem(
    title: "Test", action: #selector(ShortcutTestTarget.invoke(_:)), keyEquivalent: "t")
  item.target = target
  item.representedObject = "test"
  section.addItem(item)
  group.submenu = section
  menu.addItem(group)
  let container = ChromiumPageContainerView()
  let page = ShortcutEditablePageView()
  container.attach(page)
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
    styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = container
  #expect(window.makeFirstResponder(page))
  #expect(window.firstResponder === page)
  let event = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: .command,
    timestamp: 0, windowNumber: 0, context: nil, characters: "t", charactersIgnoringModifiers: "t",
    isARepeat: false, keyCode: 17)!
  #expect(ShortcutPageRouting.route(event, menu: menu, responder: window.firstResponder))
  #expect(target.invoked == ["Test"])
  let editGroup = NSMenuItem()
  let edit = NSMenu(title: "Edit")
  edit.addItem(withTitle: "Copy", action: NSSelectorFromString("copy:"), keyEquivalent: "c")
  editGroup.submenu = edit
  menu.addItem(editGroup)
  let copy = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: .command,
    timestamp: 0, windowNumber: 0, context: nil, characters: "c", charactersIgnoringModifiers: "c",
    isARepeat: false, keyCode: 8)!
  #expect(ShortcutPageRouting.route(copy, menu: menu, responder: window.firstResponder))
  #expect(page.invokedActions == ["copy:"])
  #expect(ShortcutPageRouting.route(event, menu: menu, responder: NSView()))
}

@Test @MainActor func shiftedQuestionMarkRoutesHelpWithPageFocus() {
  _ = NSApplication.shared
  let target = ShortcutTestTarget()
  let menu = NSMenu()
  let group = NSMenuItem()
  let help = NSMenu(title: "Help")
  let item = NSMenuItem(
    title: "Help", action: #selector(ShortcutTestTarget.invoke(_:)), keyEquivalent: "?")
  item.keyEquivalentModifierMask = .command
  item.target = target
  item.representedObject = BrowserMenuCommand.help.rawValue
  help.addItem(item)
  group.submenu = help
  menu.addItem(group)
  let event = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
    timestamp: 0, windowNumber: 0, context: nil, characters: "?",
    charactersIgnoringModifiers: "/", isARepeat: false, keyCode: 44)!
  let container = ChromiumPageContainerView()
  let page = ShortcutFocusableView()
  container.attach(page)
  #expect(ShortcutPageRouting.route(event, menu: menu, responder: page))
  #expect(target.invoked == ["Help"])
  target.invoked.removeAll()
  let unshifted = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: .command,
    timestamp: 0, windowNumber: 0, context: nil, characters: "/",
    charactersIgnoringModifiers: "/", isARepeat: false, keyCode: 44)!
  #expect(!ShortcutPageRouting.route(unshifted, menu: menu, responder: page))
  #expect(target.invoked.isEmpty)
}

@Test @MainActor func typingWithoutCommandControlOrOptionIsNeverRoutedToMenus() {
  _ = NSApplication.shared
  let target = ShortcutTestTarget()
  let menu = NSMenu()
  let group = NSMenuItem()
  let section = NSMenu(title: "Edit")
  let emoji = NSMenuItem(
    title: "Emoji & Symbols", action: #selector(ShortcutTestTarget.invoke(_:)), keyEquivalent: "e")
  emoji.keyEquivalentModifierMask = .function
  emoji.target = target
  section.addItem(emoji)
  group.submenu = section
  menu.addItem(group)
  let field = NSTextField()
  let plain = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [],
    timestamp: 0, windowNumber: 0, context: nil, characters: "e", charactersIgnoringModifiers: "e",
    isARepeat: false, keyCode: 14)!
  #expect(!ShortcutPageRouting.route(plain, menu: menu, responder: field))
  #expect(target.invoked.isEmpty)
  let withFunction = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: .function,
    timestamp: 0, windowNumber: 0, context: nil, characters: "e", charactersIgnoringModifiers: "e",
    isARepeat: false, keyCode: 14)!
  #expect(!ShortcutPageRouting.route(withFunction, menu: menu, responder: field))
  #expect(target.invoked.isEmpty)
}

@Test @MainActor func everyAssignedMenuShortcutWorksWithPageFocus() {
  _ = NSApplication.shared
  let target = ShortcutTestTarget()
  let source = NativeBrowserHost.makeMenu(target: NSApplication.shared)
  let menu = shortcutTestMenu(copying: source, target: target)
  let container = ChromiumPageContainerView()
  let page = ShortcutFocusableView()
  container.attach(page)
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
    styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = container
  #expect(window.makeFirstResponder(page))
  #expect(window.firstResponder === page)

  let shortcuts = menu.items.compactMap(\.submenu).flatMap { section in
    section.items.filter { !$0.keyEquivalent.isEmpty }
  }
  #expect(!shortcuts.isEmpty)
  var routed: [String] = []
  for item in shortcuts {
    let event = shortcutEvent(for: item)
    if item.keyEquivalentModifierMask.contains(.function) || item.title == "Emoji & Symbols" {
      #expect(!ShortcutPageRouting.route(event, menu: menu, responder: window.firstResponder))
      #expect(target.invoked.isEmpty)
      continue
    }
    let handled = ShortcutPageRouting.route(event, menu: menu, responder: window.firstResponder)
    #expect(handled, "Page focus did not route \(item.title)")
    #expect(target.invoked == [item.title])
    routed.append(item.title)
    target.invoked.removeAll()
  }
  #expect(
    routed.count
      == shortcuts.filter {
        !$0.keyEquivalentModifierMask.contains(.function) && $0.title != "Emoji & Symbols"
      }.count)
}

@Test @MainActor func everyAssignedMenuShortcutWorksWithSidebarFocus() {
  _ = NSApplication.shared
  let target = ShortcutTestTarget()
  let menu = shortcutTestMenu(
    copying: NativeBrowserHost.makeMenu(target: NSApplication.shared), target: target)
  let sidebar = ShortcutFocusableView()
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
    styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = sidebar
  #expect(window.makeFirstResponder(sidebar))
  #expect(window.firstResponder === sidebar)
  let shortcuts = menu.items.compactMap(\.submenu).flatMap { section in
    section.items.filter { !$0.keyEquivalent.isEmpty }
  }
  #expect(!shortcuts.isEmpty)
  for item in shortcuts {
    let event = shortcutEvent(for: item)
    if item.keyEquivalentModifierMask.contains(.function) || item.title == "Emoji & Symbols" {
      #expect(!ShortcutPageRouting.route(event, menu: menu, responder: window.firstResponder))
      #expect(target.invoked.isEmpty)
      continue
    }
    #expect(ShortcutPageRouting.route(event, menu: menu, responder: window.firstResponder))
    #expect(target.invoked == [item.title])
    target.invoked.removeAll()
  }
}

@MainActor private func shortcutTestMenu(copying source: NSMenu, target: ShortcutTestTarget)
  -> NSMenu
{
  let menu = NativeBrowserMenu()
  for sourceGroup in source.items {
    guard let sourceSection = sourceGroup.submenu else { continue }
    let group = NSMenuItem()
    let section = NSMenu(title: sourceSection.title)
    section.identifier = sourceSection.identifier
    for sourceItem in sourceSection.items {
      if sourceItem.isSeparatorItem {
        section.addItem(.separator())
        continue
      }
      let item = NSMenuItem(
        title: sourceItem.title, action: #selector(ShortcutTestTarget.invoke(_:)),
        keyEquivalent: sourceItem.keyEquivalent)
      item.identifier = sourceItem.identifier
      item.target = target
      item.representedObject = sourceItem.representedObject
      item.keyEquivalentModifierMask = sourceItem.keyEquivalentModifierMask
      section.addItem(item)
    }
    group.submenu = section
    menu.addItem(group)
  }
  return menu
}

private func shortcutEvent(for item: NSMenuItem) -> NSEvent {
  let key = item.keyEquivalent
  var modifiers = item.keyEquivalentModifierMask
  if key != key.lowercased() { modifiers.insert(.shift) }
  // macOS sends U+007F (NSDeleteCharacter) with keyCode 51 for the Delete key even though menu
  // items declare U+0008 (NSBackspaceCharacter).
  let isDeleteKey = key == "\u{8}"
  let characters = isDeleteKey ? "\u{7f}" : (modifiers.contains(.shift) ? key.uppercased() : key)
  let charactersIgnoringModifiers = isDeleteKey ? "\u{7f}" : key.lowercased()
  let keyCode: UInt16 =
    switch key.lowercased() {
    case "a": 0
    case "b": 11
    case "c": 8
    case "d": 2
    case "e": 14
    case "f": 3
    case "g": 5
    case "h": 4
    case "i": 34
    case "j": 38
    case "k": 40
    case "l": 37
    case "m": 46
    case "n": 45
    case "q": 12
    case "r": 15
    case "s": 1
    case "t": 17
    case "v": 9
    case "w": 13
    case "x": 7
    case "y": 16
    case "z": 6
    case ",": 43
    case "?": 44
    case "=": 24
    case "\u{8}": 51
    case "←": 123
    case "→": 124
    default: 0
    }
  return NSEvent.keyEvent(
    with: .keyDown, location: .zero,
    modifierFlags: modifiers,
    timestamp: 0, windowNumber: 0, context: nil,
    characters: characters, charactersIgnoringModifiers: charactersIgnoringModifiers,
    isARepeat: false, keyCode: keyCode)!
}

@Test @MainActor func normalNewWindowUsesCommandNAndPreservesOtherWindowShortcuts() {
  let entries = ShortcutCatalog.installed().entries
  #expect(
    entries.contains { $0.command == "newWindow" && $0.key == "n" && $0.modifiers == .command })
  #expect(LauncherCommands.catalog.contains { $0.id == "newWindow" })
  #expect(LauncherCommands.catalog.contains { $0.id == "newPrivateWindow" })
  #expect(LauncherCommands.catalog.contains { $0.id == "newMiniWindow" })
  // The native File menu owns Command-N, keeping Chromium from opening an untracked window.
  let event = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: .command,
    timestamp: 0, windowNumber: 0, context: nil, characters: "n", charactersIgnoringModifiers: "n",
    isARepeat: false, keyCode: 45)!
  let target = NewWindowMenuTarget()
  let menu = NativeBrowserHost.makeMenu(target: target)
  #expect(menu.performKeyEquivalent(with: event))
  #expect(target.invoked == ["newWindow"])
  for modifiers: NSEvent.ModifierFlags in [[.command, .shift], [.command, .option]] {
    let retained = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: modifiers,
      timestamp: 0, windowNumber: 0, context: nil, characters: "n",
      charactersIgnoringModifiers: "n",
      isARepeat: false, keyCode: 45)!
    #expect(menu.performKeyEquivalent(with: retained))
  }
  #expect(target.invoked == ["newWindow", "newPrivateWindow", "newMiniWindow"])
}

@MainActor private final class NewWindowMenuTarget: NSObject {
  var invoked: [String] = []
  @objc func menuAction(_ sender: NSMenuItem) {
    invoked.append(sender.representedObject as? String ?? sender.title)
  }
}

@Test @MainActor func standardEditShortcutsDispatchToFocusedPageResponder() {
  _ = NSApplication.shared
  let menu = NativeBrowserHost.makeMenu(target: NSApplication.shared)
  let container = ChromiumPageContainerView()
  let page = ShortcutEditablePageView()
  container.attach(page)
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
    styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = container
  #expect(window.makeFirstResponder(page))

  let chords: [(String, NSEvent.ModifierFlags, UInt16, String)] = [
    ("z", .command, 6, "undo:"),
    ("Z", [.command, .shift], 6, "redo:"),
    ("x", .command, 7, "cut:"),
    ("c", .command, 8, "copy:"),
    ("v", .command, 9, "paste:"),
    ("a", .command, 0, "selectAll:"),
    ("V", [.command, .option, .shift], 9, "pasteAndMatchStyle:"),
  ]
  for (key, modifiers, keyCode, expectedAction) in chords {
    page.invokedActions.removeAll()
    let event = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: modifiers,
      timestamp: 0, windowNumber: 0, context: nil,
      characters: key, charactersIgnoringModifiers: key.lowercased(),
      isARepeat: false, keyCode: keyCode)!
    #expect(
      ShortcutPageRouting.route(event, menu: menu, responder: window.firstResponder),
      "Failed to dispatch \(expectedAction)")
    #expect(page.invokedActions == [expectedAction])
  }
}

@Test @MainActor func hebrewKeyboardLayoutShortcutsRouteEditAndBrowserCommands() {
  _ = NSApplication.shared
  let target = NewWindowMenuTarget()
  let menu = NativeBrowserHost.makeMenu(target: target)
  let container = ChromiumPageContainerView()
  let page = ShortcutEditablePageView()
  container.attach(page)
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
    styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = container
  #expect(window.makeFirstResponder(page))

  // Hebrew Edit shortcuts (charactersIgnoringModifiers is Hebrew, keyCode is ANSI).
  let hebrewEditChords: [(String, String, NSEvent.ModifierFlags, UInt16, String)] = [
    ("ב", "ב", .command, 8, "copy:"),
    ("ה", "ה", .command, 9, "paste:"),
    ("ס", "ס", .command, 7, "cut:"),
    ("ש", "ש", .command, 0, "selectAll:"),
    ("ז", "ז", .command, 6, "undo:"),
    ("ז", "ז", [.command, .shift], 6, "redo:"),
  ]
  for (chars, base, modifiers, keyCode, expectedAction) in hebrewEditChords {
    page.invokedActions.removeAll()
    let event = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: modifiers,
      timestamp: 0, windowNumber: 0, context: nil,
      characters: chars, charactersIgnoringModifiers: base,
      isARepeat: false, keyCode: keyCode)!
    #expect(
      ShortcutPageRouting.route(event, menu: menu, responder: window.firstResponder),
      "Hebrew shortcut failed for \(expectedAction)")
    #expect(page.invokedActions == [expectedAction])
  }

  // Hebrew browser commands including Cmd+W (where base is ASCII apostrophe "'", characters is "w").
  let hebrewBrowserChords: [(String, String, NSEvent.ModifierFlags, UInt16, String)] = [
    ("א", "א", .command, 17, "newTab"),
    ("w", "'", .command, 13, "closeTab"),
    ("ך", "ך", .command, 37, "search"),
    ("ר", "ר", .command, 15, "reload"),
    ("כ", "כ", .command, 3, "find"),
    ("ן", "ן", [.command, .option], 34, "developerTools"),
  ]
  for (chars, base, modifiers, keyCode, expectedCommand) in hebrewBrowserChords {
    target.invoked.removeAll()
    let event = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: modifiers,
      timestamp: 0, windowNumber: 0, context: nil,
      characters: chars, charactersIgnoringModifiers: base,
      isARepeat: false, keyCode: keyCode)!
    #expect(
      ShortcutPageRouting.route(event, menu: menu, responder: window.firstResponder),
      "Hebrew browser shortcut failed for \(expectedCommand)")
    #expect(target.invoked == [expectedCommand])
  }

  // Hebrew Cmd+Shift+N in NativeBrowserMenu.performKeyEquivalent.
  target.invoked.removeAll()
  let hebrewPrivateWindow = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
    timestamp: 0, windowNumber: 0, context: nil,
    characters: "מ", charactersIgnoringModifiers: "מ",
    isARepeat: false, keyCode: 45)!
  #expect(menu.performKeyEquivalent(with: hebrewPrivateWindow))
  #expect(target.invoked == ["newPrivateWindow"])
}

@Test @MainActor func zoomInAcceptsBothCommandEqualsAndCommandShiftEquals() {
  _ = NSApplication.shared
  let target = NewWindowMenuTarget()
  let menu = NativeBrowserHost.makeMenu(target: target)
  let plainEquals = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: .command,
    timestamp: 0, windowNumber: 0, context: nil,
    characters: "=", charactersIgnoringModifiers: "=",
    isARepeat: false, keyCode: 24)!
  #expect(ShortcutPageRouting.route(plainEquals, menu: menu, responder: NSView()))
  #expect(target.invoked == ["zoomIn"])

  target.invoked.removeAll()
  let shiftedPlus = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
    timestamp: 0, windowNumber: 0, context: nil,
    characters: "+", charactersIgnoringModifiers: "=",
    isARepeat: false, keyCode: 24)!
  #expect(ShortcutPageRouting.route(shiftedPlus, menu: menu, responder: NSView()))
  #expect(target.invoked == ["zoomIn"])
}

@Test @MainActor func stopLoadingShortcutRoutesCommandPeriod() {
  _ = NSApplication.shared
  let target = NewWindowMenuTarget()
  let menu = NativeBrowserHost.makeMenu(target: target)
  let stopEvent = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: .command,
    timestamp: 0, windowNumber: 0, context: nil,
    characters: ".", charactersIgnoringModifiers: ".",
    isARepeat: false, keyCode: 47)!
  #expect(ShortcutPageRouting.route(stopEvent, menu: menu, responder: NSView()))
  #expect(target.invoked == ["stopLoading"])
}

@Test @MainActor func extensionPopupContainerBlocksPlainTypingPerformKeyEquivalent() {
  final class RecordingChildView: NSView {
    var receivedKeyEquivalents: [UInt16] = []
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      receivedKeyEquivalents.append(event.keyCode)
      return true
    }
  }
  let container = ExtensionPopupContainerView(frame: NSRect(x: 0, y: 0, width: 320, height: 480))
  let child = RecordingChildView(frame: container.bounds)
  container.attach(child)
  let plainKey = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [],
    timestamp: 0, windowNumber: 0, context: nil,
    characters: "a", charactersIgnoringModifiers: "a",
    isARepeat: false, keyCode: 0)!
  #expect(!container.performKeyEquivalent(with: plainKey))
  #expect(child.receivedKeyEquivalents.isEmpty)

  let commandKey = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: .command,
    timestamp: 0, windowNumber: 0, context: nil,
    characters: "c", charactersIgnoringModifiers: "c",
    isARepeat: false, keyCode: 8)!
  #expect(container.performKeyEquivalent(with: commandKey))
  #expect(child.receivedKeyEquivalents == [8])
}

@Test @MainActor func hebrewCommandShiftCRoutesToCopyURL() {
  @MainActor final class CopyURLMenuTarget: NSObject {
    var invoked: [String] = []
    @objc func copyCurrentURL(_ sender: NSMenuItem) {
      invoked.append(sender.identifier?.rawValue ?? sender.title)
    }
  }

  _ = NSApplication.shared
  let target = CopyURLMenuTarget()
  let menu = NativeBrowserHost.makeMenu(target: target)
  let container = ChromiumPageContainerView()
  let page = ShortcutEditablePageView()
  container.attach(page)
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
    styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = container
  #expect(window.makeFirstResponder(page))

  let event = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
    timestamp: 0, windowNumber: 0, context: nil,
    characters: "ב", charactersIgnoringModifiers: "ב",
    isARepeat: false, keyCode: 8)!
  #expect(ShortcutPageRouting.route(event, menu: menu, responder: window.firstResponder))
  #expect(target.invoked == ["Copy URL"])
  #expect(page.invokedActions.isEmpty)
}

@Test @MainActor func shiftCommandDeleteRoutesClearHistoryWithPageFocus() {
  _ = NSApplication.shared
  let target = NewWindowMenuTarget()
  let menu = NativeBrowserHost.makeMenu(target: target)
  let container = ChromiumPageContainerView()
  let page = ShortcutFocusableView()
  container.attach(page)
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
    styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = container
  #expect(window.makeFirstResponder(page))

  // macOS Delete (keyCode 51) sends U+007F while Clear History declares U+0008 (#4033).
  let deleteChord = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
    timestamp: 0, windowNumber: 0, context: nil,
    characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}",
    isARepeat: false, keyCode: 51)!
  #expect(ShortcutPageRouting.route(deleteChord, menu: menu, responder: window.firstResponder))
  #expect(target.invoked == ["clearHistory"])

  // Command-Delete without Shift and plain Delete stay with the web page.
  target.invoked.removeAll()
  let commandDelete = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: .command,
    timestamp: 0, windowNumber: 0, context: nil,
    characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}",
    isARepeat: false, keyCode: 51)!
  #expect(!ShortcutPageRouting.route(commandDelete, menu: menu, responder: window.firstResponder))
  #expect(target.invoked.isEmpty)

  let plainDelete = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [],
    timestamp: 0, windowNumber: 0, context: nil,
    characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}",
    isARepeat: false, keyCode: 51)!
  #expect(!ShortcutPageRouting.route(plainDelete, menu: menu, responder: window.firstResponder))
  #expect(target.invoked.isEmpty)

  // Forward Delete (keyCode 117, NSDeleteFunctionKey) is distinct from Delete.
  let forwardDelete = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [.command, .shift, .function],
    timestamp: 0, windowNumber: 0, context: nil,
    characters: "\u{f728}", charactersIgnoringModifiers: "\u{f728}",
    isARepeat: false, keyCode: 117)!
  #expect(!ShortcutPageRouting.route(forwardDelete, menu: menu, responder: window.firstResponder))
  #expect(target.invoked.isEmpty)
}

@Test @MainActor func deleteMenuEquivalentMatchesBackspaceEvent() {
  _ = NSApplication.shared
  let target = ShortcutTestTarget()
  let section = NSMenu(title: "History")
  let item = NSMenuItem(
    title: "Clear", action: #selector(ShortcutTestTarget.invoke(_:)), keyEquivalent: "\u{7f}")
  item.keyEquivalentModifierMask = [.command, .shift]
  item.target = target
  section.addItem(item)
  let menu = NSMenu()
  menu.addItem(NSMenuItem())
  menu.items[0].submenu = section

  let backspaceEvent = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
    timestamp: 0, windowNumber: 0, context: nil,
    characters: "\u{8}", charactersIgnoringModifiers: "\u{8}",
    isARepeat: false, keyCode: 51)!
  #expect(ShortcutPageRouting.route(backspaceEvent, menu: menu, responder: NSView()))
  #expect(target.invoked == ["Clear"])
}

@MainActor private final class ValidatingChromiumPageView: NSView, NSUserInterfaceValidations {
  var canPaste = true
  var validatedActions: [String] = []
  var invokedActions: [String] = []
  override var acceptsFirstResponder: Bool { true }

  func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    guard let action = item.action else { return false }
    let name = NSStringFromSelector(action)
    validatedActions.append(name)
    if action == NSSelectorFromString("pasteAndMatchStyle:") {
      return canPaste
    }
    return false
  }

  @objc func pasteAndMatchStyle(_ sender: Any?) {
    invokedActions.append("pasteAndMatchStyle:")
  }
}

@MainActor private func pasteAndMatchStyleMenuItem(in menu: NSMenu) -> NSMenuItem? {
  menu.items.compactMap(\.submenu).flatMap(\.items).first {
    $0.identifier?.rawValue == "Paste and Match Style"
  }
}

@Test @MainActor func pasteAndMatchStyleMenuValidatesAndDispatchesThroughChromiumPageContainer() {
  _ = NSApplication.shared
  let menu = NativeBrowserHost.makeMenu(target: NSApplication.shared)
  let item = pasteAndMatchStyleMenuItem(in: menu)!
  let container = ChromiumPageContainerView()
  let page = ValidatingChromiumPageView()
  container.attach(page)
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
    styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = container
  #expect(window.makeFirstResponder(page))

  #expect(container.responds(to: NSSelectorFromString("pasteAsPlainText:")))
  #expect(container.validateMenuItem(item))
  #expect(page.validatedActions == ["pasteAndMatchStyle:"])

  container.pasteAsPlainText(item)
  #expect(page.invokedActions == ["pasteAndMatchStyle:"])

  page.canPaste = false
  #expect(!container.validateMenuItem(item))

  page.canPaste = true
  #expect(window.makeFirstResponder(window))
  #expect(!container.validateMenuItem(item))
}

@Test @MainActor func pasteAndMatchStyleRoutesAfterMenuUpdateDisablesItemAndOnHebrewLayout() {
  _ = NSApplication.shared
  let menu = NativeBrowserHost.makeMenu(target: NSApplication.shared)
  let item = pasteAndMatchStyleMenuItem(in: menu)!
  let container = ChromiumPageContainerView()
  let page = ValidatingChromiumPageView()
  container.attach(page)
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
    styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = container
  #expect(window.makeFirstResponder(page))

  // Simulate an earlier NSMenu.update() that disabled the item while focus was elsewhere.
  item.isEnabled = false

  let usEvent = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [.command, .option, .shift],
    timestamp: 0, windowNumber: 0, context: nil,
    characters: "◊", charactersIgnoringModifiers: "V",
    isARepeat: false, keyCode: 9)!
  #expect(ShortcutPageRouting.route(usEvent, menu: menu, responder: window.firstResponder))
  #expect(page.invokedActions == ["pasteAndMatchStyle:"])

  page.invokedActions.removeAll()
  item.isEnabled = false
  let hebrewEvent = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [.command, .option, .shift],
    timestamp: 0, windowNumber: 0, context: nil,
    characters: "ה", charactersIgnoringModifiers: "ה",
    isARepeat: false, keyCode: 9)!
  #expect(ShortcutPageRouting.route(hebrewEvent, menu: menu, responder: window.firstResponder))
  #expect(page.invokedActions == ["pasteAndMatchStyle:"])

  page.invokedActions.removeAll()
  page.canPaste = false
  #expect(!ShortcutPageRouting.route(usEvent, menu: menu, responder: window.firstResponder))
  #expect(page.invokedActions.isEmpty)
}

@Test @MainActor func extensionPopupContainerBridgesPasteAndMatchStyle() {
  _ = NSApplication.shared
  let menu = NativeBrowserHost.makeMenu(target: NSApplication.shared)
  let item = pasteAndMatchStyleMenuItem(in: menu)!
  let container = ExtensionPopupContainerView(frame: NSRect(x: 0, y: 0, width: 320, height: 480))
  let page = ValidatingChromiumPageView(frame: container.bounds)
  container.attach(page)
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 320, height: 480),
    styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = container
  #expect(window.makeFirstResponder(page))

  #expect(container.responds(to: NSSelectorFromString("pasteAsPlainText:")))
  #expect(container.validateMenuItem(item))
  container.pasteAsPlainText(item)
  #expect(page.invokedActions == ["pasteAndMatchStyle:"])

  page.canPaste = false
  #expect(!container.validateMenuItem(item))
}

@Test @MainActor func nativeTextResponderStillReceivesPasteAsPlainTextDirectly() {
  _ = NSApplication.shared
  let menu = NativeBrowserHost.makeMenu(target: NSApplication.shared)
  let item = pasteAndMatchStyleMenuItem(in: menu)!
  let field = ShortcutEditablePageView(supportsPasteAsPlainText: true)
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
    styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = field
  #expect(window.makeFirstResponder(field))

  item.isEnabled = false
  let event = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [.command, .option, .shift],
    timestamp: 0, windowNumber: 0, context: nil,
    characters: "◊", charactersIgnoringModifiers: "V",
    isARepeat: false, keyCode: 9)!
  #expect(ShortcutPageRouting.route(event, menu: menu, responder: window.firstResponder))
  #expect(field.invokedActions == ["pasteAsPlainText:"])
}

@MainActor
private final class BackgroundPasteApplicationDelegate: NSObject,
  NSApplicationDelegate, NSMenuItemValidation
{
  let target: ChromiumPageContainerView

  init(target: ChromiumPageContainerView) {
    self.target = target
  }

  @objc func pasteAsPlainText(_ sender: Any?) {
    target.pasteAsPlainText(sender)
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    target.validateMenuItem(menuItem)
  }
}

@MainActor private final class RejectingPlainTextPasteView: NSView, NSMenuItemValidation {
  var validatedActions: [String] = []
  var invokedActions: [String] = []
  override var acceptsFirstResponder: Bool { true }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    guard let action = menuItem.action else { return false }
    validatedActions.append(NSStringFromSelector(action))
    return action == PasteAndMatchStyleBridge.pasteAndMatchStyleSelector
  }

  @objc func pasteAsPlainText(_ sender: Any?) {
    invokedActions.append("pasteAsPlainText:")
  }

  @objc func pasteAndMatchStyle(_ sender: Any?) {
    invokedActions.append("pasteAndMatchStyle:")
  }
}

@Test @MainActor func documentPiPPasteTargetsPiPResponderInsteadOfBackgroundWindow() {
  _ = NSApplication.shared
  let menu = NativeBrowserHost.makeMenu(target: NSApplication.shared)
  let item = pasteAndMatchStyleMenuItem(in: menu)!

  let pipPage = ValidatingChromiumPageView()
  let pipWindow = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
    styleMask: [.titled], backing: .buffered, defer: false)
  pipWindow.isReleasedWhenClosed = false
  pipWindow.contentView = pipPage
  #expect(pipWindow.makeFirstResponder(pipPage))

  let mainContainer = ChromiumPageContainerView()
  let mainPage = ValidatingChromiumPageView()
  mainContainer.attach(mainPage)
  let mainWindow = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
    styleMask: [.titled], backing: .buffered, defer: false)
  mainWindow.isReleasedWhenClosed = false
  mainWindow.contentView = mainContainer
  #expect(mainWindow.makeFirstResponder(mainPage))

  // Expose the background window's pasteAsPlainText: handler through NSApp.target(forAction:)
  // deterministically without ordering windows on screen during unit tests.
  let previousDelegate = NSApp.delegate
  let appDelegate = BackgroundPasteApplicationDelegate(target: mainContainer)
  NSApp.delegate = appDelegate
  defer { NSApp.delegate = previousDelegate }
  #expect(
    (NSApp.target(
      forAction: PasteAndMatchStyleBridge.pasteAsPlainTextSelector, to: nil, from: item)
      as? NSObject) === appDelegate)

  item.isEnabled = false
  let event = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [.command, .option, .shift],
    timestamp: 0, windowNumber: 0, context: nil,
    characters: "◊", charactersIgnoringModifiers: "V",
    isARepeat: false, keyCode: 9)!
  #expect(ShortcutPageRouting.route(event, menu: menu, responder: pipWindow.firstResponder))
  #expect(pipPage.invokedActions == ["pasteAndMatchStyle:"])
  #expect(mainPage.invokedActions.isEmpty)
  #expect(mainPage.validatedActions.isEmpty)

  pipPage.invokedActions.removeAll()
  pipPage.canPaste = false
  #expect(!ShortcutPageRouting.route(event, menu: menu, responder: pipWindow.firstResponder))
  #expect(pipPage.invokedActions.isEmpty)
  #expect(mainPage.invokedActions.isEmpty)
  #expect(mainPage.validatedActions.isEmpty)
}

@Test @MainActor func rejectedPasteAsPlainTextDoesNotFallThrough() {
  _ = NSApplication.shared
  let menu = NativeBrowserHost.makeMenu(target: NSApplication.shared)
  let item = pasteAndMatchStyleMenuItem(in: menu)!

  let responderView = RejectingPlainTextPasteView()
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
    styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = responderView
  #expect(window.makeFirstResponder(responderView))

  let mainContainer = ChromiumPageContainerView()
  let mainPage = ValidatingChromiumPageView()
  mainContainer.attach(mainPage)
  let mainWindow = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
    styleMask: [.titled], backing: .buffered, defer: false)
  mainWindow.isReleasedWhenClosed = false
  mainWindow.contentView = mainContainer
  #expect(mainWindow.makeFirstResponder(mainPage))

  let previousDelegate = NSApp.delegate
  let appDelegate = BackgroundPasteApplicationDelegate(target: mainContainer)
  NSApp.delegate = appDelegate
  defer { NSApp.delegate = previousDelegate }
  #expect(
    (NSApp.target(
      forAction: PasteAndMatchStyleBridge.pasteAsPlainTextSelector, to: nil, from: item)
      as? NSObject) === appDelegate)

  item.isEnabled = false
  let event = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [.command, .option, .shift],
    timestamp: 0, windowNumber: 0, context: nil,
    characters: "◊", charactersIgnoringModifiers: "V",
    isARepeat: false, keyCode: 9)!
  #expect(!ShortcutPageRouting.route(event, menu: menu, responder: window.firstResponder))
  #expect(responderView.validatedActions == ["pasteAsPlainText:"])
  #expect(responderView.invokedActions.isEmpty)
  #expect(mainPage.validatedActions.isEmpty)
  #expect(mainPage.invokedActions.isEmpty)
}

@Test @MainActor func disabledWebPagePasteValidatesOnce() {
  _ = NSApplication.shared
  let menu = NativeBrowserHost.makeMenu(target: NSApplication.shared)
  let item = pasteAndMatchStyleMenuItem(in: menu)!
  let container = ChromiumPageContainerView()
  let page = ValidatingChromiumPageView()
  page.canPaste = false
  container.attach(page)
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
    styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = container
  #expect(window.makeFirstResponder(page))

  item.isEnabled = false
  let event = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [.command, .option, .shift],
    timestamp: 0, windowNumber: 0, context: nil,
    characters: "◊", charactersIgnoringModifiers: "V",
    isARepeat: false, keyCode: 9)!
  #expect(!ShortcutPageRouting.route(event, menu: menu, responder: window.firstResponder))
  #expect(page.validatedActions == ["pasteAndMatchStyle:"])
  #expect(page.invokedActions.isEmpty)
}

@Test @MainActor func staleDisabledQuitMenuItemRoutesAfterModalPanelCloses() {
  @MainActor final class ValidatingMenuTarget: NSObject, NSMenuItemValidation {
    var allowQuit = true
    var invoked: [String] = []

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
      guard let raw = item.representedObject as? String, raw == BrowserMenuCommand.quit.rawValue
      else { return true }
      return allowQuit
    }

    @objc func menuAction(_ sender: NSMenuItem) {
      invoked.append(sender.representedObject as? String ?? sender.title)
    }
  }

  _ = NSApplication.shared
  let target = ValidatingMenuTarget()
  let menu = NativeBrowserHost.makeMenu(target: target)
  let appSection = menu.items.first?.submenu
  let quitItem = appSection?.items.first {
    ($0.representedObject as? String) == BrowserMenuCommand.quit.rawValue
  }
  #expect(appSection?.autoenablesItems == true)
  #expect(quitItem != nil)

  // AppKit disables menu items while NSPrintPanel is modal and can leave isEnabled false
  // after the panel closes until the next NSMenu.update().
  quitItem?.isEnabled = false

  let commandQ = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: .command,
    timestamp: 0, windowNumber: 0, context: nil,
    characters: "q", charactersIgnoringModifiers: "q",
    isARepeat: false, keyCode: 12)!

  #expect(
    ShortcutPageRouting.route(commandQ, menu: menu, responder: NSView(), hasModalWindow: false))
  #expect(target.invoked == [BrowserMenuCommand.quit.rawValue])

  target.invoked.removeAll()
  target.allowQuit = false
  #expect(
    !ShortcutPageRouting.route(commandQ, menu: menu, responder: NSView(), hasModalWindow: false))
  #expect(target.invoked.isEmpty)

  target.allowQuit = true
  appSection?.autoenablesItems = false
  quitItem?.isEnabled = false
  #expect(
    !ShortcutPageRouting.route(commandQ, menu: menu, responder: NSView(), hasModalWindow: false))
  #expect(target.invoked.isEmpty)
}

@Test @MainActor func shortcutRoutingYieldsWhileModalWindowIsOpen() {
  @MainActor final class QuitTarget: NSObject, NSMenuItemValidation {
    var invoked: [String] = []
    func validateMenuItem(_ item: NSMenuItem) -> Bool { true }
    @objc func menuAction(_ sender: NSMenuItem) {
      invoked.append(sender.representedObject as? String ?? sender.title)
    }
  }

  _ = NSApplication.shared
  let target = QuitTarget()
  let menu = NativeBrowserHost.makeMenu(target: target)
  let commandQ = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: .command,
    timestamp: 0, windowNumber: 0, context: nil,
    characters: "q", charactersIgnoringModifiers: "q",
    isARepeat: false, keyCode: 12)!

  #expect(
    !ShortcutPageRouting.route(commandQ, menu: menu, responder: NSView(), hasModalWindow: true))
  #expect(target.invoked.isEmpty)
}

@Test @MainActor func staleDisabledStandardEditItemRoutesWhenAutoenabled() {
  _ = NSApplication.shared
  let menu = NativeBrowserHost.makeMenu(target: NSApplication.shared)
  let editSection = menu.items.compactMap(\.submenu).first { $0.identifier?.rawValue == "Edit" }
  let pasteItem = editSection?.items.first { $0.identifier?.rawValue == "Paste" }
  #expect(editSection?.autoenablesItems == true)
  #expect(pasteItem?.target == nil)
  pasteItem?.isEnabled = false

  let page = ShortcutEditablePageView()
  let commandV = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: .command,
    timestamp: 0, windowNumber: 0, context: nil,
    characters: "v", charactersIgnoringModifiers: "v",
    isARepeat: false, keyCode: 9)!

  #expect(ShortcutPageRouting.route(commandV, menu: menu, responder: page, hasModalWindow: false))
  #expect(page.invokedActions == ["paste:"])
}
