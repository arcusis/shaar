// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI

/// Tells the user once per service that its pages run in WebKit, and offers the way back.
/// It takes a row of its own, so it covers nothing, and it never takes the keyboard by itself.
struct PageEngineNoticeBar: View {
  static var message: String {
    ShellL10n.string(
      "This page uses the macOS web engine, which can play protected video. Extensions do not work here, and you may need to sign in again."
    )
  }

  let onUseChromium: () -> Void
  let onDismiss: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "play.rectangle")
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      Text(Self.message)
        .font(.callout)
        .lineLimit(3)
      Spacer(minLength: 8)
      Button(ShellL10n.string("Use Chromium for This Site"), action: onUseChromium)
        .buttonStyle(.bordered)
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
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("browser.pageEngineNotice")
  }

  /// VoiceOver reads the notice without moving to it.
  @MainActor
  static func announce() {
    NSAccessibility.post(
      element: NSApplication.shared, notification: .announcementRequested,
      userInfo: [
        .announcement: message,
        .priority: NSAccessibilityPriorityLevel.medium.rawValue,
      ])
  }
}
