// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The Mac App Store build leaves Sparkle out (SHAAR_DISTRIBUTION=appstore), so this file
// compiles to nothing there. See DistributionChannel.
#if !SHAAR_APPSTORE
  import AppKit
  import BrowserCore
  import Foundation
  import Sparkle

  @MainActor
  protocol UpdaterControlling: AnyObject {
    var canCheckForUpdates: Bool { get }
    var automaticallyChecksForUpdates: Bool { get set }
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

    /// Sparkle saves this choice itself.
    var automaticallyChecksForUpdates: Bool {
      get { controller.updater.automaticallyChecksForUpdates }
      set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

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
    private let isAppActive: () -> Bool
    private let isQuittingProvider: () -> Bool
    private let notificationCenter: NotificationCenter
    private var isTerminating = false
    private var activationObserver: NSObjectProtocol?
    private var terminationObserver: NSObjectProtocol?
    private var updateCycleGeneration: UInt64 = 0
    private var deferredUpdateGeneration: UInt64?
    private(set) var browserWindowVisible = false
    private(set) var hasPendingUpdatePresentation = false

    private var isQuitting: Bool {
      isTerminating || isQuittingProvider()
    }

    init(
      enabled: Bool,
      willRelaunch: @escaping () -> Void = {},
      updateCycleEnded: @escaping () -> Void = {},
      controller: (any UpdaterControlling)? = nil,
      isAppActive: @escaping () -> Bool = { NSApp?.isActive ?? false },
      isQuitting: @escaping () -> Bool = { false },
      notificationCenter: NotificationCenter = .default
    ) {
      self.willRelaunch = willRelaunch
      self.updateCycleEnded = updateCycleEnded
      self.controller = controller
      self.isAppActive = isAppActive
      self.isQuittingProvider = isQuitting
      self.notificationCenter = notificationCenter
      super.init()
      terminationObserver = notificationCenter.addObserver(
        forName: NSApplication.willTerminateNotification, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.handleApplicationWillTerminate() }
      }
      if self.controller == nil && enabled {
        self.controller = SparkleUpdaterController(
          updaterDelegate: self, userDriverDelegate: self)
      }
    }

    isolated deinit {
      removeActivationObserver()
      if let terminationObserver {
        notificationCenter.removeObserver(terminationObserver)
      }
    }

    /// Create after the engine's application object exists; Sparkle touches `NSApp`.
    static func forMainBundle(
      willRelaunch: @escaping () -> Void = {},
      updateCycleEnded: @escaping () -> Void = {},
      isQuitting: @escaping () -> Bool = { false }
    ) -> AppUpdater {
      AppUpdater(
        enabled: UpdateFeed.isConfigured(in: Bundle.main.infoDictionary ?? [:]),
        willRelaunch: willRelaunch, updateCycleEnded: updateCycleEnded,
        isQuitting: isQuitting)
    }

    /// Whether this copy updates itself at all. Development builds do not.
    var isAvailable: Bool { controller != nil }

    var canCheckForUpdates: Bool { controller?.canCheckForUpdates ?? false }

    var checksAutomatically: Bool {
      get { controller?.automaticallyChecksForUpdates ?? false }
      set { controller?.automaticallyChecksForUpdates = newValue }
    }

    func checkForUpdates() {
      controller?.checkForUpdates()
    }

    func markBrowserWindowVisible() {
      browserWindowVisible = true
      guard hasPendingUpdatePresentation else { return }
      presentDeferredUpdate()
    }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
      _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
      if !browserWindowVisible {
        deferredUpdateGeneration = updateCycleGeneration
      }
      return browserWindowVisible
    }

    func standardUserDriverWillHandleShowingUpdate(
      _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
      state: SPUUserUpdateState
    ) {
      guard !isQuitting else { return }
      if !handleShowingUpdate {
        guard deferredUpdateGeneration == updateCycleGeneration else { return }
        deferredUpdateGeneration = nil
        if browserWindowVisible {
          presentDeferredUpdate()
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
      clearPendingUpdatePresentation()
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
      invalidatePendingUpdateCycle()
      willRelaunch()
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
      invalidatePendingUpdateCycle()
      updateCycleEnded()
    }

    func updater(
      _ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
      error: (any Error)?
    ) {
      invalidatePendingUpdateCycle()
      updateCycleEnded()
    }

    private func presentDeferredUpdate() {
      guard !isQuitting else {
        clearPendingUpdatePresentation()
        return
      }
      if isAppActive() {
        clearPendingUpdatePresentation()
        controller?.checkForUpdates()
        return
      }
      hasPendingUpdatePresentation = true
      installActivationObserverIfNeeded()
    }

    private func installActivationObserverIfNeeded() {
      guard activationObserver == nil else { return }
      activationObserver = notificationCenter.addObserver(
        forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.handleApplicationDidBecomeActive() }
      }
    }

    private func removeActivationObserver() {
      if let activationObserver {
        notificationCenter.removeObserver(activationObserver)
        self.activationObserver = nil
      }
    }

    private func handleApplicationDidBecomeActive() {
      removeActivationObserver()
      guard hasPendingUpdatePresentation, !isQuitting else {
        hasPendingUpdatePresentation = false
        return
      }
      hasPendingUpdatePresentation = false
      controller?.checkForUpdates()
    }

    private func handleApplicationWillTerminate() {
      isTerminating = true
      invalidatePendingUpdateCycle()
    }

    private func clearPendingUpdatePresentation() {
      hasPendingUpdatePresentation = false
      removeActivationObserver()
    }

    private func invalidatePendingUpdateCycle() {
      updateCycleGeneration &+= 1
      deferredUpdateGeneration = nil
      clearPendingUpdatePresentation()
    }
  }
#endif
