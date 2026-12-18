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

  private var extensionModel: ExtensionManagerModel {
    ExtensionManagerModel.shared(
      runtime: engine.runtime, preferences: store.preferences,
      profileID: store.session.selectedSpace.profileID, globalExtensions: store.sharedExtensions)
  }

  var body: some View {
    HStack(spacing: 6) {
      ForEach(extensionModel.pinnedExtensions) { pinned in
        Button {
          engine.executeExtension(pinned.id)
        } label: {
          ExtensionIcon(image: extensionModel.icons[pinned.id], size: 16)
        }
        .buttonStyle(.plain)
        .modifier(
          ExtensionActionHelp(
            model: extensionModel, item: pinned, tabID: store.session.selectedPage?.tab.id)
        )
        .disabled(store.session.selectedPage == nil)
      }
      Button {
        engine.showExtensionList()
      } label: {
        Image(systemName: "puzzlepiece.extension")
      }
      .help(Self.accessibilityLabel(profileName: store.profileName))
      .accessibilityLabel(Self.accessibilityLabel(profileName: store.profileName))
      .accessibilityLabel(PanelsL10n.format("Extensions for %@", .string(store.profileName)))
    }
    .popover(
      isPresented: Binding(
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
        }
      ),
      arrowEdge: .top
    ) {
      ExtensionManagerPanel(engine: engine, store: store)
    }
    .task(id: store.session.selectedSpace.profileID) { extensionModel.refresh() }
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

/// Manage installed extensions in place: run, turn on or off, pin, inspect, and remove.
struct ExtensionManagerPanel: View {
  static let headingTraits: AccessibilityTraits = .isHeader
  let engine: BrowserEngine
  let store: BrowserStore
  @State private var detailID: String?

  private var model: ExtensionManagerModel {
    ExtensionManagerModel.shared(
      runtime: engine.runtime, preferences: store.preferences,
      profileID: store.session.selectedSpace.profileID, globalExtensions: store.sharedExtensions)
  }

  var body: some View {
    Group {
      if let detail = model.extensions.first(where: { $0.id == detailID }) {
        ExtensionDetails(model: model, item: detail) { detailID = nil }
      } else {
        list
      }
    }
    .frame(width: 320)
    .task { model.refresh() }
  }

  private var list: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 2) {
        Text(PanelsL10n.string("Extensions")).font(.headline)
          .accessibilityAddTraits(Self.headingTraits)
        Text(PanelsL10n.format("%@ profile", .string(store.profileName)))
          .font(.caption).foregroundStyle(.secondary)
      }
      .padding([.horizontal, .top], 16)
      .padding(.bottom, 10)
      Divider()
      ExtensionManagerList(
        model: model, canRun: store.session.selectedPage != nil,
        run: { engine.executeExtension($0) }, showDetails: { detailID = $0 })
      Divider()
      if model.allowsInstalls {
        addButton
      } else {
        ExtensionInstallsUnavailableNote()
          .padding(.horizontal, 16)
          .padding(.vertical, 12)
      }
    }
  }

  private var addButton: some View {
    Button {
      engine.extensionPanel = nil
      store.perform(.open(BrowserExtension.storeCatalogURL))
    } label: {
      Label(PanelsL10n.string("Add Extensions…"), systemImage: "plus")
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
  }
}

/// Takes the place of every Add Extensions control in the Mac App Store build.
struct ExtensionInstallsUnavailableNote: View {
  var body: some View {
    Text(ExtensionInstallNotice.installsUnavailable)
      .font(.caption)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityIdentifier("extensions.installsUnavailable")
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
  /// Set only in Settings, where the user chooses between global and profile-only.
  var scope: ExtensionRowScope?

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
      if let scope {
        ExtensionScopeControl(name: item.name, scope: scope)
      }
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
      forName: NSView.frameDidChangeNotification, object: page, queue: nil
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.syncPageFrame()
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
    let target = preferredResponder(in: pageView) ?? pageView
    window.makeFirstResponder(target)
  }

  private func preferredResponder(in root: NSView) -> NSView? {
    for subview in root.subviews {
      if let nested = preferredResponder(in: subview) { return nested }
    }
    return root.acceptsFirstResponder ? root : nil
  }

  private func applyOpaqueBackground() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }
  }
}
