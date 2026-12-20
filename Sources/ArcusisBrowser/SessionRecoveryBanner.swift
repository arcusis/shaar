// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// Offers a rolling backup after a crash or an unexpectedly empty launch.
struct SessionRecoveryBanner: View {
  let backup: WorkspaceFile.SessionBackup
  let onRestore: () -> Void
  let onDismiss: () -> Void

  static func message(tabCount: Int) -> String {
    ShellL10n.plural("Previous session available (%d tabs)", count: tabCount)
  }

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "clock.arrow.circlepath")
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      Text(Self.message(tabCount: backup.restorableTabCount))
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
