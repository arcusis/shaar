// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

struct DevelopmentModeButton: View {
  let engine: BrowserEngine
  var compact = false
  @AppStorage(DevelopmentModePreference.key) private var enabled = true
  @State private var presented: Opened?
  @State private var frame = CGRect.zero

  private struct Opened {
    let model: DeveloperPageModel
    let maxHeight: CGFloat
  }

  static func showsForCurrentPage(engine: BrowserEngine, enabled: Bool) -> Bool {
    guard enabled, let target = engine.siteControlTarget, let store = engine.store else {
      return false
    }
    return engine.selectedDevelopmentPage != nil
      || store.preferences.environmentGroup(for: target) != nil
  }

  var body: some View {
    if Self.showsForCurrentPage(engine: engine, enabled: enabled),
      let target = engine.siteControlTarget, let store = engine.store
    {
      let page = engine.selectedDevelopmentPage ?? DevelopmentPage.detect(url: target.url)
      let active = engine.developerModels[target.tabID]?.hasActiveSimulation == true
      Button {
        if !store.isPrivate {
          store.localhostRadar.refresh(
            session: store.session, history: store.library.history[target.profileID] ?? [])
        }
        presented = Opened(model: engine.developerModel(for: target), maxHeight: roomOnScreen)
      } label: {
        DevelopmentModeLabel(page: page, compact: compact, active: active)
      }
      .buttonStyle(.plain)
      .fixedSize()
      .help(ShellL10n.string("Development page actions"))
      .accessibilityLabel(ShellL10n.string("Development page actions"))
      .accessibilityValue(active ? InspectorToolsL10n.string("Simulations active") : "")
      .accessibilityIdentifier("browser.developmentMode")
      .onGeometryChange(for: CGRect.self) {
        $0.frame(in: .global)
      } action: {
        frame = $0
      }
      .popover(
        isPresented: Binding(
          get: { presented != nil }, set: { if !$0 { presented = nil } })
      ) {
        if let presented, presented.model.target == target {
          LocalhostStudioPopover(
            engine: engine, store: store, model: presented.model, target: target,
            servers: store.isPrivate ? [] : store.localhostRadar.servers,
            maxHeight: presented.maxHeight
          ) {
            engine.reportNotice(ShellL10n.string("Could not complete the site action. Try again."))
          }
          .shellLocalization()
          .onDisappear {
            if !store.commandIsOpen { store.localhostRadar.cancel() }
          }
        }
      }
      .onChange(of: target) { presented = nil }
    }
  }

  private var roomOnScreen: CGFloat {
    guard let window = engine.runtime.window(forID: engine.windowID),
      let content = window.contentView, let screen = window.screen
    else { return .infinity }
    let button = NSRect(
      x: frame.minX, y: content.bounds.height - frame.maxY, width: frame.width,
      height: frame.height)
    return SiteControlsPanel.room(
      beside: window.convertToScreen(button), on: screen.visibleFrame)
  }
}

struct DevelopmentModeLabel: View {
  let page: DevelopmentPage
  var compact = false
  var active = false
  @State private var isHovered = false

  private var backgroundFill: Color {
    if active {
      return Color.accentColor.opacity(isHovered ? 0.18 : 0.12)
    }
    return Color.primary.opacity(isHovered ? 0.06 : 0)
  }

  var body: some View {
    Group {
      if compact {
        Image(systemName: "chevron.left.forwardslash.chevron.right")
          .font(.system(size: 13, weight: .medium))
          .frame(width: 28, height: 28)
          .overlay(alignment: .topTrailing) {
            if active {
              Circle().fill(Color.accentColor).frame(width: 6, height: 6).padding(4)
            }
          }
      } else {
        HStack(spacing: 5) {
          Image(systemName: "chevron.left.forwardslash.chevron.right")
            .font(.system(size: 12, weight: .medium))
          if let framework = page.detectedFramework {
            let label = page.port.map { "\(framework.rawValue) :\($0)" } ?? framework.rawValue
            Text(verbatim: InspectorDetailsL10n.ltr(label)).monospacedDigit().environment(
              \.layoutDirection, .leftToRight)
          } else {
            Text(ShellL10n.string("Dev Mode"))
            if let port = page.port {
              Text(verbatim: InspectorDetailsL10n.ltr(":\(port)")).monospacedDigit().environment(
                \.layoutDirection, .leftToRight)
            }
          }
          if active {
            Circle().fill(Color.accentColor).frame(width: 6, height: 6)
          }
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 8)
        .frame(minWidth: 28, minHeight: 28)
      }
    }
    .foregroundStyle(active ? Color.accentColor : Color.primary)
    .background(backgroundFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
  }
}
