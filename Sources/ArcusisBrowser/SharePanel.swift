// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

/// The 4 quick sharing targets shown in the Share panel.
enum ShareQuickTarget: String, CaseIterable, Identifiable, Equatable {
  case airDrop = "airdrop"
  case mail = "mail"
  case messages = "messages"
  case notes = "notes"

  var id: String { rawValue }

  var localizationKey: String {
    switch self {
    case .airDrop: "AirDrop"
    case .mail: "Mail"
    case .messages: "Messages"
    case .notes: "Notes"
    }
  }

  var localizedTitle: String {
    ShellL10n.string(localizationKey)
  }

  var serviceName: NSSharingService.Name {
    switch self {
    case .airDrop: .sendViaAirDrop
    case .mail: .composeEmail
    case .messages: .composeMessage
    case .notes: NSSharingService.Name(rawValue: "com.apple.Notes.SharingExtension")
    }
  }

  var fallbackSymbol: String {
    switch self {
    case .airDrop: "antenna.radiowaves.left.and.right"
    case .mail: "envelope.fill"
    case .messages: "message.fill"
    case .notes: "note.text"
    }
  }

  var fallbackTint: Color {
    switch self {
    case .airDrop: Color(red: 0.08, green: 0.57, blue: 0.94)
    case .mail: Color(red: 0.16, green: 0.45, blue: 0.94)
    case .messages: Color(red: 0.18, green: 0.78, blue: 0.35)
    case .notes: Color(red: 0.96, green: 0.76, blue: 0.08)
    }
  }

  var accessibilityIdentifier: String {
    "share-panel-target-\(rawValue)"
  }
}

/// Immutable state for one Share panel presentation.
struct SharePanelModel: Identifiable {
  let id = UUID()
  let rawURL: URL
  let cleanedURL: URL
  let isLocalFile: Bool
  /// True when a URL is being shared (page share or `navigator.share` with a URL).
  let hasSharedURL: Bool
  /// True only when tracking parameters or redirect wrappers were actually removed.
  let wasCleaned: Bool
  let requestingOriginLabel: String?
  let title: String
  let previewText: String?
  let subject: String?
  let favicon: NSImage?
  let copyText: String
  let copyActionTitle: String
  let copyShortcut: String?
  let showsCloseButton: Bool
  let sharingItems: [Any]

  init?(tab: BrowserTab, favicon: NSImage? = nil) {
    guard let pageShare = PageShare(tab) else { return nil }
    self.rawURL = tab.url
    self.cleanedURL = pageShare.url
    self.isLocalFile = pageShare.isLocalFile
    self.hasSharedURL = true
    self.wasCleaned =
      !pageShare.isLocalFile && pageShare.url.absoluteString != tab.url.absoluteString
    self.requestingOriginLabel = nil
    self.subject = pageShare.title
    self.title = pageShare.title ?? Self.fallbackTitle(for: pageShare.url)
    self.previewText = nil
    self.favicon = favicon
    self.copyText = pageShare.url.absoluteString
    self.copyActionTitle = "Copy Link"
    self.copyShortcut = SharePanel.copyLinkShortcut
    self.showsCloseButton = false
    self.sharingItems = [pageShare.url as NSURL]
  }

  init(webShare request: WebShareRequest, favicon: NSImage? = nil) {
    self.isLocalFile = false
    if let sharedURL = request.url {
      let cleaned = CleanLink.clean(sharedURL)
      self.rawURL = sharedURL
      self.cleanedURL = cleaned
      self.hasSharedURL = true
      self.wasCleaned = cleaned.absoluteString != sharedURL.absoluteString
      self.copyText = cleaned.absoluteString
      self.copyActionTitle = "Copy Link"
    } else {
      self.rawURL = request.requestingOrigin
      self.cleanedURL = request.requestingOrigin
      self.hasSharedURL = false
      self.wasCleaned = false
      self.copyText = !request.text.isEmpty ? request.text : request.title
      self.copyActionTitle = "Copy"
    }
    let resolvedTitle =
      if !request.title.isEmpty {
        request.title
      } else if !request.text.isEmpty {
        request.text
      } else {
        Self.fallbackTitle(for: self.cleanedURL)
      }
    self.requestingOriginLabel = request.originLabel
    self.title = resolvedTitle
    self.previewText = !request.text.isEmpty && request.text != resolvedTitle ? request.text : nil
    self.subject = !request.title.isEmpty ? request.title : nil
    self.favicon = favicon
    self.copyShortcut = nil
    self.showsCloseButton = true
    var items: [Any] = []
    if self.hasSharedURL { items.append(self.cleanedURL as NSURL) }
    if !request.title.isEmpty { items.append(request.title as NSString) }
    if !request.text.isEmpty { items.append(request.text as NSString) }
    self.sharingItems = items
  }

