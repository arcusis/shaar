// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

/// One launcher row: site icon, title, grey secondary text and, when selected, its action.
struct CommandResultRow: View {
  let result: CommandResult
  let subtitle: String
  let favicon: NSImage?
  let actionHint: String?

  var body: some View {
    HStack(spacing: 10) {
      icon
        .frame(width: 22)
      Text(result.title)
        .font(.system(size: 13, weight: .medium))
        .lineLimit(1)
      if result.isLocalServer {
        HStack(spacing: 5) {
          Circle()
            .fill(.green)
            .frame(width: 7, height: 7)
            .accessibilityLabel(ShellL10n.string("Running local server"))
          Text(verbatim: subtitle)
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .environment(\.layoutDirection, .leftToRight)
        .layoutPriority(1)
      } else {
        Text(subtitle)
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      Spacer(minLength: 8)
      if let actionHint {
        hint(actionHint)
      }
    }
    .padding(.horizontal, 10)
    .frame(height: BrowserChromeLayout.resultRowHeight - 2)
    .contentShape(Rectangle())
  }

  @ViewBuilder private var icon: some View {
    if let favicon {
      Image(nsImage: favicon)
        .resizable()
        .scaledToFit()
        .frame(width: 16, height: 16)
    } else {
      Image(systemName: result.symbol)
        .font(.system(size: 14))
        .foregroundStyle(.secondary)
    }
  }

  private func hint(_ text: String) -> some View {
    HStack(spacing: 5) {
      Text(text)
        .font(.system(size: 11, weight: .medium))
        .lineLimit(1)
        .fixedSize()
      Image(systemName: "return")
        .font(.system(size: 10, weight: .semibold))
    }
    .foregroundStyle(Color.accentColor)
  }
}

struct CommandSectionHeader: View {
  let title: String

  var body: some View {
    Text(title)
      .font(.system(size: 11, weight: .semibold))
      .foregroundStyle(.secondary)
      .padding(.horizontal, 10)
      .padding(.top, 6)
      .frame(
        maxWidth: .infinity, minHeight: BrowserChromeLayout.resultSectionHeaderHeight - 2,
        alignment: .bottomLeading
      )
      .accessibilityAddTraits(.isHeader)
  }
}
