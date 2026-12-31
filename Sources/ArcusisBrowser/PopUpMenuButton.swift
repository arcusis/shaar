// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI

/// An AppKit pull-down `NSPopUpButton` with no disclosure arrow.
///
/// SwiftUI default `Menu` with `.menuIndicator(.hidden)` renders without an `NSPopUpButton` on
/// macOS 27, which drops the button and its open items from the external accessibility tree.
/// `.menuStyle(.borderlessButton)` uses an `NSPopUpButton`, but shrinks icon-only labels to the
/// glyph bounds and strips custom label styling. Wrapping `NSPopUpButton` directly keeps native
/// visuals, full-bounds hit testing, and reliable VoiceOver / Voice Control access.
struct PopUpMenuButton: NSViewRepresentable {
  enum Style {
    case push(symbol: String, minimumHeight: CGFloat = 21)
    case borderlessCaption(title: String, symbol: String, color: NSColor)
  }

  enum Item {
    case action(title: String, isOn: Bool = false, perform: @MainActor () -> Void)
    case submenu(title: String, items: [Item])
    case separator
  }

  let style: Style
  let spokenName: String
  let help: String
  let identifier: String?
  let items: @MainActor () -> [Item]

  func makeCoordinator() -> Coordinator { Coordinator(items: items) }

  func makeNSView(context: Context) -> SizedPopUpButton {
    let button = SizedPopUpButton(frame: .zero, pullsDown: true)
    let menu = NSMenu()
    menu.delegate = context.coordinator
    button.menu = menu
    apply(to: button, coordinator: context.coordinator)
    return button
  }

  func updateNSView(_ button: SizedPopUpButton, context: Context) {
    context.coordinator.items = items
    apply(to: button, coordinator: context.coordinator)
  }

  private func apply(to button: SizedPopUpButton, coordinator: Coordinator) {
    let titleItem = makeTitleItem()
    switch style {
    case .push(_, let minimumHeight):
      button.minimumHeight = minimumHeight
      button.isBordered = true
      button.bezelStyle = .push
      if let cell = button.cell as? NSPopUpButtonCell {
        cell.arrowPosition = .noArrow
        cell.imagePosition = .imageOnly
      }
    case .borderlessCaption:
      button.minimumHeight = nil
      button.isBordered = false
      if let cell = button.cell as? NSPopUpButtonCell {
        cell.arrowPosition = .noArrow
        cell.imagePosition = .imageLeading
      }
    }
    coordinator.titleItem = titleItem
    if let menu = button.menu {
      coordinator.sync(menu)
    }
    button.toolTip = help
    button.setAccessibilityLabel(spokenName)
    button.setAccessibilityTitle(spokenName)
    button.setAccessibilityIdentifier(identifier)
    button.cell?.setAccessibilityLabel(spokenName)
    button.cell?.setAccessibilityTitle(spokenName)
    button.cell?.setAccessibilityIdentifier(identifier)
    button.invalidateIntrinsicContentSize()
  }

  private func makeTitleItem() -> NSMenuItem {
    let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    switch style {
    case .push(let symbol, _):
      item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: spokenName)
    case .borderlessCaption(let title, let symbol, let color):
      let font = NSFont.systemFont(ofSize: 10, weight: .semibold)
      item.attributedTitle = NSAttributedString(
        string: title, attributes: [.font: font, .foregroundColor: color])
      let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        .applying(.init(paletteColors: [color]))
      item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(config)
    }
    return item
  }

  final class SizedPopUpButton: NSPopUpButton {
    var minimumHeight: CGFloat?

    override var intrinsicContentSize: NSSize {
      var size = super.intrinsicContentSize
      if let minimumHeight { size.height = max(size.height, minimumHeight) }
      return size
    }
  }

  private final class MenuActionBox: NSObject {
    let perform: @MainActor () -> Void

    init(_ perform: @escaping @MainActor () -> Void) {
      self.perform = perform
    }
  }

  @MainActor final class Coordinator: NSObject, NSMenuDelegate {
    var items: @MainActor () -> [Item]
    var titleItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private(set) var isMenuOpen = false
    private var needsRebuildAfterClose = false

    init(items: @escaping @MainActor () -> [Item]) {
      self.items = items
    }

    func sync(_ menu: NSMenu) {
      if isMenuOpen {
        needsRebuildAfterClose = true
        return
      }
      rebuild(menu)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
      guard !isMenuOpen else { return }
      rebuild(menu)
    }

    func menuWillOpen(_ menu: NSMenu) {
      isMenuOpen = true
    }

    func menuDidClose(_ menu: NSMenu) {
      isMenuOpen = false
      guard needsRebuildAfterClose else { return }
      DispatchQueue.main.async { [weak self, weak menu] in
        MainActor.assumeIsolated {
          guard let self, let menu, !self.isMenuOpen, self.needsRebuildAfterClose else { return }
          self.needsRebuildAfterClose = false
          self.rebuild(menu)
        }
      }
    }

    func rebuild(_ menu: NSMenu) {
      menu.removeAllItems()
      menu.addItem(titleItem)
      append(items(), to: menu)
    }

    private func append(_ entries: [Item], to menu: NSMenu) {
      for entry in entries {
        switch entry {
        case .separator:
          menu.addItem(.separator())
        case .action(let title, let isOn, let perform):
          let item = NSMenuItem(title: title, action: #selector(invoke(_:)), keyEquivalent: "")
          item.target = self
          item.representedObject = MenuActionBox(perform)
          item.state = isOn ? .on : .off
          menu.addItem(item)
        case .submenu(let title, let children):
          let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
          let sub = NSMenu(title: title)
          append(children, to: sub)
          item.submenu = sub
          menu.addItem(item)
        }
      }
    }

    @objc private func invoke(_ sender: NSMenuItem) {
      (sender.representedObject as? MenuActionBox)?.perform()
    }
  }
}
