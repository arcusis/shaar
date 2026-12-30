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

extension View {
  /// Mounts the floating Find capsule above a page surface, measuring pane size without adding a
  /// hit-testing GeometryReader over the web view.
  func floatingFindOverlay(store: BrowserStore, paneTabID: UUID? = nil) -> some View {
    modifier(FindFloatingOverlayModifier(store: store, paneTabID: paneTabID))
  }
}

private struct FindFloatingOverlayModifier: ViewModifier {
  let store: BrowserStore
  var paneTabID: UUID? = nil
  @State private var paneSize: CGSize = .zero
  @Environment(\.layoutDirection) private var layoutDirection

  func body(content: Content) -> some View {
    let visible = FindFloatingOverlay.visibleFindState(store: store, paneTabID: paneTabID)
    let availableWidth = paneSize.width > 0 ? paneSize.width : nil
    let capsuleWidth = FindFloatingBar.effectiveMaxWidth(forAvailableWidth: availableWidth)
    let alignment = FindFloatingBar.resolvedAlignment(
      for: visible?.activeMatchRect,
      in: paneSize,
      capsuleWidth: capsuleWidth,
      layoutDirection: layoutDirection
    )
    content
      .onGeometryChange(for: CGSize.self, of: { $0.size }) { paneSize = $0 }
      .overlay(alignment: alignment) {
        FindFloatingOverlay(
          store: store,
          paneTabID: paneTabID,
          availableWidth: availableWidth,
          alignment: alignment
        )
      }
  }
}

/// Mounts the floating Find capsule over either the single-page surface or the searched split pane.
struct FindFloatingOverlay: View {
  let store: BrowserStore
  var paneTabID: UUID? = nil
  var style: FindPresentationStyle = .current
  var availableWidth: CGFloat? = nil
  var alignment: Alignment = FindFloatingBar.overlayAlignment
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

  private var scaleAnchor: UnitPoint {
    switch alignment {
    case .topLeading: .topLeading
    case .bottomTrailing: .bottomTrailing
    default: .topTrailing
    }
  }

  var body: some View {
    if let find = Self.visibleFindState(store: store, paneTabID: paneTabID, style: style) {
      let isLeading = alignment == .topLeading
      let isBottom = alignment == .bottomTrailing
      FindFloatingBar(store: store, state: find, availableWidth: availableWidth)
        .padding(.top, isBottom ? 0 : FindFloatingBar.topInset)
        .padding(.bottom, isBottom ? FindFloatingBar.topInset : 0)
        .padding(
          .trailing, isLeading ? FindFloatingBar.leadingMinimumInset : FindFloatingBar.trailingInset
        )
        .padding(
          .leading, isLeading ? FindFloatingBar.trailingInset : FindFloatingBar.leadingMinimumInset
        )
        .transition(
          reduceMotion
            ? .identity
            : .opacity.combined(with: .scale(scale: 0.96, anchor: scaleAnchor))
        )
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: find.id)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: alignment == .topTrailing)
    }
  }
}

/// Compact 36pt floating glass capsule for Find in page (top-trailing in LTR, top-leading in RTL).
struct FindFloatingBar: View {
  static let barHeight: CGFloat = 36
  static let maxBarWidth: CGFloat = 336
  static let narrowThreshold: CGFloat = 290
  static let topInset: CGFloat = 12
  static let trailingInset: CGFloat = 14
  static let leadingMinimumInset: CGFloat = 12
  static let occlusionMargin: CGFloat = 8
  static let overlayAlignment: Alignment = .topTrailing
  static let closeShortcut = PageFindBar.closeShortcut
  static let queryFieldIdentifier = PageFindBar.queryFieldIdentifier

  let store: BrowserStore
  let state: PageFindState
  var availableWidth: CGFloat? = nil
  @Environment(\.colorScheme) private var colorScheme

  static func effectiveMaxWidth(forAvailableWidth availableWidth: CGFloat?) -> CGFloat {
    guard let availableWidth, availableWidth > 0 else { return maxBarWidth }
    let horizontalInsets = leadingMinimumInset + trailingInset
    return max(0, min(maxBarWidth, availableWidth - horizontalInsets))
  }

