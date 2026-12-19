// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The Mac App Store build leaves Sparkle out (SHAAR_DISTRIBUTION=appstore), so this file
// compiles to nothing there. See DistributionChannel.
#if !SHAAR_APPSTORE
  import BrowserCore
  import Foundation
  import Sparkle

  @MainActor
  protocol UpdaterControlling: AnyObject {
    var canCheckForUpdates: Bool { get }
    func checkForUpdates()
  }

  @MainActor
  private final class SparkleUpdaterController: UpdaterControlling {
    private let controller: SPUStandardUpdaterController

    init(
      updaterDelegate: SPUUpdaterDelegate,
      userDriverDelegate: SPUStandardUserDriverDelegate
    ) {
      controller = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: updaterDelegate,
        userDriverDelegate: userDriverDelegate)
    }

    var canCheckForUpdates: Bool { controller.updater.canCheckForUpdates }

    func checkForUpdates() {
      controller.checkForUpdates(nil)
    }
  }

  /// Wraps Sparkle so only bundles built with an update feed check for updates.
  @MainActor
  final class AppUpdater: NSObject, SPUUpdaterDelegate,
    @preconcurrency SPUStandardUserDriverDelegate
  {
    private var controller: (any UpdaterControlling)?
    private let willRelaunch: () -> Void
    private let updateCycleEnded: () -> Void
    private(set) var browserWindowVisible = false
    private(set) var hasPendingUpdatePresentation = false

    init(
      enabled: Bool,
      willRelaunch: @escaping () -> Void = {},
      updateCycleEnded: @escaping () -> Void = {},
      controller: (any UpdaterControlling)? = nil
    ) {
      self.willRelaunch = willRelaunch
      self.updateCycleEnded = updateCycleEnded
      self.controller = controller
      super.init()
      if self.controller == nil && enabled {
        self.controller = SparkleUpdaterController(
          updaterDelegate: self, userDriverDelegate: self)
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

    var canCheckForUpdates: Bool { controller?.canCheckForUpdates ?? false }

    func checkForUpdates() {
      controller?.checkForUpdates()
    }

    func markBrowserWindowVisible() {
      browserWindowVisible = true
      guard hasPendingUpdatePresentation else { return }
      hasPendingUpdatePresentation = false
      controller?.checkForUpdates()
    }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
      _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
      browserWindowVisible
    }

    func standardUserDriverWillHandleShowingUpdate(
      _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
      state: SPUUserUpdateState
    ) {
      if !handleShowingUpdate {
        if browserWindowVisible {
          hasPendingUpdatePresentation = false
          controller?.checkForUpdates()
        } else {
          hasPendingUpdatePresentation = true
        }
        return
      }
      if !browserWindowVisible {
        hasPendingUpdatePresentation = true
      }
    }

    func standardUserDriverWillFinishUpdateSession() {
      hasPendingUpdatePresentation = false
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
      hasPendingUpdatePresentation = false
      willRelaunch()
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
      hasPendingUpdatePresentation = false
      updateCycleEnded()
    }

    func updater(
      _ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
      error: (any Error)?
    ) {
      hasPendingUpdatePresentation = false
      updateCycleEnded()
    }
  }
#endif
