// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// What a row of the History page can do.
struct HistoryRowActions {
  let open: (HistoryDayPage) -> Void
  let openInBackground: (HistoryDayPage) -> Void
  let reopen: (ArchivedTab) -> Void
  let delete: (HistoryDayPage) -> Void
  let deleteWebsite: (String) -> Void
  let showWebsite: (String) -> Void
  let copyLink: (HistoryDayPage) -> Void
}

struct HistoryRow: View {
  static let height: CGFloat = 33

  let page: HistoryDayPage
  let icon: NSImage?
  /// Where the tab was closed. Nil if its Space is gone.
  let spaceName: String?
  let search: String
  let isSelected: Bool
  /// In a narrow window Reopen is only its arrow.
  let isCompact: Bool
  let text: HistoryDateText
  let colors: HistoryColors
  let actions: HistoryRowActions
  @State private var isHovered = false

  private var showsActions: Bool { isSelected || isHovered }

  var body: some View {
    let time = text.time(page.date)
    HStack(spacing: 10) {
      Button(action: openPage) { label }
        .buttonStyle(.plain)
        .accessibilityLabel(spokenName)
        .accessibilityValue(time)
        // The pointer-only buttons are absent at rest. Keep the full menu on the row.
        .accessibilityActions { accessibilityMenu }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
      // These come and go with the pointer, so what is always there stands after them and stays in place.
      if showsActions { rowButtons }
      if let tab = page.closedTab { reopenButton(tab) }
      Text(time)
        .accessibilityHidden(true)
        .font(.system(size: 12))
        .monospacedDigit()
        .foregroundStyle(colors.secondary)
        .frame(minWidth: 36, alignment: .trailing)
    }
    .lineLimit(1)
    .padding(.horizontal, 12)
    .frame(height: Self.height)
    .background(background, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
    .contextMenu { menu }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("history.row")
  }

  private var background: Color {
    if isSelected { return colors.selection }
    return isHovered ? colors.control : .clear
  }

  private var label: some View {
    HStack(spacing: 10) {
      HistorySiteIcon(icon: icon, website: page.website)
      Text(HistoryMarks.marked(page.title, search: search, color: colors.mark))
        .font(.system(size: 13))
        .foregroundStyle(colors.text)
        .truncationMode(.tail)
        .layoutPriority(-1)
      if let website = page.website {
        Text(website).font(.system(size: 12)).foregroundStyle(colors.tertiary)
      }
      if page.closedTab != nil, !isCompact {
        HStack(spacing: 8) {
          Text(verbatim: "·").foregroundStyle(colors.tertiary)
          Text(closedIn).foregroundStyle(colors.secondary)
        }
        .font(.system(size: 12))
        .padding(.leading, -3)
      }
      Spacer(minLength: 0)
    }
    .contentShape(Rectangle())
  }

  private var closedIn: String {
    spaceName.map { PanelsL10n.format("Closed in %@", .string($0)) }
      ?? PanelsL10n.string("Closed tab")
  }

  private var spokenName: String {
    let title = page.title.trimmingCharacters(in: .whitespacesAndNewlines)
    var name = title.isEmpty ? page.id.address : title
    if let site = page.website, site != name, name != page.id.address {
      name = ShellL10n.format("%@, %@", arguments: [.string(name), .string(site)])
    }
    if page.closedTab != nil {
      name = ShellL10n.format("%@, %@", arguments: [.string(name), .string(closedIn)])
    }
    return ShellL10n.format(
      "%@, %@", arguments: [.string(name), .string(text.dayAndMonth(page.id.day))])
  }

  private func openPage() {
    if let tab = page.closedTab { actions.reopen(tab) } else { actions.open(page) }
  }

  private func reopenButton(_ tab: ArchivedTab) -> some View {
    Button {
      actions.reopen(tab)
    } label: {
      HStack(spacing: 5) {
        Image(systemName: "arrow.uturn.backward").font(.system(size: 10.5, weight: .medium))
        if !isCompact { Text(PanelsL10n.string("Reopen")) }
      }
      .font(.system(size: 12, weight: .medium))
      .foregroundStyle(colors.accent)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(isCompact ? "\(PanelsL10n.string("Reopen")): \(closedIn)" : closedIn)
    .accessibilityLabel(PanelsL10n.string("Reopen"))
    .fixedSize()
  }

  private var rowButtons: some View {
    HStack(spacing: 4) {
      if page.closedTab == nil {
        rowButton("arrow.up.forward.square", PanelsL10n.string("Open in New Tab")) {
          actions.openInBackground(page)
        }
      }
      rowButton("trash", PanelsL10n.string("Delete from History")) { actions.delete(page) }
    }
  }

  private func rowButton(
    _ symbol: String, _ label: String, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 12.5))
        .foregroundStyle(colors.secondary)
        .frame(width: 24, height: 24)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(label)
    .accessibilityLabel(label)
  }

