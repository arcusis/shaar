// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Carbon.HIToolbox

struct ShortcutCatalog {
  static func isEditMenu(identifier: String?, title: String) -> Bool {
    identifier == "Edit" || title == "Edit"
  }

  struct Entry: Identifiable {
    let menu: String
    let title: String
    let key: String
    let modifiers: NSEvent.ModifierFlags
    /// The `BrowserMenuCommand` name for app commands; nil for standard AppKit items.
    var command: String?
    let englishMenu: String?
    let englishTitle: String?

    init(
      menu: String, title: String, key: String, modifiers: NSEvent.ModifierFlags,
      command: String? = nil, englishMenu: String? = nil, englishTitle: String? = nil
    ) {
      self.menu = menu
      self.title = title
      self.key = key
      self.modifiers = modifiers
      self.command = command
      self.englishMenu = englishMenu
      self.englishTitle = englishTitle
    }

    var id: String { "\(menu):\(title):\(key):\(modifiers.rawValue)" }
    var localizedMenu: String { SettingsL10n.string(menu) }
    var localizedTitle: String {
      let productName = ProductIdentity.name
      if title == "About \(productName)" {
        return SettingsL10n.format("About %@", .string(productName))
      }
      if title == "Hide \(productName)" {
        return SettingsL10n.format("Hide %@", .string(productName))
      }
      if title == "Quit \(productName)" {
        return SettingsL10n.format("Quit %@", .string(productName))
      }
      if title == "\(productName) Support" {
        return SettingsL10n.format("%@ Support", .string(productName))
      }
      return SettingsL10n.string(title)
    }

    /// The keys one by one, as Settings draws them. Empty without a shortcut.
    var keycaps: [String] {
      guard !key.isEmpty else { return [] }
      var keys: [String] = []
      if modifiers.contains(.function) { keys.append("fn") }
      if modifiers.contains(.control) { keys.append("⌃") }
      if modifiers.contains(.option) { keys.append("⌥") }
      if modifiers.contains(.shift) || key != key.lowercased() { keys.append("⇧") }
      if modifiers.contains(.command) { keys.append("⌘") }
      switch key.unicodeScalars.first?.value {
      case UInt32(NSLeftArrowFunctionKey): keys.append("←")
      case UInt32(NSRightArrowFunctionKey): keys.append("→")
      case 0x08: keys.append("⌫")
      default: keys.append(key.uppercased())
      }
      return keys
    }

    var displayKeys: String {
      guard !key.isEmpty else { return "—" }
      return keycaps.map { $0 == "fn" ? "fn-" : $0 }.joined()
    }

    /// The names of the keys, because VoiceOver does not know every symbol.
    var spokenKeys: String {
      keycaps.map { key in
        switch key {
        case "fn": "Function"
        case "⌃": "Control"
        case "⌥": "Option"
        case "⇧": "Shift"
        case "⌘": "Command"
        case "←": SettingsL10n.string("Left Arrow")
        case "→": SettingsL10n.string("Right Arrow")
        case "⌫": SettingsL10n.string("Delete")
        default: key
        }
      }.joined(separator: " ")
    }
  }

  let entries: [Entry]

  func matching(_ search: String) -> [Entry] {
    guard !search.isEmpty else { return entries }
    return entries.filter { entry in
      let fields = [
        entry.localizedTitle, entry.localizedMenu, entry.displayKeys,
        entry.title, entry.menu, entry.englishTitle, entry.englishMenu,
      ].compactMap { $0 }
      return fields.contains { $0.localizedStandardContains(search) }
    }
  }

  /// These menu actions intentionally have no shortcut; web pages keep those keys.
  static let unassignedTitles: Set<String> = [
    "About \(ProductIdentity.name)", "Check for Updates…", "Show All", "Bring All to Front",
    "Share Page…", "Paste and Go", "Reopen Last Closed Window", "Restore Previous Session",
    "Export Bookmarks…", "Import from Another Browser…", "\(ProductIdentity.name) Support",
  ]

