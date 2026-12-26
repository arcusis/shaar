// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

struct ExtensionPopupContext: Identifiable, Equatable {
  let id: String
  let profileID: UUID
  let tabID: UUID
  let extensionID: String
  let name: String

  func closeAccessibilityLabel(language: BrowserLanguage = .currentLaunchLanguage) -> String {
    BrowserLocalization.format(
      "Close %@ extension", table: "Panels", language: language, arguments: [.string(name)])
  }
}

enum ExtensionPanelRoute: Identifiable, Equatable {
  case list(profileID: UUID, tabID: UUID?)
  case popup(ExtensionPopupContext)

  var id: String {
    switch self {
    case .list(let profile, let tab): "list-\(profile)-\(tab?.uuidString ?? "empty")"
    case .popup(let popup): popup.id
    }
  }
}

struct ExtensionToolbar: View {
  static func accessibilityLabel(
    profileName: String, language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    BrowserLocalization.format(
      "Extensions for %@", table: "Panels", language: language,
      arguments: [.string(profileName)])
  }

  static let popupTitleTraits: AccessibilityTraits = .isHeader

  @Bindable var engine: BrowserEngine
  let store: BrowserStore
  @State private var shownCount = 0

  private var extensionModel: ExtensionManagerModel {
    ExtensionManagerModel.shared(
      runtime: engine.runtime, preferences: store.preferences,
      profileID: store.session.selectedSpace.profileID, globalExtensions: store.sharedExtensions)
  }

  var body: some View {
    HStack(spacing: 4) {
      PinnedExtensionIcons(
        engine: engine, store: store, model: extensionModel, shownCount: $shownCount)
      Button {
        engine.showExtensionList()
      } label: {
        Image(systemName: "puzzlepiece.extension")
          .frame(
            width: BrowserChromeLayout.toolbarControlHeight,
            height: BrowserChromeLayout.toolbarControlHeight
          )
          .contentShape(Rectangle())
      }
      .help(Self.accessibilityLabel(profileName: store.profileName))
      .accessibilityLabel(Self.accessibilityLabel(profileName: store.profileName))
      .popover(isPresented: listIsPresented, arrowEdge: .top) {
        ExtensionManagerPanel(
          engine: engine, store: store,
          withoutRoom: Set(extensionModel.pinnedExtensions.dropFirst(shownCount).map(\.id))
        ).shellLocalization()
      }
    }
    .task(id: store.session.selectedSpace.profileID) { extensionModel.refresh() }
  }

  private var listIsPresented: Binding<Bool> {
    Binding(
      get: {
        guard engine.presentsNativePanels, case .list = engine.extensionPanel else {
          return false
        }
        return true
      },
      set: { shown in
        if !shown, case .list = engine.extensionPanel {
          engine.extensionPanel = nil
        }
      })
  }
}

/// The pinned extensions that have room, in their order. The others stay in the list that the
/// Extensions button opens. This view also keeps the list of extensions while the toolbar shows it.
private struct PinnedExtensionIcons: View {
  nonisolated private static let iconWidth: CGFloat = 22

  let engine: BrowserEngine
  let store: BrowserStore
  let model: ExtensionManagerModel
  /// How many of the pinned extensions have room now.
  @Binding var shownCount: Int

