// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// Pane-specific actions for one pane of a split.
struct SplitPaneToolbar: View {
  @Bindable var store: BrowserStore
  let tabID: UUID
  var engine: BrowserEngine? = nil

  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.layoutDirection) private var layoutDirection

  private var isFocused: Bool {
    store.session.selectedSpace.selectedTabID == tabID
  }

  var body: some View {
    HStack(spacing: 2) {
      PageNavigationButtons(store: store, engine: engine, tabID: tabID)
        .controlSize(.small)
      PageAddressField(store: store, tabID: tabID)
        .frame(maxWidth: .infinity, alignment: .leading)
        .layoutPriority(1)
      toolbarButton("plus", label: ShellL10n.string("New Tab in Split")) {
        store.openSplitPane(beside: tabID, edge: physicalRightEdge)
      }
      .disabled(store.selectedSplitIsFull)
      paneMenu
    }
    .padding(.horizontal, 4)
    .frame(height: 30)
    .background(
      SpaceChromeTint(space: store.session.selectedSpace).color(for: colorScheme)
        .opacity(isFocused ? 1 : 0.6)
    )
    .buttonStyle(.plain)
  }

  private var paneMenu: some View {
    Menu {
      Button(ShellL10n.string("New Tab to the Right"), icon: .newTabRight) {
        store.openSplitPane(beside: tabID, edge: physicalRightEdge)
      }
      .disabled(store.selectedSplitIsFull)
      Button(ShellL10n.string("New Tab Below"), icon: .newTabBelow) {
        store.openSplitPane(beside: tabID, edge: .bottom)
      }
      .disabled(store.selectedSplitIsFull)
      Divider()
      Button(ShellL10n.string("Separate from Split"), icon: .separateFromSplit) {
        store.unsplitTab(tabID)
      }
      Button(ShellL10n.string("Close Tab"), icon: .closeTab) { store.closeTab(tabID) }
    } label: {
      Image(systemName: "ellipsis")
        .font(.system(size: 12, weight: .medium))
        .frame(width: 26, height: 26)
        .contentShape(Rectangle())
        .spoken(as: ShellL10n.string("Pane options"))
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .help(ShellL10n.string("Pane options"))
  }

  private var physicalRightEdge: SplitEdge {
    .forPhysicalRight(isRightToLeft: layoutDirection == .rightToLeft)
  }

  private func toolbarButton(
    _ symbol: String, label: String, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 12))
        .frame(width: 26, height: 26)
        .contentShape(Rectangle())
    }
    .help(label)
    .accessibilityLabel(label)
  }
}

/// Arc's split controls: pick an arrangement for the panes of the selected split.
struct SplitLayoutControls: View {
  @Bindable var store: BrowserStore
  let split: BrowserSplit
  @Environment(\.layoutDirection) private var layoutDirection

  static func accessibilityValue(preset: SplitLayoutPreset?, paneCount: Int) -> String {
    let value = ShellL10n.plural("%d tabs", count: paneCount)
    guard let preset else { return value }
    return "\(preset.title), \(value)"
  }

  var body: some View {
    let current = SplitLayoutPreset.matching(split.root)
    Menu {
      ForEach(SplitLayoutPreset.available(paneCount: split.tabIDs.count)) { preset in
        Button {
          store.applySplitLayout(preset)
        } label: {
          Label(preset.title, systemImage: current == preset ? "checkmark" : preset.symbol)
        }
      }
      Divider()
      if let selected = store.session.selectedSpace.selectedTabID {
        Button(ShellL10n.string("New Tab to the Right"), icon: .newTabRight) {
          store.openSplitPane(
            beside: selected,
            edge: .forPhysicalRight(isRightToLeft: layoutDirection == .rightToLeft))
        }
        .disabled(store.selectedSplitIsFull)
        Button(ShellL10n.string("New Tab Below"), icon: .newTabBelow) {
          store.openSplitPane(beside: selected, edge: .bottom)
        }
        .disabled(store.selectedSplitIsFull)
      }
    } label: {
      HStack(spacing: 6) {
        Image(systemName: (current ?? .columns).symbol)
        Text(ShellL10n.plural("%d tabs", count: split.tabIDs.count))
      }
      .spoken(as: ShellL10n.string("Split layout"))
      .font(.system(size: 13))
      .foregroundStyle(.secondary)
      .padding(.horizontal, 10)
      .frame(height: 26)
      .contentShape(Rectangle())
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .help(ShellL10n.string("Split layout"))
    .accessibilityValue(Self.accessibilityValue(preset: current, paneCount: split.tabIDs.count))
  }
}
