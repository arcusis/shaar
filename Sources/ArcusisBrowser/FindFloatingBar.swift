// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI

/// Presentation style for Find in page. Keeping the switch here lets reviewers compare the
/// compact floating glass capsule against the legacy full-width bar in one line.
enum FindPresentationStyle: String, Equatable, Sendable {
  case floatingCapsule
  case legacyBar

  static let current: Self = .floatingCapsule
}

/// Mounts the floating Find capsule over either the single-page surface or the searched split pane.
struct FindFloatingOverlay: View {
  let store: BrowserStore
  var paneTabID: UUID? = nil
  var style: FindPresentationStyle = .current
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  static func visibleFindState(
    store: BrowserStore, paneTabID: UUID? = nil, style: FindPresentationStyle = .current
  ) -> PageFindState? {
    guard style == .floatingCapsule, !store.htmlFullscreenFillsWindow, let find = store.pageFind
    else { return nil }
    if let paneTabID {
      return store.selectedSplit != nil && find.tabID == paneTabID ? find : nil
    }
    return store.selectedSplit == nil ? find : nil
  }

  var body: some View {
    if let find = Self.visibleFindState(store: store, paneTabID: paneTabID, style: style) {
      FindFloatingBar(store: store, state: find)
        .padding(.top, FindFloatingBar.topInset)
        .padding(.trailing, FindFloatingBar.trailingInset)
        .padding(.leading, FindFloatingBar.leadingMinimumInset)
        .transition(
          reduceMotion
            ? .identity
            : .opacity.combined(with: .scale(scale: 0.96, anchor: .topTrailing))
        )
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: find.id)
    }
  }
}

/// Compact 36pt floating glass capsule for Find in page (top-trailing in LTR, top-leading in RTL).
struct FindFloatingBar: View {
  static let barHeight: CGFloat = 36
  static let maxBarWidth: CGFloat = 336
  static let topInset: CGFloat = 12
  static let trailingInset: CGFloat = 14
  static let leadingMinimumInset: CGFloat = 12
  static let overlayAlignment: Alignment = .topTrailing
  static let closeShortcut = PageFindBar.closeShortcut
  static let queryFieldIdentifier = PageFindBar.queryFieldIdentifier

  let store: BrowserStore
  let state: PageFindState
  @Environment(\.colorScheme) private var colorScheme

  static func submitMovesForward(modifiers: NSEvent.ModifierFlags) -> Bool {
    !modifiers.contains(.shift)
  }

  static func compactStatus(for state: PageFindState) -> String {
    if state.query.isEmpty { return "" }
    if state.unavailable { return state.status }
    if let count = state.matchCount, count > 0, state.countsMatches, state.activeMatch > 0 {
      return "\(state.activeMatch) / \(count)"
    }
    return state.status
  }

  var body: some View {
    let prompt = PanelsL10n.string("Find in page")
    let displayedStatus = Self.compactStatus(for: state)
    HStack(spacing: 4) {
      Image(systemName: "magnifyingglass")
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
        .padding(.trailing, 4)

      TextField(
        prompt,
        text: Binding(
          get: { isCurrent ? store.pageFind?.query ?? "" : "" },
          set: { updateQuery($0) })
      )
      .textFieldStyle(.plain)
      .font(.system(size: 13))
      .frame(minWidth: 72, maxWidth: 168)
      .accessibilityLabel(prompt)
      .accessibilityIdentifier(Self.queryFieldIdentifier)
      .background(
        WindowTextFieldFocusAnchor(
          focusRequest: state.focusRequest,
          identifier: Self.queryFieldIdentifier,
          label: prompt,
          canFocus: { [store, state] in PageFindBar.canFocus(store: store, state: state) },
          expectedText: { [store] in store.pageFind?.query ?? "" },
          onSettled: { [store, state] in
            guard state.focusRequest == store.pageFind?.focusRequest else { return }
            store.earlyKeys.deliver { store.keyboardHolder }
          }
        )
      )
      .onSubmit {
        move(forward: Self.submitMovesForward(modifiers: NSApp.currentEvent?.modifierFlags ?? []))
      }
      .onExitCommand { close() }

      if !displayedStatus.isEmpty {
        Text(displayedStatus)
          .font(.system(size: 11.5, weight: .medium).monospacedDigit())
          .foregroundStyle(state.matchCount == 0 && !state.searching ? .primary : .secondary)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
          .padding(.leading, 4)
          .accessibilityLabel(state.status)
          .accessibilityAddTraits(.updatesFrequently)
      }

      Rectangle()
        .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.12))
        .frame(width: 1, height: 16)
        .padding(.horizontal, 4)
        .accessibilityHidden(true)