  var body: some View {
    let pinned = model.pinnedExtensions
    if !pinned.isEmpty {
      GeometryReader { room in
        HStack(spacing: 0) {
          ForEach(pinned.prefix(Self.count(in: room.size.width)), content: icon)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
      }
      .onGeometryChange(for: Int.self) {
        Self.count(in: $0.size.width)
      } action: {
        shownCount = $0
      }
      .frame(maxWidth: Self.iconWidth * CGFloat(pinned.count))
      .frame(height: BrowserChromeLayout.toolbarControlHeight)
    }
  }

  private func icon(for item: ManagedExtension) -> some View {
    Button {
      engine.executeExtension(item.id)
    } label: {
      ExtensionIcon(image: model.icons[item.id], size: 16)
        .frame(width: Self.iconWidth, height: BrowserChromeLayout.toolbarControlHeight)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .modifier(
      ExtensionActionHelp(model: model, item: item, tabID: store.session.selectedPage?.tab.id)
    )
    .disabled(!engine.selectedPageIsChromium)
  }

  /// Half a point more, because SwiftUI may round the width down.
  nonisolated private static func count(in width: CGFloat) -> Int {
    Int((width + 0.5) / iconWidth)
  }
}

/// Docked side panel that hosts an extension's view beside the active page so switching apps
/// (for example to Apple Passwords) never dismisses the extension and Chromium receives native
/// clicks and keyboard input inside the main browser window.
struct ExtensionSideDrawer: View {
  let engine: BrowserEngine
  let context: ExtensionPopupContext

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Text(context.name)
          .font(.headline)
          .lineLimit(1)
          .accessibilityAddTraits(ExtensionToolbar.popupTitleTraits)
        Spacer()
        Button {
          engine.extensionPanel = nil
        } label: {
          Image(systemName: "xmark")
            .font(.system(size: 12, weight: .medium))
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(PanelsL10n.string("Close extension"))
        .accessibilityLabel(context.closeAccessibilityLabel())
      }
      .padding(.horizontal, 12)
      .frame(height: 44)
      Divider()
      ExtensionPopupPage(engine: engine, popupID: context.id)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .background(Color(nsColor: .windowBackgroundColor))
    .clipShape(RoundedRectangle(cornerRadius: BrowserChromeLayout.pageCardRadius))
    .background {
      RoundedRectangle(cornerRadius: BrowserChromeLayout.pageCardRadius)
        .fill(Color(nsColor: .windowBackgroundColor))
        .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
    }
    .overlay(
      RoundedRectangle(cornerRadius: BrowserChromeLayout.pageCardRadius)
        .strokeBorder(.black.opacity(0.07))
        .allowsHitTesting(false)
    )
  }
}

/// The panel of the Extensions button: open, pin, turn on or off, inspect and remove.
struct ExtensionManagerPanel: View {
  static let headingTraits: AccessibilityTraits = .isHeader
  let engine: BrowserEngine
  let store: BrowserStore
  /// Pinned extensions that the toolbar has no room for.
  var withoutRoom: Set<String> = []
  @State private var detailID: String?
  @State private var removing: ManagedExtension?

  private var model: ExtensionManagerModel {
    ExtensionManagerModel.shared(
      runtime: engine.runtime, preferences: store.preferences,
      profileID: store.session.selectedSpace.profileID, globalExtensions: store.sharedExtensions)
  }

  var body: some View {
    let model = model
    Group {
      if let detail = model.extensions.first(where: { $0.id == detailID }) {
        ExtensionDetails(model: model, item: detail) { detailID = nil }
      } else {
        list(model)
      }
    }
    .frame(width: 320)
    .task { model.refresh() }
  }

  private var hasManyProfiles: Bool { (store.sharedExtensions?.profileCount ?? 1) > 1 }

  private func list(_ model: ExtensionManagerModel) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      ExtensionGrid(
        extensions: model.extensions, withoutRoom: withoutRoom, profileName: store.profileName,
        hasManyProfiles: hasManyProfiles, icons: model.icons, canRun: engine.selectedPageIsChromium,
        run: { engine.executeExtension($0.id) }, menu: { menu(for: $0, model) })
      if let problem = model.status ?? store.sharedExtensions?.error {
        Text(problem)
          .font(.caption)
          .foregroundStyle(.red)
          .padding(.horizontal, 14)
          .padding(.bottom, 6)
      }
      Divider()
      HStack {
        footerButton("Add Extensions…") {
          store.perform(.open(BrowserExtension.storeCatalogURL))
        }
        Spacer()
        footerButton("Manage…") { store.onShowExtensionSettings?() }
      }
      .padding(.horizontal, 14)
      .frame(height: 38)
    }
    .confirmationDialog(
      SettingsL10n.format("Remove %@?", .string(removing?.name ?? "")),
      isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
      titleVisibility: .visible, presenting: removing
    ) { item in
      ExtensionDetails(model: model, item: item, back: {}).removalButtons
    } message: { item in
      Text(ExtensionDetails(model: model, item: item, back: {}).removalMessage)
    }
  }

  private func footerButton(_ title: String, action: @escaping () -> Void) -> some View {
    Button(PanelsL10n.string(title)) {
      engine.extensionPanel = nil
      action()
    }
    .buttonStyle(.plain)
  }

  private func menu(
    for item: ManagedExtension, _ model: ExtensionManagerModel
  ) -> [ExtensionMenuItem] {
    let isPinned = model.pinnedIDs.contains(item.id)
    var items: [ExtensionMenuItem] = []
    if item.enabled {
      items.append(
        ExtensionMenuItem(
          title: PanelsL10n.string(isPinned ? "Unpin from toolbar" : "Pin to toolbar")
        ) { model.setPinned(item.id, pinned: !isPinned) })
      items.append(.divider(1))
    }
    if item.mayDisable { items += switches(for: item, model) }
    items.append(ExtensionMenuItem(title: PanelsL10n.string("Details…")) { detailID = item.id })
    if item.mayDisable {
      items.append(
        ExtensionMenuItem(title: PanelsL10n.string("Remove…"), kind: .destructive) {
          removing = item
        })
    }
    return items
  }

  private func switches(
    for item: ManagedExtension, _ model: ExtensionManagerModel
  ) -> [ExtensionMenuItem] {
    let title =
      hasManyProfiles
      ? PanelsL10n.format(
        item.enabled ? "Turn Off in %@" : "Turn On in %@", .string(store.profileName))
      : PanelsL10n.string(item.enabled ? "Turn Off" : "Turn On")
    var items = [
      ExtensionMenuItem(title: title) { model.setEnabled(item.id, enabled: !item.enabled) }
    ]
    if hasManyProfiles, model.isGlobal(item.id), let shared = store.sharedExtensions {
      items.append(
        ExtensionMenuItem(title: PanelsL10n.string("Turn Off in All Profiles")) {
          Task { await shared.turnOffEverywhere(extensionID: item.id) }
        })
    }
    return items + [.divider(2)]
  }
}