  static func shortcut(for command: BrowserMenuCommand) -> (
    key: String, modifiers: NSEvent.ModifierFlags
  )? {
    switch command {
    case .newWindow: ("n", .command)
    case .newPrivateWindow: ("n", [.command, .shift])
    case .newMiniWindow: ("n", [.command, .option])
    case .newTab: ("t", .command)
    case .back: ("[", .command)
    case .forward: ("]", .command)
    case .print: ("p", .command)
    // Command-S stays with the sidebar; Control-Command-S saves the page.
    case .savePage: ("s", [.command, .control])
    case .openFile: ("o", .command)
    case .search: ("l", .command)
    case .closeWindow: ("w", [.command, .shift])
    case .find: ("f", .command)
    case .findNext: ("g", .command)
    case .findPrevious: ("g", [.command, .shift])
    case .sidebar: ("s", .command)
    case .reload: ("r", .command)
    case .hardReload: ("r", [.command, .shift])
    case .stopLoading: (".", .command)
    case .zoomIn: ("=", .command)
    case .zoomOut: ("-", .command)
    case .actualSize: ("0", .command)
    case .developerTools: ("i", [.command, .option])
    // The View menu has one Developer Tools item. This chord stays on the key
    // monitor so Option-Shift-Command-I still opens the Chromium dock.
    case .chromiumDeveloperTools: ("i", [.command, .option, .shift])
    case .inspector: ("c", [.command, .option])
    case .inspectorSource: ("o", [.command, .option])
    case .inspectorAgentCopy: ("a", [.command, .option, .shift])
    case .inspectorCopy: ("c", [.command, .option, .shift])
    case .newSpace: ("S", [.command, .shift])
    case .editSpace: ("s", [.command, .option])
    case .addFavorite: ("k", [.command, .option])
    // Command-Control-N avoids Command-Shift-N (Private Window) and Command-Option-N (Mini Window).
    case .createFolder: ("n", [.command, .control])
    case .nextSpace:
      ("]", [.control, .option])
    case .previousSpace:
      ("[", [.control, .option])
    case .nextWindow: ("`", .command)
    case .previousWindow: ("`", [.command, .shift])
    case .fullScreen: ("f", [.command, .control])
    case .splitView: ("=", [.control, .shift])
    case .closeTab: ("w", .command)
    case .reopenClosed: ("t", [.command, .shift])
    case .recentlyClosed: ("y", [.command, .option])
    case .bookmarkPage: ("d", .command)
    // Command-B stays with web editors for bold.
    case .bookmarks: ("b", [.command, .option])
    case .history: ("y", .command)
    case .clearHistory: ("\u{8}", [.command, .shift])
    case .downloads: ("j", [.command, .shift])
    case .extensions: ("e", [.command, .shift])
    case .zoomWindow: ("m", [.command, .control])
    case .bringAllToFront, .checkForUpdates, .sharePage, .reopenClosedWindow,
      .restorePreviousSession, .pasteAndGo, .exportBookmarks, .importFromBrowser:
      nil
    case .help: nil
    case .minimizeWindow: ("m", .command)
    case .settings: (",", .command)
    case .quit: ("q", .command)
    }
  }

  /// Menu glyphs such as ⇧⌘R for a command's shortcut, or nil when it has none.
  static func displayKeys(for command: BrowserMenuCommand?) -> String? {
    guard let command, let shortcut = shortcut(for: command) else { return nil }
    return Entry(menu: "", title: "", key: shortcut.key, modifiers: shortcut.modifiers).displayKeys
  }

  static func standardShortcut(for title: String) -> (
    key: String, modifiers: NSEvent.ModifierFlags
  )? {
    switch title {
    case "Hide \(ProductIdentity.name)": ("h", .command)
    case "Hide Others": ("h", [.command, .option])
    case "Undo": ("z", .command)
    case "Redo": ("Z", .command)
    case "Cut": ("x", .command)
    case "Copy": ("c", .command)
    case "Paste": ("v", .command)
    case "Paste and Match Style": ("V", [.command, .option])
    case "Emoji & Symbols": ("e", .function)
    case "Select All": ("a", .command)
    case "Copy URL": ("c", [.command, .shift])
    default: nil
    }
  }