      FindCapsuleIconButton(
        systemName: "chevron.up",
        accessibilityLabel: PanelsL10n.string("Previous match"),
        helpText: PanelsL10n.string("Previous match (Shift-Command-G)"),
        isDisabled: !state.canMove
      ) {
        move(forward: false)
      }

      FindCapsuleIconButton(
        systemName: "chevron.down",
        accessibilityLabel: PanelsL10n.string("Next match"),
        helpText: PanelsL10n.string("Next match (Command-G)"),
        isDisabled: !state.canMove
      ) {
        move(forward: true)
      }

      FindCapsuleIconButton(
        systemName: "xmark",
        accessibilityLabel: PanelsL10n.string("Done"),
        helpText: PanelsL10n.string("Close find (Escape)"),
        role: .cancel,
        shortcut: Self.closeShortcut
      ) {
        close()
      }
    }
    .padding(.leading, 12)
    .padding(.trailing, 6)
    .frame(height: Self.barHeight)
    .frame(maxWidth: Self.maxBarWidth)
    .fixedSize(horizontal: true, vertical: true)
    .modifier(FindFloatingGlassModifier(colorScheme: colorScheme))
  }

  private var isCurrent: Bool { store.pageFind?.id == state.id && state.matches(store.session) }

  func updateQuery(_ query: String) {
    guard isCurrent else { return }
    store.updatePageFindQuery(query)
  }

  func move(forward: Bool) {
    guard isCurrent else { return }
    store.movePageFind(forward: forward)
  }

  func close() {
    guard isCurrent else { return }
    store.dismissPageFind()
    if state.matches(store.session), store.sheet == nil, !store.commandIsOpen {
      if let privatePage = store.privatePage {
        privatePage.focusPage(state.tabID)
      } else {
        store.engine?.focusPage(state.tabID)
      }
    }
  }
}

private struct FindCapsuleIconButton: View {
  let systemName: String
  let accessibilityLabel: String
  let helpText: String
  var isDisabled = false
  var role: ButtonRole? = nil
  var shortcut: KeyboardShortcut? = nil
  let action: () -> Void

  @State private var isHovered = false

  var body: some View {
    button
      .buttonStyle(.plain)
      .disabled(isDisabled)
      .accessibilityLabel(accessibilityLabel)
      .help(helpText)
      .onHover { inside in isHovered = inside }
  }

  @ViewBuilder
  private var button: some View {
    if let shortcut {
      Button(role: role, action: action) { icon }
        .keyboardShortcut(shortcut)
    } else {
      Button(role: role, action: action) { icon }
    }
  }

  private var icon: some View {
    Image(systemName: systemName)
      .font(.system(size: 11, weight: .semibold))
      .foregroundStyle(isDisabled ? .tertiary : .primary)
      .frame(width: 26, height: 26)
      .background(
        Circle().fill(Color.primary.opacity(!isDisabled && isHovered ? 0.10 : 0))
      )
      .contentShape(Circle())
  }
}

private struct FindFloatingGlassModifier: ViewModifier {
  let colorScheme: ColorScheme

  func body(content: Content) -> some View {
    glass(content)
      .overlay(
        Capsule()
          .strokeBorder(
            Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10), lineWidth: 0.75
          )
          .allowsHitTesting(false)
      )
      .shadow(
        color: .black.opacity(colorScheme == .dark ? 0.42 : 0.14),
        radius: 12, x: 0, y: 4
      )
  }

  @ViewBuilder
  private func glass(_ content: Content) -> some View {
    if #available(macOS 26, *) {
      content.glassEffect(.regular, in: Capsule())
    } else {
      content.background(.regularMaterial, in: Capsule())
    }
  }
}
