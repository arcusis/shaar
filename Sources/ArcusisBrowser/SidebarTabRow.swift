// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

/// Only changes to these signals need to redraw the tab, even as media metadata changes.
struct SidebarTabStatus: Equatable {
  enum Audio {
    case quiet, playing, muted

    init(_ session: MediaSessionState?) {
      if session?.muted == true {
        self = .muted
      } else {
        self = session?.prefersPlaybackControls == true ? .playing : .quiet
      }
    }

    var value: String {
      switch self {
      case .quiet: ""
      case .playing: ShellL10n.string("Playing audio")
      case .muted: ShellL10n.string("Muted")
      }
    }
  }

  var isSleeping = false
  var usesWebKit = false
  var audio = Audio.quiet
}

/// How a sidebar tab title is measured. The close control stays in the row for focus,
/// but it must not reserve width while it is hidden: that reservation was clipping
/// “Shaar DevTools QA” to “Shaar DevToo…”.
enum SidebarTabTitle {
  static let fontSize: CGFloat = 13
  static let minimumScale: CGFloat = 0.85
  /// Room kept clear of the close glyph once that control is actually shown.
  static let closeReserve: CGFloat = 22

  static func isMidwordClip(_ painted: String) -> Bool {
    painted.range(of: #"Shaar DevToo(?!ls)"#, options: [.regularExpression, .caseInsensitive])
      != nil
  }

  static func showsFullTitle(_ painted: String) -> Bool {
    painted.range(of: #"Shaar DevTools\b"#, options: [.regularExpression, .caseInsensitive]) != nil
  }

  /// A tab with a name of its own says the title of its page too. Nil for all other tabs.
  static func tooltip(title: String, pageTitle: String?) -> String? {
    pageTitle.map { "\(title)\n\($0)" }
  }

  static func accessibilityLabel(
    title: String, pageTitle: String? = nil, address: String, isSleeping: Bool,
    isPinned: Bool = false,
    usesWebKit: Bool = false, agent: String? = nil,
    language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    var label = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? address : title
    let states = [
      pageTitle == label ? nil : pageTitle,
      isPinned ? BrowserLocalization.string("Pinned tab", table: "Shell", language: language) : nil,
      isSleeping ? BrowserLocalization.string("Sleeping", table: "Shell", language: language) : nil,
      usesWebKit
        ? BrowserLocalization.string("macOS web engine", table: "Shell", language: language) : nil,
      agent,
    ]
    for state in states.compactMap({ $0 }) {
      label = BrowserLocalization.format(
        "%@, %@", table: "Shell", language: language,
        arguments: [.string(label), .string(state)])
    }
    return label
  }

  static func closeAccessibilityLabel(
    title: String, address: String,
    language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    let label = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? address : title
    return BrowserLocalization.format(
      "Close %@", table: "Shell", language: language, arguments: [.string(label)])
  }
}

struct SidebarTabRow: View {
  private enum Control: Hashable {
    case select
    case close
  }

  let tabID: UUID
  let title: String
  /// The title of the page, when the tab has a name of its own.
  var pageTitle: String? = nil
  let address: String
  let favicon: NSImage?
  let isPinned: Bool
  let isSelected: Bool
  let closeIsVisible: Bool
  var status = SidebarTabStatus()
  let onSelect: () -> Void
  let onClose: () -> Void
  let onHoverChanged: (Bool) -> Void
  @FocusState private var focusedControl: Control?
  @Environment(\.colorScheme) private var colorScheme

  private var agent: String? { AgentTabSign.text(for: tabID) }

  private var showsClose: Bool {
    closeIsVisible || focusedControl != nil
  }

  static func background(isSelected: Bool, isHovered: Bool, scheme: ColorScheme) -> Color {
    if isSelected {
      return scheme == .dark ? .white.opacity(0.20) : .primary.opacity(0.13)
    }
    if isHovered {
      return scheme == .dark ? .white.opacity(0.08) : .primary.opacity(0.06)
    }
    return .clear
  }

  var body: some View {
    ZStack(alignment: .trailing) {
      selectButton
      closeButton
    }
    .padding(.horizontal, 8)
    .frame(height: SidebarRowGroup.rowHeight)
    .background(
      Self.background(
        isSelected: isSelected, isHovered: closeIsVisible, scheme: colorScheme),
      in: RoundedRectangle(cornerRadius: 9, style: .continuous)
    )
    .overlay {
      if isSelected {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
          .strokeBorder(
            colorScheme == .dark ? .white.opacity(0.14) : .primary.opacity(0.10),
            lineWidth: 0.5
          )
          .allowsHitTesting(false)
      }
    }
    .help(SidebarTabTitle.tooltip(title: title, pageTitle: pageTitle) ?? "")
    .onHover(perform: onHoverChanged)
  }

  private var selectButton: some View {
    Button(action: onSelect) {
      HStack(spacing: 8) {
        SidebarTabIcon(favicon: favicon, isPinned: isPinned)
        Text(title)
          .font(.system(size: SidebarTabTitle.fontSize, weight: isSelected ? .medium : .regular))
          .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.84))
          .lineLimit(1)
          .minimumScaleFactor(SidebarTabTitle.minimumScale)
          .truncationMode(.tail)
          .padding(.trailing, showsClose ? SidebarTabTitle.closeReserve : 0)
        if status.isSleeping {
          mark("moon.zzz", label: ShellL10n.string("Sleeping"), id: "sleeping")
        }
        if status.usesWebKit {
          mark("play.rectangle", label: ShellL10n.string("macOS web engine"), id: "webkit")
        }
        if let agent {
          Image(systemName: AgentTabSign.symbol)
            .font(.system(size: 11))
            .foregroundStyle(.tint)
            .help(agent)
            .accessibilityIdentifier("sidebar-tab-agent-\(tabID.uuidString)")
        }
        Spacer(minLength: 0)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .frame(maxWidth: .infinity, alignment: .leading)
    .focused($focusedControl, equals: .select)
    .accessibilityLabel(
      SidebarTabTitle.accessibilityLabel(
        title: title, pageTitle: pageTitle, address: address, isSleeping: status.isSleeping,
        isPinned: isPinned, usesWebKit: status.usesWebKit, agent: agent)
    )
    .accessibilityValue(status.audio.value)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityAction(named: ShellL10n.text("Close tab"), onClose)
    .accessibilityIdentifier("sidebar-tab-select-\(tabID.uuidString)")
  }

  private func mark(_ symbol: String, label: String, id: String) -> some View {
    Image(systemName: symbol)
      .font(.system(size: 11))
      .foregroundStyle(.secondary)
      .help(label)
      .accessibilityIdentifier("sidebar-tab-\(id)-\(tabID.uuidString)")
      .accessibilityLabel(label)
  }

  private var closeButton: some View {
    Button(action: onClose) {
      Image(systemName: "xmark").font(.system(size: 9, weight: .medium))
        .frame(width: 18, height: 18)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .focused($focusedControl, equals: .close)
    .opacity(showsClose ? 1 : 0)
    .allowsHitTesting(showsClose)
    .accessibilityHidden(!showsClose)
    .accessibilityLabel(
      SidebarTabTitle.closeAccessibilityLabel(title: title, address: address)
    )
    .help(SidebarTabTitle.closeAccessibilityLabel(title: title, address: address))
    .accessibilityIdentifier("sidebar-tab-close-\(tabID.uuidString)")
  }
}

struct SidebarTabIcon: View {
  let favicon: NSImage?
  let isPinned: Bool

  var body: some View {
    if let favicon {
      Image(nsImage: favicon)
        .resizable()
        .scaledToFit()
        .frame(width: 16, height: 16)
    } else {
      Image(systemName: isPinned ? "pin" : "globe")
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
    }
  }
}