  /// Scheme-free, tracking-free address (or abbreviated path for local files) shown under the title.
  var displayURL: String {
    if isLocalFile {
      return (cleanedURL.path as NSString).abbreviatingWithTildeInPath
    }
    let absolute = cleanedURL.absoluteString
    let withoutScheme: String
    if absolute.lowercased().hasPrefix("https://") {
      withoutScheme = String(absolute.dropFirst("https://".count))
    } else if absolute.lowercased().hasPrefix("http://") {
      withoutScheme = String(absolute.dropFirst("http://".count))
    } else {
      withoutScheme = absolute
    }
    if withoutScheme.hasSuffix("/"), cleanedURL.query == nil, cleanedURL.fragment == nil {
      return String(withoutScheme.dropLast())
    }
    return withoutScheme
  }

  private static func fallbackTitle(for url: URL) -> String {
    if url.isFileURL {
      let name = url.lastPathComponent
      if !name.isEmpty, name != "/" {
        return name
      }
    }
    if let host = url.host(), !host.isEmpty {
      return host
    }
    return url.absoluteString
  }
}

struct SharePanelActions {
  let copyLink: () -> Void
  let performTarget: (ShareQuickTarget) -> Void
  let showMore: () -> Void
  let close: () -> Void
  var resolveService: @MainActor (ShareQuickTarget, [Any]) -> NSSharingService? =
    SharePanel.resolveService
}

/// The toolbar button in the right page-actions group that opens the Share popover.
struct ShareToolbarButton: View {
  @Bindable var store: BrowserStore
  let engine: BrowserEngine?
  @State private var opened: SharePanelModel?

  private var presentsNativePanels: Bool {
    engine?.presentsNativePanels != false
  }

  var body: some View {
    Button(action: open) {
      Image(systemName: "square.and.arrow.up")
        .font(.system(size: 13, weight: .medium))
        .frame(width: 28, height: 28)
        .contentShape(Rectangle())
    }
    .help(ShellL10n.string("Share Page…"))
    .accessibilityLabel(ShellL10n.string("Share Page…"))
    .disabled(store.pageShare() == nil)
    .browserChromeControl("browser.chrome.share")
    .background { WebShareAnchorView(anchor: store.pageShareAnchor).allowsHitTesting(false) }
    .popover(item: presentsNativePanels ? $opened : .constant(nil), arrowEdge: .top) { model in
      SharePanel(
        model: model,
        actions: SharePanelActions(
          copyLink: {
            _ = store.copyURL(model.rawURL)
            self.opened = nil
          },
          performTarget: { target in
            self.opened = nil
            SharePanel.perform(target, model: model)
          },
          showMore: {
            self.opened = nil
            Task { @MainActor in
              store.sharePageWithSystemPicker()
            }
          },
          close: {
            self.opened = nil
          }
        )
      )
      .shellLocalization()
    }
    .onAppear { store.pageShareAnchor.openPanel = { open() } }
    .onDisappear { store.pageShareAnchor.openPanel = nil }
    .closesSiteControls(of: store, isOpen: opened != nil) { opened = nil }
    .onChange(of: store.pageShare() == nil) { if $1 { opened = nil } }
  }

  private func open() {
    guard let share = store.pageShare(), let page = store.session.selectedPage else { return }
    let favicon =
      store.favicon(forPage: page.tab.id)
      ?? (share.isLocalFile ? NSWorkspace.shared.icon(forFile: share.url.path) : nil)
    guard let model = SharePanelModel(tab: page.tab, favicon: favicon) else { return }
    engine?.extensionPanel = nil
    store.dismissCommand()
    opened = model
  }
}

