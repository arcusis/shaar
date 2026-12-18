// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The Mac App Store build leaves Sparkle out (SHAAR_DISTRIBUTION=appstore), so this file
// compiles to nothing there. See DistributionChannel.
#if !SHAAR_APPSTORE
  import BrowserCore
  import Foundation
  import Sparkle

  /// Wraps Sparkle so only bundles built with an update feed check for updates.
  @MainActor
  final class AppUpdater: NSObject, SPUUpdaterDelegate {
    private var controller: SPUStandardUpdaterController?
    private let willRelaunch: () -> Void
    private let updateCycleEnded: () -> Void

    init(
      enabled: Bool, willRelaunch: @escaping () -> Void = {},
      updateCycleEnded: @escaping () -> Void = {}
    ) {
      self.willRelaunch = willRelaunch
      self.updateCycleEnded = updateCycleEnded
      controller = nil
      super.init()
      if enabled {
        controller = SPUStandardUpdaterController(
          startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
      }
    }

    /// Create after the engine's application object exists; Sparkle touches `NSApp`.
    static func forMainBundle(
      willRelaunch: @escaping () -> Void = {}, updateCycleEnded: @escaping () -> Void = {}
    ) -> AppUpdater {
      AppUpdater(
        enabled: UpdateFeed.isConfigured(in: Bundle.main.infoDictionary ?? [:]),
        willRelaunch: willRelaunch, updateCycleEnded: updateCycleEnded)
    }

    var canCheckForUpdates: Bool { controller?.updater.canCheckForUpdates ?? false }

    func checkForUpdates() {
      controller?.checkForUpdates(nil)
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
      willRelaunch()
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
      updateCycleEnded()
    }

    func updater(
      _ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
      error: (any Error)?
    ) {
      updateCycleEnded()
    }
  }
#endif
