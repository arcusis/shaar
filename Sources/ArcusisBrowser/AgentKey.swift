// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  /// A key as an agent writes it, such as `Enter`, `a` or `Shift+Tab`.
  struct AgentKey: Equatable {
    let name: String
    let modifiers: Set<String>

    /// The numbers by which a page knows the keys that write nothing.
    private static let numbers: [String: Int] = [
      "Backspace": 8, "Tab": 9, "Enter": 13, "Escape": 27, " ": 32, "PageUp": 33, "PageDown": 34,
      "End": 35, "Home": 36, "ArrowLeft": 37, "ArrowUp": 38, "ArrowRight": 39, "ArrowDown": 40,
      "Delete": 46,
    ]
    private static let otherNames = [
      "return": "Enter", "esc": "Escape", "space": " ", "up": "ArrowUp", "down": "ArrowDown",
      "left": "ArrowLeft", "right": "ArrowRight",
    ]
    private static let modifierNames = [
      "alt": "alt", "option": "alt", "control": "control", "ctrl": "control", "shift": "shift",
    ]
    private static let bits = ["alt": 1, "control": 2, "shift": 8]

    init(_ text: String) throws(AgentError) {
      // The last sign can be a plus itself.
      let end = text.dropLast().lastIndex(of: "+").map(text.index(after:)) ?? text.startIndex
      let held = text[..<end].split(separator: "+").map { $0.lowercased() }
      guard let modifiers = Self.modifiers(held) else {
        throw AgentError(.invalidArgument, "Only Shift, Control and Alt can be held down.")
      }
      let key = String(text[end...])
      let word = key.lowercased()
      let known =
        Self.otherNames[word] ?? Self.numbers.keys.first { $0.lowercased() == word }
        ?? (key.unicodeScalars.count == 1 ? key : nil)
      guard let known else {
        throw AgentError(
          .invalidArgument, "Use one character or a name such as Enter or ArrowDown.")
      }
      name = known
      self.modifiers = modifiers
    }

    private static func modifiers(_ words: [String]) -> Set<String>? {
      let known = words.compactMap { modifierNames[$0] }
      return known.count == words.count ? Set(known) : nil
    }

    // MARK: - For the engine

    var press: [String: Any] {
      var event = self.event("keyDown")
      if let text { event["text"] = text }
      return event
    }

    var release: [String: Any] { event("keyUp") }

    /// What it writes. With Control or Alt it is a command.
    private var text: String? {
      guard modifiers.isDisjoint(with: ["control", "alt"]) else { return nil }
      if name == "Enter" { return "\r" }
      guard name == " " || Self.numbers[name] == nil else { return nil }
      return modifiers.contains("shift") ? name.uppercased() : name
    }

    private func event(_ type: String) -> [String: Any] {
      var event: [String: Any] = ["type": type, "key": name == "Enter" ? name : text ?? name]
      event["windowsVirtualKeyCode"] = Self.numbers[name] ?? Self.number(of: name)
      event["code"] = name == " " ? "Space" : Self.numbers[name] == nil ? nil : name
      let bits = modifiers.compactMap { Self.bits[$0] }.reduce(0, +)
      if bits != 0 { event["modifiers"] = bits }
      return event
    }

    /// Letters and digits have the number of their large letter.
    private static func number(of name: String) -> Int? {
      guard let value = name.uppercased().utf8.first, name.utf8.count == 1,
        (48...57).contains(value) || (65...90).contains(value)
      else { return nil }
      return Int(value)
    }
  }
#endif
