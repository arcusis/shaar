// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SecurityInterface
import SwiftUI

/// The toolbar button that opens the site control center for the selected page.
struct SiteControlsButton: View {
  @Bindable var engine: BrowserEngine
  let store: BrowserStore
  @State private var opened: Opened?
  /// In the window, from its upper left corner.
  @State private var frame = CGRect.zero

  /// What one click opens. The room comes with the model: macOS makes the popover before a state
  /// that nothing else reads has its new value.
  private struct Opened: Identifiable {
    let model: SiteControlsModel
    let maxHeight: CGFloat
    var id: UUID { model.id }
  }

  private var extensionModel: ExtensionManagerModel {
    ExtensionManagerModel.shared(
      runtime: engine.runtime, preferences: store.preferences,
      profileID: store.session.selectedSpace.profileID, globalExtensions: store.sharedExtensions)
  }

  var body: some View {
    Button(action: open) {
      Image(systemName: "slider.horizontal.3")
        .frame(width: 28, height: 28)
        .contentShape(Rectangle())
    }
    .help(ShellL10n.string("Show site controls for this page"))
    .accessibilityLabel(ShellL10n.string("Show site controls for this page"))
    .disabled(store.session.selectedPage == nil)
    .onGeometryChange(for: CGRect.self) {
      $0.frame(in: .global)
    } action: {
      frame = $0
    }
    .popover(item: engine.presentsNativePanels ? $opened : .constant(nil), arrowEdge: .top) {
      opened in
      SiteControlsPanel(
        model: opened.model, extensions: extensionModel, profileName: store.profileName,
        actions: SiteControlsPanelActions(
          runExtension: { id in
            self.opened = nil
            engine.executeExtension(id)
          },
          addExtensions: {
            self.opened = nil
            store.perform(.open(BrowserExtension.storeCatalogURL))
          },
          showCertificate: { showCertificate(opened.model) },
          showDeveloperTools: {
            self.opened = nil
            _ = engine.openChromiumDeveloperTools(for: opened.model.target)
          },
          close: { self.opened = nil },
          inspectElement: {
            self.opened = nil
            engine.toggleInspector(for: opened.model.target)
          }),
        maxHeight: opened.maxHeight
      )
      .shellLocalization()
    }
    .closesSiteControls(of: store, isOpen: opened != nil) { opened = nil }
  }

  private func open() {
    guard store.sheet == nil, let target = engine.siteControlTarget else { return }
    engine.extensionPanel = nil
    store.dismissCommand()
    opened = Opened(
      model: SiteControlsModel(target: target, backend: engine), maxHeight: roomOnScreen)
  }

  private var roomOnScreen: CGFloat {
    guard let window = engine.runtime.window(forID: engine.windowID),
      let content = window.contentView, let screen = window.screen
    else { return .infinity }
    let button = NSRect(
      x: frame.minX, y: content.bounds.height - frame.maxY, width: frame.width,
      height: frame.height)
    return SiteControlsPanel.room(
      beside: window.convertToScreen(button), on: screen.visibleFrame)
  }

  private func showCertificate(_ model: SiteControlsModel) {
    Task {
      guard let chain = await model.certificateChain(),
        engine.siteControlTarget == model.target,
        let window = engine.runtime.window(forID: engine.windowID)
      else { return }
      self.opened = nil
      SiteCertificateViewer.present(chain, in: window)
    }
  }
}

enum SiteCertificateViewer {
  /// Shows the macOS certificate viewer as a sheet on the browser window, leaf first.
  @MainActor static func present(_ chain: [SecCertificate], in window: NSWindow) {
    SFCertificatePanel.shared().beginSheet(
      for: window, modalDelegate: nil, didEnd: nil, contextInfo: nil, certificates: chain,
      showGroup: true)
  }
}

struct SiteControlsPanelActions {
  let runExtension: (String) -> Void
  let addExtensions: () -> Void
  let showCertificate: () -> Void
  let showDeveloperTools: () -> Void
  let close: () -> Void
  var inspectElement: () -> Void = {}
}

private struct SiteControlsRefreshesOnAppearKey: EnvironmentKey {
  static let defaultValue = true
}

extension EnvironmentValues {
  /// Snapshots set this to false so rendering the panel does not start another
  /// permissions load or extension list while a hidden page is being evaluated.
  var siteControlsRefreshesOnAppear: Bool {
    get { self[SiteControlsRefreshesOnAppearKey.self] }
    set { self[SiteControlsRefreshesOnAppearKey.self] = newValue }
  }
}

