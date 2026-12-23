// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI

/// Says which engine runs the page, or which one it needs, and offers the other one.
/// It takes a row of its own, so it covers nothing, and it never takes the keyboard by itself.
struct PageEngineNoticeBar: View {
  static func message(_ kind: PageEngineNotice.Kind) -> String {
    switch kind {
    case .usesWebKit(soundNeedsPress: false):
      ShellL10n.string(
        "This page uses the macOS web engine, which can play protected video. Extensions do not work here, and you may need to sign in again."
      )
    case .usesWebKit(soundNeedsPress: true):
      message(.usesWebKit(soundNeedsPress: false)) + " "
        + ShellL10n.string("This tab was muted. Sound starts when you press play.")
    case .offersWebKit:
      ShellL10n.string(
        "Protected video does not play here. The macOS web engine can play it, but you may need to sign in again."
      )
    case .offersSafari:
      ShellL10n.string("This protected video does not play in Shaar.")
    }
  }

  private static func button(_ kind: PageEngineNotice.Kind) -> String {
    switch kind {
    case .usesWebKit: ShellL10n.string("Use Chromium for This Site")
    case .offersWebKit: ShellL10n.string("Open in macOS Web Engine")
    case .offersSafari: ShellL10n.string("Open in Safari")
    }
  }

  let kind: PageEngineNotice.Kind
  let onAction: () -> Void
  let onDismiss: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "play.rectangle")
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      Text(Self.message(kind))
        .font(.callout)
        .lineLimit(kind == .usesWebKit(soundNeedsPress: true) ? 4 : 3)
      Spacer(minLength: 8)
      Button(Self.button(kind), action: onAction)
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
  static func announce(_ kind: PageEngineNotice.Kind) {
    NSAccessibility.post(
      element: NSApplication.shared, notification: .announcementRequested,
      userInfo: [
        .announcement: message(kind),
        .priority: NSAccessibilityPriorityLevel.medium.rawValue,
      ])
  }
}