  /// The catalog of the menu the app installs.
  @MainActor static func installed() -> ShortcutCatalog {
    ShortcutCatalog(menu: NativeBrowserHost.makeMenu(target: NSApplication.shared))
  }

  init(menu: NSMenu) {
    entries = menu.items.compactMap(\.submenu).flatMap { section in
      section.items.compactMap { item in
        guard !item.isSeparatorItem, !item.keyEquivalent.isEmpty || item.representedObject is String
        else { return nil }
        let englishMenu = section.identifier?.rawValue
        let englishTitle = item.identifier?.rawValue
        return Entry(
          menu: section.title, title: item.title, key: item.keyEquivalent,
          modifiers: item.keyEquivalentModifierMask, command: item.representedObject as? String,
          englishMenu: englishMenu?.isEmpty == false ? englishMenu : nil,
          englishTitle: englishTitle?.isEmpty == false ? englishTitle : nil)
      }
    }
  }
}

enum ShaarDevToolsShortcut {
  static func command(for event: NSEvent) -> BrowserMenuCommand? {
    command(forKeyCode: event.keyCode, modifiers: event.modifierFlags)
  }

  static func command(
    forKeyCode keyCode: UInt16, modifiers: NSEvent.ModifierFlags
  ) -> BrowserMenuCommand? {
    if isF12(keyCode: keyCode, modifiers: modifiers) { return .developerTools }
    if isDirectChromiumShortcut(keyCode: keyCode, modifiers: modifiers) {
      return .chromiumDeveloperTools
    }
    return nil
  }

  static func isF12(_ event: NSEvent) -> Bool {
    isF12(keyCode: event.keyCode, modifiers: event.modifierFlags)
  }

  static func isF12(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
    keyCode == 111 && modifiers.intersection([.command, .option, .control, .shift]).isEmpty
  }

  /// Option-Shift-Command-I. ANSI I.
  static func isDirectChromiumShortcut(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
    let flags = modifiers.intersection([.command, .option, .control, .shift])
    return keyCode == 34 && flags == [.command, .option, .shift]
  }

}

enum KeyboardLayoutKey {
  /// Physical ANSI US keyCode -> lowercase ASCII character, used as fallback when
  /// `charactersIgnoringModifiers` is non-ASCII (e.g. Hebrew, Arabic, Russian layouts).
  static let ansiKeyMap: [UInt16: String] = [
    0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x", 8: "c", 9: "v",
    11: "b", 12: "q", 13: "w", 14: "e", 15: "r", 16: "y", 17: "t",
    18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
    26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "o", 32: "u", 33: "[",
    34: "i", 35: "p", 37: "l", 38: "j", 39: "'", 40: "k", 41: ";", 42: "\\",
    43: ",", 44: "/", 45: "n", 46: "m", 47: ".", 50: "`", 51: "\u{8}",
  ]

  static func isASCII(_ text: String) -> Bool {
    !text.isEmpty && text.unicodeScalars.allSatisfy(\.isASCII)
  }

  /// AppKit reports function keys (arrows, F1-F35, Forward Delete) in the Unicode Private Use
  /// Area U+F700...U+F8FF. `UCKeyTranslate` maps those keyCodes to unrelated ASCII control codes
  /// (such as U+007F for Forward Delete), so they must not take the non-Latin ASCII fallback.
  static func isFunctionKey(_ text: String) -> Bool {
    guard text.unicodeScalars.count == 1, let scalar = text.unicodeScalars.first else {
      return false
    }
    return (0xF700...0xF8FF).contains(scalar.value)
  }

  /// AppKit's Delete key (keyCode 51) sends U+007F (`NSDeleteCharacter`), while menu items such as
  /// Clear History use U+0008 (`NSBackspaceCharacter`). Normalize both to U+0008 so shortcut
  /// routing matches AppKit's menu equivalence (#4033).
  static func canonicalKey(_ text: String) -> String {
    text == "\u{7f}" ? "\u{8}" : text
  }