  @ViewBuilder private var menu: some View {
    if let tab = page.closedTab {
      Button(PanelsL10n.string("Reopen"), icon: .reopenTab) { actions.reopen(tab) }
    }
    Button(PanelsL10n.string("Open"), icon: .open) { actions.open(page) }
    Button(PanelsL10n.string("Open in New Tab"), icon: .openInNewTab) {
      actions.openInBackground(page)
    }
    Button(PanelsL10n.string("Copy Link"), icon: .copyURL) { actions.copyLink(page) }
    Divider()
    if let website = page.website {
      Button(PanelsL10n.format("Show Only %@", .string(website)), icon: .filter) {
        actions.showWebsite(website)
      }
    }
    Button(PanelsL10n.string("Delete from History"), icon: .delete, role: .destructive) {
      actions.delete(page)
    }
    if let website = page.website {
      Button(
        PanelsL10n.format("Delete All from %@…", .string(website)), icon: .delete,
        role: .destructive
      ) {
        actions.deleteWebsite(website)
      }
    }
  }

  @ViewBuilder private var accessibilityMenu: some View {
    if let tab = page.closedTab {
      Button(PanelsL10n.string("Reopen")) { actions.reopen(tab) }
    }
    Button(PanelsL10n.string("Open")) { actions.open(page) }
    Button(PanelsL10n.string("Open in New Tab")) { actions.openInBackground(page) }
    Button(PanelsL10n.string("Copy Link")) { actions.copyLink(page) }
    if let website = page.website {
      Button(PanelsL10n.format("Show Only %@", .string(website))) {
        actions.showWebsite(website)
      }
    }
    Button(PanelsL10n.string("Delete from History"), role: .destructive) {
      actions.delete(page)
    }
    if let website = page.website {
      Button(PanelsL10n.format("Delete All from %@…", .string(website)), role: .destructive) {
        actions.deleteWebsite(website)
      }
    }
  }
}

/// The icon of the website, or its first letter on a colour that stays the same.
struct HistorySiteIcon: View {
  let icon: NSImage?
  let website: String?

  var body: some View {
    Group {
      if let icon {
        Image(nsImage: icon).resizable().scaledToFit()
      } else {
        Text(website?.first.map { String($0).uppercased() } ?? "")
          .font(.system(size: 10.5, weight: .semibold))
          .foregroundStyle(.white)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(Self.color(of: website ?? ""))
      }
    }
    .frame(width: 18, height: 18)
    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    .accessibilityHidden(true)
  }

  private static let colors: [UInt32] = [
    0x4C7BD0, 0x2F8A80, 0x7A63C7, 0x3C8CC4, 0xC95489, 0xC6632F, 0x4A515E, 0xB98429, 0xAA4440,
    0x5E708A, 0x7E5A8C, 0x86713C,
  ]

  static func color(of website: String) -> Color {
    let place = website.unicodeScalars.reduce(UInt32(7)) { $0 &* 31 &+ $1.value }
    let rgb = colors[Int(place % UInt32(colors.count))]
    return Color(
      .sRGB, red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255,
      blue: Double(rgb & 0xFF) / 255)
  }
}

enum HistoryMarks {
  /// The title with each word of the search on a colour.
  static func marked(_ title: String, search: String, color: Color) -> AttributedString {
    var result = AttributedString(title)
    for word in search.split(whereSeparator: \.isWhitespace) {
      var rest = result.startIndex..<result.endIndex
      while let found = result[rest].range(
        of: String(word), options: [.caseInsensitive, .diacriticInsensitive])
      {
        result[found].backgroundColor = color
        rest = found.upperBound..<result.endIndex
      }
    }
    return result
  }
}
