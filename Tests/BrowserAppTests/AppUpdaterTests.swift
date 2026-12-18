// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import ArcusisBrowser

#if !SHAAR_APPSTORE
  import Sparkle
#endif

#if !SHAAR_APPSTORE
  @Suite @MainActor
  struct AppUpdaterTests {
    @Test func disabledUpdaterCannotCheckForUpdates() {
      let updater = AppUpdater(enabled: false)

      #expect(!updater.canCheckForUpdates)
      updater.checkForUpdates()
      #expect(!updater.canCheckForUpdates)
    }

    @Test func relaunchAndCycleEndCallbacksReachTheHost() {
      var events: [String] = []
      let appUpdater = AppUpdater(
        enabled: false, willRelaunch: { events.append("relaunch") },
        updateCycleEnded: { events.append("ended") })
      // Never started, so it checks nothing and shows nothing.
      let sparkle = SPUUpdater(
        hostBundle: .main, applicationBundle: .main,
        userDriver: SPUStandardUserDriver(hostBundle: .main, delegate: nil), delegate: nil)

      appUpdater.updaterWillRelaunchApplication(sparkle)
      appUpdater.updater(sparkle, didAbortWithError: CocoaError(.userCancelled))
      appUpdater.updater(sparkle, didFinishUpdateCycleFor: .updates, error: nil)

      #expect(events == ["relaunch", "ended", "ended"])
    }
  }
#endif