  /// Translates `keyCode` using the current ASCII-capable macOS keyboard layout,
  /// falling back to the ANSI US key map.
  static func asciiCharacter(forKeyCode keyCode: UInt16) -> String? {
    if let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
      let rawData = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
    {
      let layoutData = Unmanaged<CFData>.fromOpaque(rawData).takeUnretainedValue() as Data
      let translated: String? = layoutData.withUnsafeBytes { buffer in
        guard let layout = buffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self)
        else { return nil }
        var deadKeyState: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = UCKeyTranslate(
          layout, keyCode, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
          OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeyState, chars.count, &length, &chars)
        guard status == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: chars, count: length).lowercased()
      }
      if let translated, isASCII(translated) {
        return translated
      }
    }
    return ansiKeyMap[keyCode]
  }

  /// Candidate lowercase keys for matching an NSEvent against ASCII menu key equivalents.
  /// Preserves active Latin layouts (e.g. QWERTZ/Dvorak) while supporting non-Latin layouts
  /// (e.g. Hebrew where `Cmd+C` yields `ב` or `Cmd+W` yields `'` in
  /// `charactersIgnoringModifiers`, and `characters` holds the Command-table ASCII key).
  static func candidateKeys(for event: NSEvent) -> [String] {
    var keys: [String] = []
    let base = canonicalKey((event.charactersIgnoringModifiers ?? "").lowercased())
    if !base.isEmpty { keys.append(base) }
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    if flags.contains(.command),
      let rawTyped = event.characters?.lowercased(),
      isASCII(rawTyped)
    {
      let typed = canonicalKey(rawTyped)
      if !keys.contains(typed) { keys.append(typed) }
    }
    if !isASCII(base), !isFunctionKey(base),
      let rawAscii = asciiCharacter(forKeyCode: event.keyCode)
    {
      let ascii = canonicalKey(rawAscii)
      if !keys.contains(ascii) { keys.append(ascii) }
    }
    return keys
  }
}

/// Bridges AppKit's `pasteAsPlainText:` Edit menu item to Chromium's `pasteAndMatchStyle:`
/// responder action so menu validation and keyboard shortcuts work in web pages while native
/// `NSTextView` fields continue handling `pasteAsPlainText:` directly.
@MainActor
enum PasteAndMatchStyleBridge {
  static let pasteAsPlainTextSelector = NSSelectorFromString("pasteAsPlainText:")
  static let pasteAndMatchStyleSelector = NSSelectorFromString("pasteAndMatchStyle:")

  static func target(inside container: NSView, from firstResponder: NSResponder? = nil)
    -> NSResponder?
  {
    var match: NSResponder?
    var current = firstResponder ?? container.window?.firstResponder
    while let candidate = current {
      if candidate === container {
        return match
      }
      if match == nil, candidate.responds(to: pasteAndMatchStyleSelector) {
        match = candidate
      }
      current = candidate.nextResponder
    }
    return nil
  }

  static func validateTarget(_ target: NSObject, action: Selector, item: NSMenuItem) -> Bool {
    let validationItem: NSMenuItem
    if item.action == action {
      validationItem = item
    } else {
      let proxy = NSMenuItem(title: item.title, action: action, keyEquivalent: item.keyEquivalent)
      proxy.tag = item.tag
      validationItem = proxy
    }
    if let validator = target as? NSMenuItemValidation {
      return validator.validateMenuItem(validationItem)
    }
    if let validator = target as? NSUserInterfaceValidations {
      return validator.validateUserInterfaceItem(validationItem)
    }
    return true
  }

  static func validate(_ menuItem: NSMenuItem, inside container: NSView) -> Bool {
    guard let target = target(inside: container) else { return false }
    return validateTarget(target, action: pasteAndMatchStyleSelector, item: menuItem)
  }

  @discardableResult
  static func perform(inside container: NSView, from sender: Any?) -> Bool {
    guard let target = target(inside: container) else { return false }
    return NSApp.sendAction(pasteAndMatchStyleSelector, to: target, from: sender)
  }
}

