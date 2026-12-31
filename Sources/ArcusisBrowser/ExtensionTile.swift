// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI

/// An extension in the panel. A click or Return opens it; a right click, Control-Return or
/// VoiceOver opens its menu. A click on an extension that is off opens the menu too, because that
/// has the way to turn it on.
struct ExtensionTile: View {
  let item: ManagedExtension
  let icon: NSImage?
  let isFocused: Bool
  let canRun: Bool
  let open: () -> Void
  let menu: () -> [ExtensionMenuItem]
  @State private var isHovered = false
  @State private var anchor = MenuAnchor()

  var body: some View {
    VStack(spacing: 5) {
      ExtensionIcon(image: icon, size: 32)
        .opacity(item.enabled ? 1 : 0.4)
      Text(item.name)
        .font(.system(size: 10.5))
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .foregroundStyle(item.enabled ? .primary : .secondary)
        .frame(height: 26, alignment: .top)
    }
    .padding(.top, 6)
    .frame(maxWidth: .infinity)
    .background(
      Color.primary.opacity(isHovered || isFocused ? 0.08 : 0),
      in: RoundedRectangle(cornerRadius: 8)
    )
    .overlay {
      if isFocused {
        RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2)
      }
    }
    .contentShape(Rectangle())
    .background(MenuAnchorView(anchor: anchor))
    .help(help)
    .onHover { isHovered = $0 }
    .onTapGesture(perform: activate)
    .contextMenu { ExtensionMenuButtons(items: menu()) }
    .focusable()
    .focusEffectDisabled()
    .onKeyPress(keys: [.return, .space], phases: .down) { press in
      if press.modifiers.contains(.control) { showMenu() } else { activate() }
      return .handled
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(item.name)
    .accessibilityValue(item.enabled ? "" : PanelsL10n.string("Off"))
    .accessibilityAddTraits(.isButton)
    .accessibilityAction(.default, activate)
    .accessibilityActions {
      ExtensionMenuButtons(items: menu().filter { $0.kind != .divider })
    }
  }

  private var help: String {
    item.enabled
      ? PanelsL10n.format("Open %@", .string(item.name))
      : PanelsL10n.format("%@ is off", .string(item.name))
  }

  private func activate() {
    if item.enabled { open() } else { showMenu() }
  }

  private func showMenu() {
    guard let view = anchor.view else { return }
    ExtensionNativeMenu.make(menu()).popUp(
      positioning: nil, at: NSPoint(x: 8, y: view.isFlipped ? view.bounds.maxY : 0), in: view)
  }
}

private struct ExtensionMenuButtons: View {
  let items: [ExtensionMenuItem]

  var body: some View {
    ForEach(items) { item in
      switch item.kind {
      case .divider: Divider()
      case .normal: Button(item.title, action: item.action)
      case .destructive: Button(item.title, role: .destructive, action: item.action)
      }
    }
  }
}

/// The same menu for the keyboard, which SwiftUI cannot open.
enum ExtensionNativeMenu {
  @MainActor static func make(_ items: [ExtensionMenuItem]) -> NSMenu {
    let menu = NSMenu()
    MenuDirection.apply(to: menu)
    menu.items = items.map { item in
      item.kind == .divider ? .separator() : ExtensionNativeMenuItem(item)
    }
    return menu
  }
}

private final class ExtensionNativeMenuItem: NSMenuItem {
  private let perform: @MainActor () -> Void

  init(_ item: ExtensionMenuItem) {
    perform = item.action
    super.init(title: item.title, action: #selector(run), keyEquivalent: "")
    target = self
  }

  @available(*, unavailable)
  required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  @MainActor @objc private func run() { perform() }
}

@MainActor private final class MenuAnchor {
  weak var view: NSView?
}

private struct MenuAnchorView: NSViewRepresentable {
  let anchor: MenuAnchor

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    anchor.view = view
    return view
  }

  func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
}
