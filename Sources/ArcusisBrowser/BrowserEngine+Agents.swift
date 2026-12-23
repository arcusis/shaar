// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore

// What AI control needs from the pages of a window.
extension BrowserEngine {
  /// Shows the dialog of a page, or keeps it for the agent that works in this tab.
  func offerDialog(_ request: JavaScriptDialogRequest) -> Bool {
    let isShown = store?.requestJavaScriptDialog(request) == true
    #if SHAAR_APPSTORE
      return isShown
    #else
      // The question whether to quit for an update is for the user alone.
      guard !request.isUpdateRelaunch else { return isShown }
      return AgentTabUse.shared.keep(request, isShown: isShown) { [weak self] isAccepted, input in
        self?.answerDialog(request, isAccepted: isAccepted, input: input)
      }
    #endif
  }

  func dialogEnded(_ id: String) {
    #if !SHAAR_APPSTORE
      AgentTabUse.shared.forgetDialog(id)
    #endif
  }

  func isUsedByAgent(_ tab: UUID) -> Bool {
    #if SHAAR_APPSTORE
      return false
    #else
      return AgentTabUse.shared.names[tab] != nil
    #endif
  }

  #if !SHAAR_APPSTORE
    private func answerDialog(
      _ request: JavaScriptDialogRequest, isAccepted: Bool, input: String?
    ) {
      store?.dismissJavaScriptDialog(request.id, leavesPage: isAccepted)
      events.resolveJavaScriptDialog(
        request.id, windowID: windowID, accepted: isAccepted, input: input)
    }

    /// The user comes to a tab that waits with a dialog which no window showed yet.
    func showHiddenDialog(in tab: UUID) {
      guard let request = AgentTabUse.shared.hiddenDialog(in: tab),
        store?.requestJavaScriptDialog(request) == true
      else { return }
      AgentTabUse.shared.dialogIsShown(in: tab)
    }
  #endif
}