/// Share popover: page preview, Copy Link bar with conditional Clean badge,
/// available quick targets (AirDrop, Mail, Messages, Notes), and More… system sharing picker.
struct SharePanel: View {
  static let width: CGFloat = 320
  nonisolated static let copyLinkShortcut = "⇧⌘C"

  let model: SharePanelModel
  let actions: SharePanelActions

  @Environment(\.colorScheme) private var colorScheme
  @State private var copyHovered = false

  private var availableTargets: [(target: ShareQuickTarget, service: NSSharingService)] {
    ShareQuickTarget.allCases.compactMap { target in
      guard let service = actions.resolveService(target, model.sharingItems) else { return nil }
      return (target, service)
    }
  }

  var body: some View {
    let targets = availableTargets
    VStack(alignment: .leading, spacing: 0) {
      if let requestingOriginLabel = model.requestingOriginLabel {
        Text(requestingOriginLabel)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
          .environment(\.layoutDirection, .leftToRight)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 16)
          .padding(.top, 12)
          .accessibilityIdentifier("share-panel-origin")
      }
      header
      if let previewText = model.previewText {
        Text(previewText)
          .font(.callout)
          .foregroundStyle(.secondary)
          .lineLimit(3)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 16)
          .padding(.bottom, 12)
          .accessibilityIdentifier("share-panel-preview-text")
      }
      copyLinkBar
      if !targets.isEmpty {
        Divider()
        quickTargetsSection(targets)
      }
      Divider()
      moreRow
    }
    .frame(width: Self.width)
    .fixedSize(horizontal: false, vertical: true)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("share-panel")
  }

  private var header: some View {
    HStack(spacing: 12) {
      pageIcon
      VStack(alignment: .leading, spacing: 2) {
        Text(model.title)
          .font(.headline)
          .lineLimit(1)
          .truncationMode(.tail)
          .accessibilityAddTraits(.isHeader)
          .accessibilityIdentifier("share-panel-title")
        Text(model.displayURL)
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
          .environment(\.layoutDirection, .leftToRight)
          .accessibilityIdentifier("share-panel-url")
      }
      Spacer(minLength: 0)
      if model.showsCloseButton {
        Button(action: actions.close) {
          Image(systemName: "xmark")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 24, height: 24)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)
        .accessibilityLabel(ShellL10n.string("Close"))
        .accessibilityIdentifier("share-panel-close")
      }
    }
    .padding(.horizontal, 16)
    .padding(.top, model.requestingOriginLabel == nil ? 16 : 8)
    .padding(.bottom, 12)
  }

  private var pageIcon: some View {
    Group {
      if let favicon = model.favicon {
        Image(nsImage: favicon)
          .resizable()
          .interpolation(.high)
          .scaledToFit()
          .padding(8)
          .background(
            Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      } else {
        Image(systemName: "doc.text.fill")
          .font(.system(size: 18, weight: .medium))
          .foregroundStyle(.white)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(
            Color.indigo,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      }
    }
    .frame(width: 40, height: 40)
    .accessibilityHidden(true)
  }

  private var copyLinkBar: some View {
    Button(action: actions.copyLink) {
      HStack(spacing: 8) {
        Image(systemName: model.hasSharedURL ? "link" : "doc.on.doc")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(Color.accentColor)
        ShellL10n.text(model.copyActionTitle)
          .font(.body.weight(.medium))
          .foregroundStyle(.primary)
          .lineLimit(1)
        if model.wasCleaned {
          cleanBadge
        }
        Spacer(minLength: 6)
        if let shortcut = model.copyShortcut {
          Text(shortcut)
            .font(.callout)
            .foregroundStyle(.secondary)
            .environment(\.layoutDirection, .leftToRight)
        }
      }
      .padding(.horizontal, 12)
      .frame(height: 38)
      .frame(maxWidth: .infinity)
      .background(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .fill(Color.primary.opacity(copyHovered ? 0.10 : 0.06))
      )
      .overlay(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08), lineWidth: 0.5)
      )
      .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
    .buttonStyle(.plain)
    .onHover { copyHovered = $0 }
    .accessibilityValue(
      ShellL10n.string("Tracking parameters removed"), isEnabled: model.wasCleaned
    )
    .accessibilityIdentifier("share-panel-copy-link")
    .padding(.horizontal, 16)
    .padding(.bottom, 14)
  }

  private var cleanBadge: some View {
    HStack(spacing: 3) {
      Image(systemName: "checkmark.shield.fill")
        .font(.system(size: 10, weight: .semibold))
      ShellL10n.text("Clean")
        .font(.caption.weight(.semibold))
    }
    .foregroundStyle(.green)
    .padding(.horizontal, 7)
    .padding(.vertical, 2.5)
    .background(
      Capsule(style: .continuous)
        .fill(Color.green.opacity(colorScheme == .dark ? 0.22 : 0.14))
    )
  }

  private func quickTargetsSection(
    _ targets: [(target: ShareQuickTarget, service: NSSharingService)]
  ) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      ShellL10n.text("Share via")
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .accessibilityAddTraits(.isHeader)
      HStack(spacing: 6) {
        ForEach(targets, id: \.target) { entry in
          ShareQuickTargetTile(
            target: entry.target,
            serviceImage: entry.service.image
          ) {
            actions.performTarget(entry.target)
          }
        }
      }
    }
    .padding(.horizontal, 16)
    .padding(.top, 12)
    .padding(.bottom, 14)
  }

  private var moreRow: some View {
    Button(action: actions.showMore) {
      HStack(spacing: 10) {
        Image(systemName: "ellipsis.circle")
          .font(.system(size: 18, weight: .regular))
          .foregroundStyle(.secondary)
          .frame(width: 24, height: 24)
        VStack(alignment: .leading, spacing: 1) {
          ShellL10n.text("More…")
            .font(.body.weight(.medium))
            .foregroundStyle(.primary)
          ShellL10n.text("Other apps and sharing extensions")
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Spacer(minLength: 0)
        Image(systemName: "chevron.forward")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.tertiary)
      }
      .contentShape(Rectangle())
      .hoverRowBackground()
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("share-panel-more")
    .padding(8)
  }

  @MainActor
  static func resolveService(for target: ShareQuickTarget, items: [Any]) -> NSSharingService? {
    guard let service = NSSharingService(named: target.serviceName),
      service.canPerform(withItems: items)
    else { return nil }
    return service
  }

  @MainActor
  @discardableResult
  static func perform(
    _ target: ShareQuickTarget,
    model: SharePanelModel,
    resolver: @MainActor (ShareQuickTarget, [Any]) -> NSSharingService? = resolveService
  ) -> Bool {
    guard let service = resolver(target, model.sharingItems) else { return false }
    if let subject = model.subject {
      service.subject = subject
    }
    service.perform(withItems: model.sharingItems)
    return true
  }
}

private struct ShareQuickTargetTile: View {
  let target: ShareQuickTarget
  let serviceImage: NSImage?
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      VStack(spacing: 6) {
        icon
          .frame(width: 44, height: 44)
        Text(target.localizedTitle)
          .font(.caption)
          .foregroundStyle(.primary)
          .lineLimit(1)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 6)
      .padding(.horizontal, 4)
      .background(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .fill(Color.primary.opacity(isHovered ? 0.08 : 0))
      )
      .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .accessibilityLabel(target.localizedTitle)
    .accessibilityIdentifier(target.accessibilityIdentifier)
  }

  @ViewBuilder private var icon: some View {
    if let serviceImage, serviceImage.size.width > 0, serviceImage.size.height > 0 {
      Image(nsImage: serviceImage)
        .resizable()
        .interpolation(.high)
        .scaledToFit()
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    } else {
      Image(systemName: target.fallbackSymbol)
        .font(.system(size: 20, weight: .semibold))
        .foregroundStyle(target == .notes ? Color.black.opacity(0.8) : .white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
          target.fallbackTint.gradient,
          in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
  }
}
