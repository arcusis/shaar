// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

extension NativeBrowserHost {
  func installAgentHost(presentsWindows: Bool) {
    #if !SHAAR_APPSTORE
      let driver = RuntimeAgentAutomationDriver(runtime: events.runtime)
      let host = AgentBrowserHost(
        events: events,
        workspace: workspace,
        presentsWindows: presentsWindows,
        automationDriver: driver)
      agentHost = host

      let previousWindowRequest = events.onWindowRequest
      events.onWindowRequest = { [weak self, weak host] profileID, type, userGesture in
        if let host,
          host.shouldBlockWindowRequest(
            profileID: profileID,
            type: type,
            userGesture: userGesture,
            activeUserProfileID: self?.activeContext?.store.session.selectedSpace.profileID)
        {
          return nil
        }
        return previousWindowRequest?(profileID, type, userGesture)
      }

      let previousWindowShow = events.onWindowShowRequest
      events.onWindowShowRequest = { [weak host] windowID, active in
        if host?.handleWindowShowRequest(windowID, active: active) == true {
          return
        }
        previousWindowShow?(windowID, active)
      }

      let previousNewTabAdopt = events.onNewTabWillAdopt
      events.onNewTabWillAdopt = { [weak host] tabID, profileID, openerID in
        if host?.handleNewTabWillAdopt(tabID: tabID, profileID: profileID, openerID: openerID)
          == true
        {
          return
        }
        previousNewTabAdopt?(tabID, profileID, openerID)
      }
    #endif
  }

  func teardownAgentHost() {
    #if !SHAAR_APPSTORE
      agentHost?.detach()
      agentHost = nil
    #endif
  }

  func prepareAgentHostForProfileDeletion(_ profileID: UUID) async {
    #if !SHAAR_APPSTORE
      await agentHost?.prepareForProfileDeletion(profileID)
    #endif
  }

  func finishAgentHostProfileDeletion(_ profileID: UUID, deleted: Bool) {
    #if !SHAAR_APPSTORE
      agentHost?.finishProfileDeletion(profileID, deleted: deleted)
    #endif
  }
}
