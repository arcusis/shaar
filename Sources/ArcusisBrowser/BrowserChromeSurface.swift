// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

#if DEBUG
  struct BrowserChromeControlCountPreferenceKey: PreferenceKey {
    static let defaultValue: [String: Int] = [:]

    static func reduce(value: inout [String: Int], nextValue: () -> [String: Int]) {
      for (identifier, count) in nextValue() {
        value[identifier, default: 0] += count
      }
    }
  }
#endif

extension View {
  func browserChromeControl(_ identifier: String) -> some View {
    #if DEBUG
      accessibilityIdentifier(identifier)
        .preference(key: BrowserChromeControlCountPreferenceKey.self, value: [identifier: 1])
    #else
      accessibilityIdentifier(identifier)
    #endif
  }
}

struct BrowserChromeAccessibilityOverrides {
  #if DEBUG
    var reduceTransparency: Bool?
    var reduceMotion: Bool?

    func reduceMotionEnabled(systemSetting: Bool) -> Bool {
      systemSetting || reduceMotion == true
    }
  #else
    init(reduceTransparency: Bool? = nil, reduceMotion: Bool? = nil) {}

    var reduceTransparency: Bool? { nil }
    var reduceMotion: Bool? { nil }

    func reduceMotionEnabled(systemSetting: Bool) -> Bool {
      systemSetting
    }
  #endif
}

#if DEBUG
  private struct BrowserChromeAccessibilityOverridesKey: EnvironmentKey {
    static let defaultValue = BrowserChromeAccessibilityOverrides()
  }

  extension EnvironmentValues {
    var browserChromeAccessibilityOverrides: BrowserChromeAccessibilityOverrides {
      get { self[BrowserChromeAccessibilityOverridesKey.self] }
      set { self[BrowserChromeAccessibilityOverridesKey.self] = newValue }
    }
  }
#else
  extension EnvironmentValues {
    var browserChromeAccessibilityOverrides: BrowserChromeAccessibilityOverrides {
      get { BrowserChromeAccessibilityOverrides() }
      set {}
    }
  }
#endif

struct BrowserChromeSurface: View {
  @Bindable var store: BrowserStore
  let engine: BrowserEngine?
  /// Set when the row shares the window titlebar with the traffic lights; nil keeps it inside
  /// the page card.
  var titlebar: TitlebarInsets? = nil
  /// Shows only the address, capture state and site controls, like Chromium's popup windows.
  var isCompact = false
  @State private var narrow = false

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.layoutDirection) private var layoutDirection
  #if DEBUG
    @Environment(\.browserChromeAccessibilityOverrides) private var accessibilityOverrides
  #endif

  private static let edgePadding: CGFloat = 6

  private var reduceMotionEnabled: Bool {
    #if DEBUG
      accessibilityOverrides.reduceMotionEnabled(systemSetting: reduceMotion)
    #else
      reduceMotion
    #endif
  }

  var body: some View {
    let isRightToLeft = layoutDirection == .rightToLeft
    HStack(spacing: 0) {
      WindowDragRegion()
        .frame(width: Self.edgePadding + (titlebar?.leading(isRightToLeft: isRightToLeft) ?? 0))
      controls
        .focusSection()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ShellL10n.string("Browser toolbar"))
        .accessibilityAddTraits(.isHeader)
      WindowDragRegion()
        .frame(width: Self.edgePadding + (titlebar?.trailing(isRightToLeft: isRightToLeft) ?? 0))
    }
    .frame(height: titlebar == nil ? BrowserChromeLayout.toolbarRowHeight : nil)
    .onGeometryChange(for: Bool.self) {
      $0.size.width < 600
    } action: {
      narrow = $0
    }
    .background(SpaceChromeTint(space: store.session.selectedSpace).color(for: colorScheme))
    .animation(
      reduceMotionEnabled ? nil : .easeOut(duration: 0.18),
      value: SpaceChromeTint(space: store.session.selectedSpace)
    )
    .buttonStyle(.plain)
  }

  private var controls: some View {
    HStack(spacing: 4) {
      if !isCompact, titlebar != nil || !store.sidebarIsVisible {
        chromeButton("sidebar.leading", label: sidebarToggleLabel) {
          store.sidebarIsVisible.toggle()
        }
      }
      if !isCompact, store.selectedSplit == nil {
        PageNavigationButtons(store: store, engine: engine)
      }
      if store.isPrivate {
        Label(ShellL10n.string("Private browsing"), systemImage: "eye.slash.fill")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(.purple)
          .spoken(as: ShellL10n.string("Private browsing"))
          .accessibilityIdentifier("browser.private.marker")
      }
      if let split = store.selectedSplit {
        SplitLayoutControls(store: store, split: split)
      }
      WindowDragRegion()
        .frame(minWidth: 8, maxWidth: .infinity, maxHeight: .infinity)
      if store.selectedSplit == nil {
        HStack(spacing: 4) {
          address
            // A long development URL can fill the address button. Keep both margins draggable
            // even when the text truncates, in either layout direction.
            .padding(.horizontal, titlebar == nil ? 0 : Self.edgePadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Only the space around the address should drag, leaving Share outside the region.
            .background { WindowDragRegion() }
          shareButton
        }
        .frame(maxWidth: 520, maxHeight: .infinity)
        .layoutPriority(1)
        WindowDragRegion()
          .frame(minWidth: 8, maxWidth: .infinity, maxHeight: .infinity)
      } else {
        shareButton
      }
      // The address and the pinned extensions share the room that is left.
      pageActions
        .layoutPriority(1)
    }
  }

  @ViewBuilder private var shareButton: some View {
    if !isCompact && !store.isPrivate {
      chromeButton("square.and.arrow.up", label: ShellL10n.string("Share Page…")) {
        store.sharePage()
      }
      .disabled(store.pageShare() == nil)
      .browserChromeControl("browser.chrome.share")
      .background { WebShareAnchorView(anchor: store.pageShareAnchor).allowsHitTesting(false) }
    }
  }

  @ViewBuilder private var address: some View {
    if store.showsHistoryPage {
      Label(ShellL10n.string("History"), systemImage: "clock")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .spoken(as: ShellL10n.string("History"))
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("browser.chrome.history")
    } else {
      PageAddressField(store: store)
    }
  }

  private var sidebarToggleLabel: String {
    store.sidebarIsVisible
      ? ShellL10n.string("Hide sidebar (Command-S)") : ShellL10n.string("Show sidebar (Command-S)")
  }

  @ViewBuilder
  private var pageActions: some View {
    if let engine {
      HStack(spacing: 4) {
        MediaCaptureIndicator(store: store, engine: engine)
          .fixedSize()
        if !isCompact && !narrow { DeveloperSimulationBadge(engine: engine) }
        DevelopmentModeButton(engine: engine, compact: isCompact || narrow)
        SiteControlsButton(engine: engine, store: store)
          .disabled(store.showsHistoryPage)
        if !isCompact {
          ExtensionToolbar(engine: engine, store: store)
        }
      }
    } else if let page = store.privatePage {
      PrivateSiteControlsButton(store: store, runtime: page.runtime)
    }
  }

  private func chromeButton(
    _ symbol: String, label: String, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 13, weight: .medium))
        .frame(width: 28, height: 28)
        .contentShape(Rectangle())
    }
    .help(label)
    .accessibilityLabel(label)
  }
}
