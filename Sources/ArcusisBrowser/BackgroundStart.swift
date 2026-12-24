// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

#if !SHAAR_APPSTORE
  import ShaarAgentProtocol
#endif

/// A start for an AI agent, while the user works in another program.
enum BackgroundStart {
  static let isThisOne: Bool = {
    #if SHAAR_APPSTORE
      false
    #else
      ProcessInfo.processInfo.arguments.contains(AgentStart.argument)
    #endif
  }()
}
