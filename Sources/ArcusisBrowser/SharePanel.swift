// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

/// Layout variants for the Share popover. Kept lightweight so layout iteration stays cheap.
enum SharePanelVariant: Equatable {
  /// Variant B: Page preview, full-width Copy Link bar, 4-up quick targets, and More row.
  case quickTargets
}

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
  /// True only when tracking parameters or redirect wrappers were actually removed.
  let wasCleaned: Bool
  let title: String
  let subject: String?
  let favicon: NSImage?

  init?(tab: BrowserTab, favicon: NSImage? = nil) {
    guard let pageShare = PageShare(tab) else { return nil }
    self.rawURL = tab.url
    self.cleanedURL = pageShare.url
    self.wasCleaned = pageShare.url.absoluteString != tab.url.absoluteString
    self.subject = pageShare.title
    self.title = pageShare.title ?? Self.fallbackTitle(for: pageShare.url)
    self.favicon = favicon
  }

  init(rawURL: URL, title: String?, favicon: NSImage? = nil) {
    let cleaned = CleanLink.clean(rawURL)
    let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let safeTitle =
      trimmed.isEmpty || trimmed == rawURL.absoluteString || trimmed.utf8.count > 2048
        || trimmed.rangeOfCharacter(from: .controlCharacters.union(.newlines)) != nil
      ? nil : trimmed
    self.rawURL = rawURL
    self.cleanedURL = cleaned
    self.wasCleaned = cleaned.absoluteString != rawURL.absoluteString
    self.subject = safeTitle
    self.title = safeTitle ?? Self.fallbackTitle(for: cleaned)
    self.favicon = favicon
  }

  var sharingItems: [Any] {
    [cleanedURL as NSURL]
  }

  /// Scheme-free, tracking-free address shown under the page title.
  var displayURL: String {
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
  @State private var opened: Opened?
  @State private var frame = CGRect.zero

  private struct Opened: Identifiable {
    let model: SharePanelModel
    let maxHeight: CGFloat
    var id: UUID { model.id }
  }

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
    .onGeometryChange(for: CGRect.self) {
      $0.frame(in: .global)
    } action: {
      frame = $0
    }
    .popover(item: presentsNativePanels ? $opened : .constant(nil), arrowEdge: .top) { opened in
      SharePanel(
        model: opened.model,
        actions: SharePanelActions(
          copyLink: {
            _ = store.copyURL(opened.model.rawURL)
            self.opened = nil
          },
          performTarget: { target in
            self.opened = nil
            SharePanel.perform(target, model: opened.model)
          },
          showMore: {
            self.opened = nil
            Task { @MainActor in
              store.sharePage()
            }
          },
          close: {
            self.opened = nil
          }
        ),
        maxHeight: opened.maxHeight
      )
      .shellLocalization()
    }
    .closesSiteControls(of: store, isOpen: opened != nil) { opened = nil }
  }

  private func open() {
    guard store.pageShare() != nil, let page = store.session.selectedPage else { return }
    let favicon = store.favicon(forPage: page.tab.id)
    guard let model = SharePanelModel(tab: page.tab, favicon: favicon) else { return }
    engine?.extensionPanel = nil
    store.dismissCommand()
    opened = Opened(model: model, maxHeight: roomOnScreen)
  }

  private var roomOnScreen: CGFloat {
    guard let engine,
      let window = engine.runtime.window(forID: engine.windowID),
      let content = window.contentView,
      let screen = window.screen
    else { return .infinity }
    let button = NSRect(
      x: frame.minX, y: content.bounds.height - frame.maxY, width: frame.width,
      height: frame.height)
    return SiteControlsPanel.room(
      beside: window.convertToScreen(button), on: screen.visibleFrame)
  }
}

/// Variant B Share popover: page preview, Copy Link bar with conditional Clean badge,
/// 4-up quick targets (AirDrop, Mail, Messages, Notes), and More… system sharing picker.
struct SharePanel: View {
  static let width: CGFloat = 320
  static let copyLinkShortcut = "⇧⌘C"

  let model: SharePanelModel
  let actions: SharePanelActions
  var variant: SharePanelVariant = .quickTargets
  var maxHeight: CGFloat = .infinity

  @Environment(\.colorScheme) private var colorScheme
  @State private var copyHovered = false

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        header
        copyLinkBar
        Divider()
        quickTargetsSection
        Divider()
        moreRow
      }
    }
    .scrollIndicators(.never)
    .scrollBounceBehavior(.basedOnSize)
    .frame(width: Self.width)
    .frame(maxHeight: maxHeight)
    .fixedSize(horizontal: false, vertical: true)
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
    }
    .padding(.horizontal, 16)
    .padding(.top, 16)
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
        Image(systemName: "link")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(Color.accentColor)
        ShellL10n.text("Copy Link")
          .font(.body.weight(.medium))
          .foregroundStyle(.primary)
          .lineLimit(1)
        if model.wasCleaned {
          cleanBadge
        }
        Spacer(minLength: 6)
        Text(Self.copyLinkShortcut)
          .font(.callout)
          .foregroundStyle(.secondary)
          .environment(\.layoutDirection, .leftToRight)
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

  private var quickTargetsSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      ShellL10n.text("Share via")
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .accessibilityAddTraits(.isHeader)
      HStack(spacing: 6) {
        ForEach(ShareQuickTarget.allCases) { target in
          let service = actions.resolveService(target, model.sharingItems)
          ShareQuickTargetTile(
            target: target,
            serviceImage: service?.image,
            isAvailable: service != nil
          ) {
            actions.performTarget(target)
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
    let candidates: [NSSharingService.Name] =
      target == .notes
      ? [
        target.serviceName,
        NSSharingService.Name(rawValue: "com.apple.notes.SharingExtension"),
      ]
      : [target.serviceName]
    for name in candidates {
      if let service = NSSharingService(named: name), service.canPerform(withItems: items) {
        return service
      }
    }
    return nil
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
  let isAvailable: Bool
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
          .fill(Color.primary.opacity(isHovered && isAvailable ? 0.08 : 0))
      )
      .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
    .buttonStyle(.plain)
    .disabled(!isAvailable)
    .opacity(isAvailable ? 1 : 0.45)
    .onHover { isHovered = $0 }
    .accessibilityLabel(target.localizedTitle)
    .accessibilityIdentifier(target.accessibilityIdentifier)
  }

  @ViewBuilder private var icon: some View {
    if let serviceImage {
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