struct SiteControlsPanel: View {
  let model: SiteControlsModel
  let extensions: ExtensionManagerModel
  let profileName: String
  let actions: SiteControlsPanelActions
  /// The panel is as high as its contents. What does not fit into this height scrolls.
  var maxHeight = CGFloat.infinity
  @Environment(\.siteControlsRefreshesOnAppear) private var refreshesOnAppear

  /// macOS adds 26 points for the arrow and the edge of the popover. The rest is space to the edge
  /// of the screen.
  private static let margin: CGFloat = 30

  /// macOS opens the panel below the button, or above it if it does not fit there.
  static func room(beside button: NSRect, on screen: NSRect) -> CGFloat {
    max(button.minY - screen.minY, screen.maxY - button.maxY) - margin
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      Divider()
      ScrollView { sections }
        .scrollBounceBehavior(.basedOnSize)
      if let failure = model.failure {
        Text(failure)
          .font(.caption).foregroundStyle(.red)
          .fixedSize(horizontal: false, vertical: true)
          .padding([.horizontal, .bottom], 16)
      }
    }
    .frame(width: 320)
    .frame(maxHeight: maxHeight)
    .fixedSize(horizontal: false, vertical: true)
    .task {
      guard refreshesOnAppear else { return }
      await model.load()
    }
  }

  private var sections: some View {
    VStack(alignment: .leading, spacing: 0) {
      SiteExtensionsSection(model: extensions, actions: actions, tabID: model.target.tabID)
      if !model.permissions.isEmpty {
        Divider()
        SitePermissionsSection(model: model)
      }
      if model.security != .unavailable {
        Divider()
        SiteSecurityRow(
          security: model.security, hasCertificate: model.hasCertificate,
          action: actions.showCertificate
        )
        .padding(8)
      }
      Divider()
      SiteActionsSection(
        model: model, close: actions.close, showDeveloperTools: actions.showDeveloperTools,
        inspectElement: actions.inspectElement)
    }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(model.target.host).font(.headline).lineLimit(1).truncationMode(.middle)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityAddTraits(.isHeader)
      Text(ShellL10n.format("%@ profile", arguments: [.string(profileName)]))
        .font(.caption).foregroundStyle(.secondary)
    }
    .padding([.horizontal, .top], 16)
    .padding(.bottom, 10)
  }
}

struct SiteSectionTitle: View {
  let title: String
  static let accessibilityTraits: AccessibilityTraits = .isHeader

  init(_ title: String) { self.title = title }

  var body: some View {
    ShellL10n.text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      .padding(.horizontal, 8)
      .accessibilityAddTraits(Self.accessibilityTraits)
  }
}

struct SiteExtensionsSection: View {
  let model: ExtensionManagerModel
  let actions: SiteControlsPanelActions
  let tabID: UUID
  @Environment(\.siteControlsRefreshesOnAppear) private var refreshesOnAppear

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      SiteSectionTitle("Extensions")
      HStack(spacing: 4) {
        if model.pinnedExtensions.isEmpty {
          ShellL10n.text("Pin extensions to show them here.")
            .font(.callout).foregroundStyle(.secondary)
            .padding(.leading, 4)
          Spacer(minLength: 0)
        }
        ForEach(model.pinnedExtensions) { pinned in
          Button {
            actions.runExtension(pinned.id)
          } label: {
            ExtensionIcon(image: model.icons[pinned.id], size: 20)
              .frame(width: 32, height: 32)
              .contentShape(Rectangle())
          }
          .modifier(ExtensionActionHelp(model: model, item: pinned, tabID: tabID))
        }
        Button(action: actions.addExtensions) {
          Image(systemName: "plus")
            .frame(width: 32, height: 32)
            .contentShape(Rectangle())
        }
        .help(ShellL10n.string("Add extensions from the Chrome Web Store"))
        .accessibilityLabel(ShellL10n.string("Add extensions from the Chrome Web Store"))
      }
      .buttonStyle(.plain)
      .padding(.horizontal, 4)
    }
    .padding(8)
    .task {
      guard refreshesOnAppear else { return }
      model.refresh()
    }
  }
}

struct SitePermissionsSection: View {
  let model: SiteControlsModel

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      SiteSectionTitle("Permissions").padding(.bottom, 4)
      ForEach(model.permissions, id: \.self) { permission in
        SitePermissionRow(
          permission: permission, value: model.permissionValues[permission],
          saving: model.savingPermissions.contains(permission),
          setAllowed: { allowed in Task { await model.setPermission(permission, allowed: allowed) }
          }
        )
        if permission == .notifications {
          NotificationAccessNote(site: model.permissionValues[permission])
        }
        if let kind = permission.mediaCaptureKind, model.offersDeviceChoice(kind) {
          SiteMediaDeviceRow(model: model, kind: kind)
        }
      }
    }
    .padding(8)
  }
}

