// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Testing

@testable import ArcusisBrowser

#if !SHAAR_APPSTORE
  @Suite @MainActor
  struct AppUpdaterTests {
    @Test func disabledUpdaterCannotCheckForUpdates() {
      let updater = AppUpdater(enabled: false)

      #expect(!updater.canCheckForUpdates)
      updater.checkForUpdates()
      #expect(!updater.canCheckForUpdates)
    }
  }
#endif