@MainActor
enum ShortcutPageRouting {
  /// The menu items whose key equivalent the event matches, enabled or not.
  static func items(matching event: NSEvent, in menu: NSMenu) -> [NSMenuItem] {
    guard event.type == .keyDown else { return [] }
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
      .intersection([.command, .option, .control, .shift])
    // Typing (no command, control or option) always belongs to the focused field. AppKit's
    // Edit > Emoji & Symbols is fn-E; once fn is masked off it would match a plain E keystroke.
    guard !flags.isDisjoint(with: [.command, .control, .option]) else { return [] }
    let baseKey = (event.charactersIgnoringModifiers ?? "").lowercased()
    let typedKey = (event.characters ?? "").lowercased()
    let candidateKeys = KeyboardLayoutKey.candidateKeys(for: event)
    return menu.items.compactMap(\.submenu).flatMap(\.items).filter { item in
      var itemFlags = item.keyEquivalentModifierMask.intersection([
        .command, .option, .control, .shift,
      ])
      if item.keyEquivalent != item.keyEquivalent.lowercased() { itemFlags.insert(.shift) }
      let itemKey = KeyboardLayoutKey.canonicalKey(item.keyEquivalent.lowercased())
      // Punctuation such as ? is produced by Shift-/ on many keyboards. AppKit stores the
      // resulting symbol as the menu key equivalent, while this event's base key is /.
      let shiftedSymbol = flags.contains(.shift) && itemKey != baseKey && itemKey == typedKey
      if shiftedSymbol { itemFlags.insert(.shift) }
      let command = item.representedObject as? String
      let searchAlias =
        command == BrowserMenuCommand.search.rawValue
        && candidateKeys.contains("f") && flags == [.command, .option]
      // Support both Cmd+= and Cmd+Shift+= (Cmd++) for Zoom In.
      let zoomInAlias =
        command == BrowserMenuCommand.zoomIn.rawValue
        && (candidateKeys.contains("=") || typedKey == "+") && flags == [.command, .shift]
      let keyMatches = candidateKeys.contains(itemKey) || shiftedSymbol
      return !itemKey.isEmpty
        && ((keyMatches && itemFlags == flags) || searchAlias || zoomInAlias)
    }
  }

  static func route(
    _ event: NSEvent, menu: NSMenu, responder: NSResponder?,
    hasModalWindow: Bool = NSApp.modalWindow != nil
  ) -> Bool {
    guard !hasModalWindow else { return false }
    for item in items(matching: event, in: menu) {
      // isEnabled dates from AppKit's last look at the menu (for example, while a modal panel
      // such as NSPrintPanel is open, or while a picture-in-picture window has the keyboard and
      // Chromium keeps events from AppKit's menus). Auto-enabled items must therefore consult
      // NSMenuItemValidation or the focused responder chain live instead of trusting a stale
      // item.isEnabled (#3986, #4017, #4034).
      guard let action = item.action else { continue }
      let isDisabledByOwner = item.menu?.autoenablesItems == false && !item.isEnabled
      if let validator = item.target as? NSMenuItemValidation {
        if isDisabledByOwner { continue }
        guard validator.validateMenuItem(item) else { continue }
      } else if item.target != nil {
        guard item.isEnabled else { continue }
      } else if isDisabledByOwner {
        continue
      }
      if let target = item.target {
        return NSApp.sendAction(action, to: target, from: item)
      }
      switch dispatchNilTargetAction(action, responder: responder, from: item) {
      case .handled:
        return true
      case .rejected, .noTarget:
        continue
      }
    }
    return false
  }

  private enum DispatchOutcome {
    case handled
    case rejected
    case noTarget
  }

