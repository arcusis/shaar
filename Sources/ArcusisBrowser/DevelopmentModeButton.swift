// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

struct DevelopmentModeButton: View {
  let engine: BrowserEngine
  var compact = false
  @AppStorage(DevelopmentModePreference.key) private var enabled = true
  @State private var presented: DeveloperPageModel?

  var body: some View {
    if enabled, let target = engine.siteControlTarget, let store = engine.store,
      engine.selectedDevelopmentPage != nil
        || store.preferences.environmentGroup(for: target) != nil
    {
      let page = engine.selectedDevelopmentPage ?? DevelopmentPage.detect(url: target.url)
      let active = engine.developerModels[target.tabID]?.hasActiveSimulation == true
      Button {
        if !store.isPrivate {
          store.localhostRadar.refresh(
            session: store.session, history: store.library.history[target.profileID] ?? [])
        }
        presented = engine.developerModel(for: target)
      } label: {
        DevelopmentModeLabel(page: page, compact: compact, active: active)
      }
      .buttonStyle(.plain)
      .fixedSize()
      .help(ShellL10n.string("Development page actions"))
      .accessibilityLabel(ShellL10n.string("Development page actions"))
      .accessibilityValue(active ? InspectorToolsL10n.string("Simulations active") : "")
      .accessibilityIdentifier("browser.developmentMode")
      .popover(
        isPresented: Binding(
          get: { presented != nil }, set: { if !$0 { presented = nil } })
      ) {
        if let presented, presented.target == target {
          LocalhostStudioPopover(
            engine: engine, store: store, model: presented, target: target,
            servers: store.isPrivate ? [] : store.localhostRadar.servers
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
}

struct DevelopmentModeLabel: View {
  let page: DevelopmentPage
  var compact = false
  var active = false

  var body: some View {
    HStack(spacing: 3) {
      Image(systemName: "chevron.left.forwardslash.chevron.right")
      if !compact {
        if let framework = page.detectedFramework {
          let label = page.port.map { "\(framework.rawValue):\($0)" } ?? framework.rawValue
          Text(verbatim: label).monospacedDigit().environment(\.layoutDirection, .leftToRight)
        } else {
          Text(ShellL10n.string("Dev Mode"))
          if let port = page.port {
            Text(verbatim: ":\(port)").monospacedDigit().environment(
              \.layoutDirection, .leftToRight)
          }
        }
      }
    }
    .font(.system(size: 11, weight: .semibold))
    .foregroundStyle(.primary)
    .padding(.horizontal, 7)
    .frame(height: 28)
    .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
    .overlay(Capsule().strokeBorder(.primary.opacity(0.12)))
    .overlay(alignment: .topTrailing) {
      if active { Circle().fill(Color.accentColor).frame(width: 7, height: 7).padding(1) }
    }
  }
}
