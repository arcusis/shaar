// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import SwiftUI

/// Offers a recoverable backup after a crash or a sharp unexpected drop in tabs.
struct SessionRecoveryBanner: View {
  let backup: WorkspaceFile.SessionBackup
  let onRestore: () -> Void
  let onDismiss: () -> Void

  static func message(tabCount: Int) -> String {
    ShellL10n.plural("Previous session available (%d tabs)", count: tabCount)
  }

  static func formattedTimestamp(
    _ date: Date,
    now: Date = Date(),
    language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
  ) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: language.localeIdentifier)
    let calendar = Calendar.current
    if calendar.isDate(date, inSameDayAs: now) {
      formatter.dateStyle = .none
      formatter.timeStyle = .short
    } else {
      formatter.dateStyle = .short
      formatter.timeStyle = .short
    }
    return formatter.string(from: date)
  }

  static func message(
    tabCount: Int,
    timestamp: Date,
    now: Date = Date(),
    language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
  ) -> String {
    let countText = BrowserLocalization.plural(
      "Previous session available (%d tabs)", count: tabCount, table: "Shell", language: language)
    let timeText = formattedTimestamp(timestamp, now: now, language: language)
    let fromTemplate = BrowserLocalization.string("from %@", table: "Shell", language: language)
    let suffix = String(
      format: fromTemplate, locale: Locale(identifier: language.localeIdentifier), timeText)
    return "\(countText) — \(suffix)"
  }

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "clock.arrow.circlepath")
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      Text(Self.message(tabCount: backup.restorableTabCount, timestamp: backup.timestamp))
        .font(.callout)
        .lineLimit(1)
      Spacer(minLength: 8)
      Button(ShellL10n.string("Restore Session"), action: onRestore)
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
      Button(ShellL10n.string("Dismiss"), action: onDismiss)
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 9)
    .background(.regularMaterial)
    .overlay(alignment: .bottom) {
      Divider().opacity(0.4)
    }
  }
}