  private static func dispatchNilTargetAction(
    _ action: Selector, responder: NSResponder?, from sender: Any?
  ) -> DispatchOutcome {
    switch dispatchResponderTarget(action, responder: responder, from: sender) {
    case .handled:
      return .handled
    case .rejected:
      return .rejected
    case .noTarget:
      break
    }

    if action == PasteAndMatchStyleBridge.pasteAsPlainTextSelector {
      switch dispatchResponderTarget(
        PasteAndMatchStyleBridge.pasteAndMatchStyleSelector, responder: responder, from: sender)
      {
      case .handled:
        return .handled
      case .rejected:
        return .rejected
      case .noTarget:
        break
      }
    }

    switch dispatchApplicationTarget(action, from: sender) {
    case .handled:
      return .handled
    case .rejected:
      return .rejected
    case .noTarget:
      break
    }

    if action == PasteAndMatchStyleBridge.pasteAsPlainTextSelector {
      return dispatchApplicationTarget(
        PasteAndMatchStyleBridge.pasteAndMatchStyleSelector, from: sender)
    }
    return .noTarget
  }

  private static func dispatchResponderTarget(
    _ action: Selector, responder: NSResponder?, from sender: Any?
  ) -> DispatchOutcome {
    guard let target = responderTarget(for: action, responder: responder) else {
      return .noTarget
    }
    return validateAndSend(action, to: target, from: sender)
  }

  private static func dispatchApplicationTarget(
    _ action: Selector, from sender: Any?
  ) -> DispatchOutcome {
    guard let target = NSApp.target(forAction: action, to: nil, from: sender) as? NSObject else {
      return .noTarget
    }
    return validateAndSend(action, to: target, from: sender)
  }

  private static func validateAndSend(
    _ action: Selector, to target: NSObject, from sender: Any?
  ) -> DispatchOutcome {
    if let item = sender as? NSMenuItem,
      !PasteAndMatchStyleBridge.validateTarget(target, action: action, item: item)
    {
      return .rejected
    }
    return NSApp.sendAction(action, to: target, from: sender) ? .handled : .rejected
  }

  private static func responderTarget(
    for action: Selector, responder: NSResponder?
  ) -> NSResponder? {
    var current = responder
    while let candidate = current {
      if candidate.responds(to: action) {
        return candidate
      }
      current = candidate.nextResponder
    }
    return nil
  }
}

@MainActor
enum TabNumberShortcutRouting {
  static func number(for event: NSEvent) -> Int? {
    guard event.type == .keyDown,
      event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command
    else { return nil }
    let candidates =
      KeyboardLayoutKey.candidateKeys(for: event)
      + (KeyboardLayoutKey.ansiKeyMap[event.keyCode].map { [$0] } ?? [])
    return candidates.compactMap(Int.init).first { (1...9).contains($0) }
  }

  static func route(_ event: NSEvent, store: BrowserStore) -> Bool {
    guard let number = number(for: event) else { return false }
    return store.selectNumberedPage(number)
  }
}

@MainActor
enum NextTabShortcutRouting {
  static func offset(for event: NSEvent) -> Int? {
    guard event.type == .keyDown else { return nil }
    let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
    if event.keyCode == 124 && modifiers == [.command, .option] {
      return 1
    } else if event.keyCode == 123 && modifiers == [.command, .option] {
      return -1
    } else if event.keyCode == 30 && modifiers == [.command, .shift] {
      return 1
    } else if event.keyCode == 33 && modifiers == [.command, .shift] {
      return -1
    }
    return nil
  }

  static func route(_ event: NSEvent, store: BrowserStore) -> Bool {
    guard let offset = offset(for: event) else { return false }
    return store.selectAdjacentTab(by: offset)
  }
}

/// Control-Tab goes to the last used tab, Control-Shift-Tab to the one used longest ago. The
/// host's shortcut monitor is the only caller, so the key means the same after every launch.
@MainActor
enum ControlTabRouting {
  static func matches(_ event: NSEvent) -> Bool {
    event.type == .keyDown && event.keyCode == 48 && event.modifierFlags.contains(.control)
      && event.modifierFlags.isDisjoint(with: [.command, .option])
  }

  static func route(_ event: NSEvent, store: BrowserStore) -> Bool {
    guard matches(event) else { return false }
    store.tabSwitcher.advance(store: store, reverse: event.modifierFlags.contains(.shift))
    return true
  }
}
