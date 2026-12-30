// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Tells the user that an agent works in a tab.
enum AgentTabSign {
  static let symbol = "sparkles"

  @MainActor
  static func text(for tab: UUID) -> String? {
    #if SHAAR_APPSTORE
      return nil
    #else
      return AgentTabUse.shared.names[tab].map(text(name:))
    #endif
  }

  static func text(name: String) -> String {
    name.isEmpty
      ? ShellL10n.string("An AI agent is using this tab")
      : ShellL10n.format("%@ is using this tab", arguments: [.string(name)])
  }
}

/// Lets the user take a tab back from agents, and give it to them again.
struct AgentTabMenu: View {
  let tabID: UUID

  var body: some View {
    #if !SHAAR_APPSTORE
      let use = AgentTabUse.shared
      if use.stopped.contains(tabID) {
        Button(ShellL10n.string("Let AI use this tab again"), icon: .agentAllow) {
          use.allow(tabID)
        }
      } else if use.names[tabID] != nil {
        Button(ShellL10n.string("Stop AI in this tab"), icon: .agentStop) {
          use.stop(tabID)
        }
      }
    #endif
  }
}