struct ExtensionRowActions: Sendable {
  let run: @MainActor @Sendable () -> Void
  let setPinned: @MainActor @Sendable (Bool) -> Void
  let setEnabled: @MainActor @Sendable (Bool) -> Void
  let showDetails: @MainActor @Sendable () -> Void
}

struct ExtensionRow: View {
  let item: ManagedExtension
  let icon: NSImage?
  let pinned: Bool
  let canRun: Bool
  let actions: ExtensionRowActions

  static func toggleAccessibilityLabel(for item: ManagedExtension) -> String {
    item.name
  }

  var body: some View {
    HStack(spacing: 10) {
      Button(action: actions.run) {
        HStack(spacing: 10) {
          ExtensionIcon(image: icon, size: 24)
            .opacity(item.enabled ? 1 : 0.4)
          Text(item.name)
            .lineLimit(1)
            .foregroundStyle(item.enabled ? .primary : .secondary)
          Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(!item.enabled || !canRun)
      .help(
        item.enabled
          ? PanelsL10n.format("Open %@", .string(item.name))
          : PanelsL10n.format("%@ is off", .string(item.name)))
      Button {
        actions.setPinned(!pinned)
      } label: {
        Image(systemName: pinned ? "pin.fill" : "pin")
          .foregroundStyle(pinned ? Color.accentColor : .secondary)
      }
      .buttonStyle(.plain)
      .disabled(!item.enabled)
      .help(PanelsL10n.string(pinned ? "Unpin from toolbar" : "Pin to toolbar"))
      .accessibilityLabel(
        pinned
          ? PanelsL10n.format("Unpin %@", .string(item.name))
          : PanelsL10n.format("Pin %@", .string(item.name)))
      Toggle(
        "", isOn: Binding(get: { item.enabled }, set: { actions.setEnabled($0) })
      )
      .toggleStyle(.switch)
      .controlSize(.mini)
      .labelsHidden()
      .disabled(!item.mayDisable)
      .accessibilityLabel(Self.toggleAccessibilityLabel(for: item))
      Button(action: actions.showDetails) {
        Image(systemName: "info.circle").foregroundStyle(.secondary)
      }
      .buttonStyle(.plain)
      .help(PanelsL10n.string("Details"))
      .accessibilityLabel(PanelsL10n.format("Details for %@", .string(item.name)))
    }
    .hoverRowBackground()
  }
}

/// The padded, rounded hover highlight shared by rows in Shaar's popovers.
struct HoverRowBackground: ViewModifier {
  @State private var isHovered = false

  func body(content: Content) -> some View {
    content
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
      .background(
        Color.primary.opacity(isHovered ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 8)
      )
      .onHover { isHovered = $0 }
  }
}

extension View {
  func hoverRowBackground() -> some View { modifier(HoverRowBackground()) }
}

struct ExtensionIcon: View {
  let image: NSImage?
  let size: CGFloat

  var body: some View {
    Group {
      if let image {
        Image(nsImage: image).resizable().interpolation(.high)
      } else {
        Image(systemName: "puzzlepiece.extension.fill").resizable().scaledToFit()
          .foregroundStyle(.secondary)
      }
    }
    .frame(width: size, height: size)
  }
}

struct ExtensionPopupPage: NSViewRepresentable {
  let engine: BrowserEngine
  let popupID: String

  func makeNSView(context: Context) -> ExtensionPopupContainerView {
    ExtensionPopupContainerView()
  }

  func updateNSView(_ container: ExtensionPopupContainerView, context: Context) {
    container.attach(engine.runtime.view(forExtensionPopupID: popupID))
  }

  static func dismantleNSView(_ view: ExtensionPopupContainerView, coordinator: ()) {
    view.attach(nil)
  }
}

final class ExtensionPopupContainerView: NSView {
  private weak var pageView: NSView?
  private var frameObserver: NSObjectProtocol?
  private var isSyncingFrame = false

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    applyOpaqueBackground()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  isolated deinit {
    if let frameObserver {
      NotificationCenter.default.removeObserver(frameObserver)
    }
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    // Match ChromiumPageContainerView: SwiftUI's NSHostingView probes performKeyEquivalent
    // for plain typing keys whenever any control registers .keyboardShortcut(...). Only
    // forward modifier shortcuts (Cmd/Ctrl/Opt) or Escape to prevent double-typing.
    let modifiers = event.modifierFlags.intersection([.command, .control, .option])
    if event.type == .keyDown, modifiers.isEmpty, event.keyCode != 53 {
      return false
    }
    return super.performKeyEquivalent(with: event)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    applyOpaqueBackground()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    syncPageFrame()
    focusPageIfNeeded()
  }

  func attach(_ page: NSView?) {
    applyOpaqueBackground()
    guard let page else {
      clearFrameObserver()
      for child in subviews { child.removeFromSuperview() }
      pageView = nil
      return
    }
    let isNewPage = page.superview !== self || pageView !== page
    if page.superview !== self {
      clearFrameObserver()
      for child in subviews { child.removeFromSuperview() }
      page.removeFromSuperview()
      page.translatesAutoresizingMaskIntoConstraints = true
      page.autoresizingMask = [.width, .height]
      addSubview(page)
    }
    pageView = page
    page.isHidden = false
    installFrameObserver(for: page)
    syncPageFrame()
    if isNewPage {
      focusPageIfNeeded()
    }
  }

  override func layout() {
    super.layout()
    syncPageFrame()
  }

  private func installFrameObserver(for page: NSView) {
    clearFrameObserver()
    page.postsFrameChangedNotifications = true
    frameObserver = NotificationCenter.default.addObserver(
      forName: NSView.frameDidChangeNotification, object: page, queue: .main
    ) { [weak self] _ in
      if Thread.isMainThread {
        MainActor.assumeIsolated {
          self?.syncPageFrame()
        }
      } else {
        DispatchQueue.main.async { [weak self] in
          self?.syncPageFrame()
        }
      }
    }
  }

  private func clearFrameObserver() {
    if let frameObserver {
      NotificationCenter.default.removeObserver(frameObserver)
      self.frameObserver = nil
    }
  }

  private func syncPageFrame() {
    guard !isSyncingFrame, let pageView, pageView.superview === self else { return }
    guard bounds.width > 0, bounds.height > 0, pageView.frame != bounds else { return }
    isSyncingFrame = true
    pageView.frame = bounds
    isSyncingFrame = false
  }

  private func focusPageIfNeeded() {
    guard let window, let pageView, pageView.superview === self else { return }
    if let firstResponder = window.firstResponder as? NSView,
      firstResponder === pageView || firstResponder.isDescendant(of: pageView)
    {
      return
    }
    window.makeFirstResponder(pageView.keyView ?? pageView)
  }

  private func applyOpaqueBackground() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }
  }
}

extension ExtensionPopupContainerView: NSMenuItemValidation {
  @objc func pasteAsPlainText(_ sender: Any?) {
    PasteAndMatchStyleBridge.perform(inside: self, from: sender)
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    if menuItem.action == PasteAndMatchStyleBridge.pasteAsPlainTextSelector {
      return PasteAndMatchStyleBridge.validate(menuItem, inside: self)
    }
    return menuItem.isEnabled
  }
}
