// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// "Page deleted from History – Undo".
struct HistoryUndoNote: View {
  let deletion: HistoryDeletion
  let colors: HistoryColors
  let onUndo: () -> Void
  @AccessibilityFocusState(for: .voiceOver) private var undoFocused: Bool

  private var message: String {
    switch deletion {
    case .page: PanelsL10n.string("Page deleted from History")
    case .day: PanelsL10n.string("Day deleted from History")
    case .website(let website): PanelsL10n.format("%@ deleted from History", .string(website))
    }
  }

  var body: some View {
    HStack(spacing: 9) {
      Image(systemName: "trash").font(.system(size: 11.5)).foregroundStyle(colors.secondary)
        .accessibilityHidden(true)
      Text(message).foregroundStyle(colors.text)
      Button(action: onUndo) {
        HStack(spacing: 9) {
          Text(PanelsL10n.string("Undo")).fontWeight(.semibold).foregroundStyle(colors.accent)
          Text(verbatim: "⌘Z").font(.system(size: 11, weight: .medium))
            .environment(\.layoutDirection, .leftToRight)
            .foregroundStyle(colors.tertiary)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .keyboardShortcut("z", modifiers: .command)
      .accessibilityLabel(PanelsL10n.string("Undo"))
      .accessibilityHint(message)
      .accessibilityFocused($undoFocused)
      .accessibilityIdentifier("history.undo")
      .padding(.leading, 10)
    }
    .font(.system(size: 13, weight: .medium))
    .padding(.horizontal, 15)
    .frame(height: 38)
    .background(.regularMaterial, in: Capsule())
    .overlay(Capsule().strokeBorder(colors.line, lineWidth: 0.5))
    .shadow(color: .black.opacity(0.2), radius: 14, y: 8)
    .onChange(of: deletion, initial: true) {
      AccessibilityNotification.Announcement(message).post()
      undoFocused = true
    }
  }
}

struct HistoryEmptyPage: View {
  let reason: HistoryPageModel.EmptyReason
  let keepTime: HistoryKeepTime
  let colors: HistoryColors
  let actions: HistoryPageActions
  let onShowEverything: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      Text(title).font(.system(size: 22, weight: .semibold)).foregroundStyle(colors.text)
        .accessibilityAddTraits(.isHeader)
      Text(message)
        .font(.system(size: 13.5))
        .lineSpacing(4)
        .foregroundStyle(colors.secondary)
        .multilineTextAlignment(.center)
        .padding(.top, 12)
      Button(action: reason == .noHistory ? actions.importHistory : onShowEverything) {
        Text(
          PanelsL10n.string(
            reason == .noHistory ? "Import from Another Browser…" : "Show All History")
        )
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(colors.text)
        .padding(.horizontal, 16)
        .frame(height: 30)
        .background(colors.control, in: Capsule())
        .contentShape(Capsule())
      }
      .buttonStyle(.plain)
      .padding(.top, 22)
      if reason == .noHistory {
        HStack(spacing: 4) {
          Text(kept).foregroundStyle(colors.tertiary)
          Button(action: actions.showSettings) {
            Text(PanelsL10n.string("Change…")).fontWeight(.medium).foregroundStyle(colors.accent)
          }
          .buttonStyle(.plain)
        }
        .font(.system(size: 12))
        .padding(.top, 19)
      }
    }
  }

  private var title: String {
    PanelsL10n.string(reason == .noHistory ? "Your days start here" : "No pages found")
  }

  private var message: String {
    switch reason {
    case .noHistory:
      PanelsL10n.string("Pages you visit appear here, day by day.") + "\n"
        + PanelsL10n.string("Private windows are never included.")
    case .noResults: PanelsL10n.string("Try other words, or fewer filters.")
    case .nothingOlder: PanelsL10n.string("There are no pages from this day or before it.")
    }
  }

  private var kept: String {
    switch keepTime {
    case .threeMonths: PanelsL10n.string("Kept for 3 months.")
    case .oneYear: PanelsL10n.string("Kept for 1 year.")
    case .forever: PanelsL10n.string("Kept forever.")
    }
  }
}