/// The camera or microphone the site uses, under its permission switch.
struct SiteMediaDeviceRow: View {
  let model: SiteControlsModel
  let kind: MediaCaptureKind

  var body: some View {
    HStack(spacing: 10) {
      Color.clear.frame(width: 20, height: 1)
      MediaDevicePicker(
        kind: kind, devices: model.mediaDevices.devices(kind),
        selection: model.mediaDeviceChoice[kind]
      ) { model.setMediaDevice($0, for: kind) }
      .labelsHidden()
      .controlSize(.small)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 8)
    .padding(.bottom, 4)
  }
}

struct SitePermissionRow: View {
  let permission: SitePermission
  let value: SitePermissionValue?
  let saving: Bool
  let setAllowed: (Bool) -> Void

  static func askStateValue(
    for value: SitePermissionValue?, language: BrowserLanguage = .currentLaunchLanguage
  ) -> String? {
    guard value == .ask else { return nil }
    return BrowserLocalization.string("Asks first", table: "Shell", language: language)
  }

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: permission.symbol)
        .frame(width: 20)
        .foregroundStyle(.secondary)
      VStack(alignment: .leading, spacing: 0) {
        Text(permission.title).lineLimit(1)
        if value == .ask {
          ShellL10n.text("Asks first").font(.caption).foregroundStyle(.secondary)
        }
      }
      Spacer(minLength: 0)
      Toggle("", isOn: Binding(get: { value == .allow }, set: { setAllowed($0) }))
        .toggleStyle(.switch)
        .controlSize(.mini)
        .labelsHidden()
        .disabled(value == nil || saving)
        .help(permission.help)
        .accessibilityLabel(permission.title)
        .accessibilityHint(permission.help)
        .accessibilityIdentifier("site-permission-\(permission.rawValue)")
        .modifier(SitePermissionAskStateValue(value: value))
    }
    .hoverRowBackground()
  }

  static func accessibilityValue(for value: SitePermissionValue?) -> String? {
    value == .ask ? SettingsL10n.string("Ask") : nil
  }
}

private struct SitePermissionAskStateValue: ViewModifier {
  let value: SitePermissionValue?

  @ViewBuilder func body(content: Content) -> some View {
    if let value = SitePermissionRow.askStateValue(for: value) {
      content.accessibilityValue(Text(value))
    } else {
      content
    }
  }
}

struct SiteSecurityRow: View {
  let security: SiteSecurity
  let hasCertificate: Bool
  let action: () -> Void

  var body: some View {
    if hasCertificate {
      Button(action: action) { label }
        .buttonStyle(.plain)
        .help(ShellL10n.string("Show certificate"))
        .accessibilityLabel(ShellL10n.string("Show certificate"))
    } else {
      label
    }
  }

  private var label: some View {
    HStack(spacing: 10) {
      Image(systemName: security == .secure ? "lock.fill" : "exclamationmark.triangle.fill")
        .frame(width: 20)
        .foregroundStyle(security == .secure ? Color.secondary : Color.orange)
      VStack(alignment: .leading, spacing: 0) {
        ShellL10n.text(security == .secure ? "Secure" : "Not Secure")
        ShellL10n.text(hasCertificate ? "Show certificate" : "This connection is not encrypted")
          .font(.caption).foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
      if hasCertificate {
        Image(systemName: "chevron.forward").foregroundStyle(.tertiary)
      }
    }
    .contentShape(Rectangle())
    .hoverRowBackground()
  }
}

struct SiteActionsSection: View {
  let model: SiteControlsModel
  let close: () -> Void
  let showDeveloperTools: () -> Void
  var inspectElement: () -> Void = {}

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      ForEach(model.actions) { action in
        Button {
          Task { if await model.perform(action) { close() } }
        } label: {
          SiteActionLabel(action: action, running: model.runningAction == action)
        }
        .buttonStyle(.plain)
        .disabled(!model.isAvailable(action))
        .help(action.help)
        .accessibilityLabel(action.help)
        .accessibilityValue(
          ShellL10n.string("In progress"), isEnabled: model.runningAction == action)
      }
      Button(action: showDeveloperTools) {
        HStack(spacing: 10) {
          Image(systemName: "chevron.left.forwardslash.chevron.right").frame(width: 20)
          ShellL10n.text("Developer Tools")
          Spacer(minLength: 0)
          Text(ShortcutCatalog.displayKeys(for: .developerTools) ?? "")
            .environment(\.layoutDirection, .leftToRight)
            .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .hoverRowBackground()
      }
      .buttonStyle(.plain)
      .disabled(model.runningAction != nil)
      .accessibilityIdentifier("site-developer-tools")
      Button(action: inspectElement) {
        HStack(spacing: 10) {
          Image(systemName: "viewfinder").frame(width: 20)
          Text(ShellL10n.string("Inspect Element"))
          Spacer(minLength: 0)
          Text(ShortcutCatalog.displayKeys(for: .inspector) ?? "")
            .environment(\.layoutDirection, .leftToRight)
            .foregroundStyle(.secondary)
        }.contentShape(Rectangle()).hoverRowBackground()
      }
      .buttonStyle(.plain)
      .help(ShellL10n.string("Inspect layout, typography, and colors (⌥⌘C)"))
      .accessibilityLabel(ShellL10n.string("Inspect layout, typography, and colors (⌥⌘C)"))
      .disabled(model.runningAction != nil)
      .accessibilityIdentifier("site-inspect-element")
    }
    .padding(8)
  }
}