  static func capsuleFrame(
    in paneSize: CGSize,
    alignment: Alignment,
    capsuleWidth: CGFloat,
    layoutDirection: LayoutDirection = .leftToRight
  ) -> CGRect {
    let width = min(capsuleWidth, max(0, paneSize.width - leadingMinimumInset - trailingInset))
    let placedOnRight: Bool
    if alignment == .topLeading {
      placedOnRight = layoutDirection == .rightToLeft
    } else {
      placedOnRight = layoutDirection == .leftToRight
    }
    let x = placedOnRight ? max(0, paneSize.width - trailingInset - width) : trailingInset
    let y =
      alignment == .bottomTrailing
      ? max(0, paneSize.height - topInset - barHeight)
      : topInset
    return CGRect(x: x, y: y, width: width, height: barHeight)
  }

  static func resolvedAlignment(
    for activeMatchRect: CGRect?,
    in paneSize: CGSize,
    capsuleWidth: CGFloat,
    layoutDirection: LayoutDirection = .leftToRight
  ) -> Alignment {
    guard let matchRect = activeMatchRect, !matchRect.isEmpty,
      paneSize.width > 0, paneSize.height > 0
    else { return overlayAlignment }
    let topTrailing = capsuleFrame(
      in: paneSize, alignment: .topTrailing, capsuleWidth: capsuleWidth,
      layoutDirection: layoutDirection
    ).insetBy(dx: -occlusionMargin, dy: -occlusionMargin)
    if !topTrailing.intersects(matchRect) {
      return .topTrailing
    }
    let topLeading = capsuleFrame(
      in: paneSize, alignment: .topLeading, capsuleWidth: capsuleWidth,
      layoutDirection: layoutDirection
    ).insetBy(dx: -occlusionMargin, dy: -occlusionMargin)
    if !topLeading.intersects(matchRect) {
      return .topLeading
    }
    return .bottomTrailing
  }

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
    let maxWidth = Self.effectiveMaxWidth(forAvailableWidth: availableWidth)
    let isCompact = maxWidth < Self.narrowThreshold
    HStack(spacing: isCompact ? 2 : 4) {
      Image(systemName: "magnifyingglass")
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
        .padding(.trailing, isCompact ? 2 : 4)

      TextField(
        prompt,
        text: Binding(
          get: { isCurrent ? store.pageFind?.query ?? "" : "" },
          set: { updateQuery($0) })
      )
      .textFieldStyle(.plain)
      .font(.system(size: 13))
      .frame(minWidth: 44, idealWidth: isCompact ? 96 : 148, maxWidth: 168)
      .layoutPriority(0)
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
          .layoutPriority(1)
          .padding(.leading, isCompact ? 2 : 4)
          .accessibilityLabel(state.status)
          .accessibilityAddTraits(.updatesFrequently)
      }

      Rectangle()
        .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.12))
        .frame(width: 1, height: 16)
        .padding(.horizontal, isCompact ? 2 : 4)
        .accessibilityHidden(true)

      FindCapsuleIconButton(
        systemName: "chevron.up",
        accessibilityLabel: PanelsL10n.string("Previous match"),
        helpText: PanelsL10n.string("Previous match (Shift-Command-G)"),
        isDisabled: !state.canMove
      ) {
        move(forward: false)
      }
      .layoutPriority(1)

      FindCapsuleIconButton(
        systemName: "chevron.down",
        accessibilityLabel: PanelsL10n.string("Next match"),
        helpText: PanelsL10n.string("Next match (Command-G)"),
        isDisabled: !state.canMove
      ) {
        move(forward: true)
      }
      .layoutPriority(1)

      FindCapsuleIconButton(
        systemName: "xmark",
        accessibilityLabel: PanelsL10n.string("Done"),
        helpText: PanelsL10n.string("Close find (Escape)"),
        role: .cancel,
        shortcut: Self.closeShortcut
      ) {
        close()
      }
      .layoutPriority(1)
    }
    .padding(.leading, isCompact ? 8 : 12)
    .padding(.trailing, isCompact ? 4 : 6)
    .frame(height: Self.barHeight)
    .frame(maxWidth: maxWidth)
    .fixedSize(horizontal: false, vertical: true)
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