struct SiteActionLabel: View {
  let action: SiteAction
  let running: Bool

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: action.symbol).frame(width: 20)
      Text(action.title)
      Spacer(minLength: 0)
      if running {
        ProgressView().controlSize(.small)
      } else if let keys = action.shortcutKeys {
        Text(keys).foregroundStyle(.secondary)
          .environment(\.layoutDirection, .leftToRight)
      }
    }
    .foregroundStyle(action == .clearSiteData ? Color.red : Color.primary)
    .contentShape(Rectangle())
    .hoverRowBackground()
  }
}

extension SiteAction {
  /// The menu shortcut that runs the same action, shown beside it.
  var shortcutKeys: String? {
    let command: BrowserMenuCommand? =
      switch self {
      case .reload: .reload
      case .hardReload: .hardReload
      default: nil
      }
    return ShortcutCatalog.displayKeys(for: command)
  }
}

extension SitePermission {
  /// The capture device kind this permission grants, if any.
  var mediaCaptureKind: MediaCaptureKind? {
    switch self {
    case .camera: .camera
    case .microphone: .microphone
    default: nil
    }
  }

  var help: String {
    switch self {
    case .microphone: ShellL10n.string("Allow or block microphone access for this site")
    case .camera: ShellL10n.string("Allow or block camera access for this site")
    case .location: ShellL10n.string("Allow or block location access for this site")
    case .notifications: ShellL10n.string("Allow or block notifications for this site")
    case .midi: ShellL10n.string("Allow or block MIDI device access for this site")
    case .loopbackNetwork:
      ShellL10n.string("Allow or block access to apps on this Mac for this site")
    case .localNetwork:
      ShellL10n.string("Allow or block access to your local network for this site")
    case .popups: ShellL10n.string("Allow or block pop-ups and redirects for this site")
    case .sound: ShellL10n.string("Allow or mute sound for this site")
    case .autoPictureInPicture:
      ShellL10n.string("Allow or block automatic picture-in-picture for this site")
    }
  }

  var title: String {
    switch self {
    case .microphone: ShellL10n.string("Microphone")
    case .camera: ShellL10n.string("Camera")
    case .location: ShellL10n.string("Location")
    case .notifications: ShellL10n.string("Notifications")
    case .midi: ShellL10n.string("MIDI devices")
    case .loopbackNetwork: ShellL10n.string("Apps on This Mac")
    case .localNetwork: ShellL10n.string("Local Network")
    case .popups: ShellL10n.string("Pop-ups and Redirects")
    case .sound: ShellL10n.string("Sound")
    case .autoPictureInPicture: ShellL10n.string("Automatic Picture-in-Picture")
    }
  }

  var symbol: String {
    switch self {
    case .microphone: WebsitePermissionKind.microphone.symbol
    case .camera: WebsitePermissionKind.camera.symbol
    case .location: WebsitePermissionKind.location.symbol
    case .notifications: WebsitePermissionKind.notifications.symbol
    case .midi: WebsitePermissionKind.midi.symbol
    case .loopbackNetwork: WebsitePermissionKind.loopbackNetwork.symbol
    case .localNetwork: WebsitePermissionKind.localNetwork.symbol
    case .popups: "rectangle.on.rectangle"
    case .sound: "speaker.wave.2"
    case .autoPictureInPicture: "pip"
    }
  }
}
