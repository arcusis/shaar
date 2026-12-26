// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import ChromiumBridge
  import Foundation
  import Sparkle
  import Testing

  @testable import ArcusisBrowser

  @Suite @MainActor struct AppUpdaterTests {
    @Test func disabledUpdaterCannotCheckForUpdates() {
      let updater = AppUpdater(enabled: false)

      #expect(!updater.canCheckForUpdates)
      updater.checkForUpdates()
      #expect(!updater.canCheckForUpdates)
    }

    @Test func theChoiceToCheckAutomaticallyIsSparkles() {
      let controller = FakeUpdaterController()
      let updater = AppUpdater(
        enabled: false, controller: controller, notificationCenter: NotificationCenter())
      #expect(updater.isAvailable && !updater.checksAutomatically)
      updater.checksAutomatically = true
      #expect(controller.automaticallyChecksForUpdates && updater.checksAutomatically)

      let none = AppUpdater(enabled: false)
      none.checksAutomatically = true
      #expect(!none.isAvailable && !none.checksAutomatically)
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

    @Test func scheduledUpdateBeforeRevealWaitsAndPresentsOnceVisible() throws {
      let controller = FakeUpdaterController()
      let updater = AppUpdater(
        enabled: false, controller: controller, isAppActive: { true },
        notificationCenter: NotificationCenter())
      let item = SUAppcastItem.empty()
      let state = try makeUserUpdateState(stage: .notDownloaded, userInitiated: false)

      #expect(
        !updater.standardUserDriverShouldHandleShowingScheduledUpdate(
          item, andInImmediateFocus: true))
      updater.standardUserDriverWillHandleShowingUpdate(false, forUpdate: item, state: state)
      #expect(controller.checkCount == 0)
      #expect(updater.hasPendingUpdatePresentation)

      updater.markBrowserWindowVisible()
      #expect(controller.checkCount == 1)
      #expect(!updater.hasPendingUpdatePresentation)

      // Calling reveal again is idempotent and does not trigger another check.
      updater.markBrowserWindowVisible()
      #expect(controller.checkCount == 1)
    }

    @Test func asyncWillHandleAfterRevealImmediatelyPresentsDeferredUpdate() throws {
      let controller = FakeUpdaterController()
      let updater = AppUpdater(
        enabled: false, controller: controller, isAppActive: { true },
        notificationCenter: NotificationCenter())
      let item = SUAppcastItem.empty()
      let state = try makeUserUpdateState(stage: .notDownloaded, userInitiated: false)

      // ShouldHandle ran while hidden, reveal completed before Sparkle's queued WillHandle.
      #expect(
        !updater.standardUserDriverShouldHandleShowingScheduledUpdate(
          item, andInImmediateFocus: true))
      updater.markBrowserWindowVisible()
      #expect(controller.checkCount == 0)

      updater.standardUserDriverWillHandleShowingUpdate(false, forUpdate: item, state: state)
      #expect(controller.checkCount == 1)
      #expect(!updater.hasPendingUpdatePresentation)
    }

    @Test func manualUpdateDuringSplashRefocusesAfterReveal() throws {
      let controller = FakeUpdaterController()
      let updater = AppUpdater(
        enabled: false, controller: controller, isAppActive: { true },
        notificationCenter: NotificationCenter())
      let item = SUAppcastItem.empty()
      let state = try makeUserUpdateState(stage: .notDownloaded, userInitiated: true)

      updater.standardUserDriverWillHandleShowingUpdate(true, forUpdate: item, state: state)
      #expect(updater.hasPendingUpdatePresentation)
      #expect(controller.checkCount == 0)

      updater.markBrowserWindowVisible()
      #expect(controller.checkCount == 1)
      #expect(!updater.hasPendingUpdatePresentation)
    }

    @Test func finishedUpdateSessionClearsPendingFlagBeforeReveal() throws {
      let controller = FakeUpdaterController()
      let updater = AppUpdater(
        enabled: false, controller: controller, isAppActive: { true },
        notificationCenter: NotificationCenter())
      let item = SUAppcastItem.empty()
      let state = try makeUserUpdateState(stage: .notDownloaded, userInitiated: true)

      updater.standardUserDriverWillHandleShowingUpdate(true, forUpdate: item, state: state)
      #expect(updater.hasPendingUpdatePresentation)

      updater.standardUserDriverWillFinishUpdateSession()
      #expect(!updater.hasPendingUpdatePresentation)

      updater.markBrowserWindowVisible()
      #expect(controller.checkCount == 0)
    }

    @Test func scheduledUpdateAfterRevealIsHandledImmediately() {
      let controller = FakeUpdaterController()
      let updater = AppUpdater(
        enabled: false, controller: controller, isAppActive: { true },
        notificationCenter: NotificationCenter())
      let item = SUAppcastItem.empty()

      updater.markBrowserWindowVisible()
      #expect(
        updater.standardUserDriverShouldHandleShowingScheduledUpdate(
          item, andInImmediateFocus: true))
      #expect(controller.checkCount == 0)
    }

    @Test func revealWhileInactiveDefersCheckUntilAppBecomesActive() throws {
      let controller = FakeUpdaterController()
      let center = NotificationCenter()
      var appActive = false
      let updater = AppUpdater(
        enabled: false, controller: controller, isAppActive: { appActive },
        notificationCenter: center)
      let item = SUAppcastItem.empty()
      let state = try makeUserUpdateState(stage: .notDownloaded, userInitiated: false)

      #expect(
        !updater.standardUserDriverShouldHandleShowingScheduledUpdate(
          item, andInImmediateFocus: true))
      updater.standardUserDriverWillHandleShowingUpdate(false, forUpdate: item, state: state)
      #expect(updater.hasPendingUpdatePresentation)

      updater.markBrowserWindowVisible()
      #expect(controller.checkCount == 0)
      #expect(updater.hasPendingUpdatePresentation)

      appActive = true
      center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
      #expect(controller.checkCount == 1)
      #expect(!updater.hasPendingUpdatePresentation)

      // Observer is removed after firing once.
      center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
      #expect(controller.checkCount == 1)
    }

    @Test func asyncWillHandleIgnoredWhenQuitting() throws {
      let controller = FakeUpdaterController()
      var quitting = false
      let updater = AppUpdater(
        enabled: false, controller: controller, isAppActive: { true }, isQuitting: { quitting },
        notificationCenter: NotificationCenter())
      let item = SUAppcastItem.empty()
      let state = try makeUserUpdateState(stage: .notDownloaded, userInitiated: false)

      #expect(
        !updater.standardUserDriverShouldHandleShowingScheduledUpdate(
          item, andInImmediateFocus: true))
      updater.markBrowserWindowVisible()
      quitting = true

      updater.standardUserDriverWillHandleShowingUpdate(false, forUpdate: item, state: state)
      #expect(controller.checkCount == 0)
      #expect(!updater.hasPendingUpdatePresentation)
    }

    @Test func asyncWillHandleIgnoredAfterDidAbortWithError() throws {
      let controller = FakeUpdaterController()
      let updater = AppUpdater(
        enabled: false, controller: controller, isAppActive: { true },
        notificationCenter: NotificationCenter())
      let sparkle = SPUUpdater(
        hostBundle: .main, applicationBundle: .main,
        userDriver: SPUStandardUserDriver(hostBundle: .main, delegate: nil), delegate: nil)
      let item = SUAppcastItem.empty()
      let state = try makeUserUpdateState(stage: .notDownloaded, userInitiated: false)

      #expect(
        !updater.standardUserDriverShouldHandleShowingScheduledUpdate(
          item, andInImmediateFocus: true))
      updater.markBrowserWindowVisible()
      updater.updater(sparkle, didAbortWithError: CocoaError(.userCancelled))

      updater.standardUserDriverWillHandleShowingUpdate(false, forUpdate: item, state: state)
      #expect(controller.checkCount == 0)
      #expect(!updater.hasPendingUpdatePresentation)
    }

    @Test func asyncWillHandleIgnoredAfterDidFinishUpdateCycle() throws {
      let controller = FakeUpdaterController()
      let updater = AppUpdater(
        enabled: false, controller: controller, isAppActive: { true },
        notificationCenter: NotificationCenter())
      let sparkle = SPUUpdater(
        hostBundle: .main, applicationBundle: .main,
        userDriver: SPUStandardUserDriver(hostBundle: .main, delegate: nil), delegate: nil)
      let item = SUAppcastItem.empty()
      let state = try makeUserUpdateState(stage: .notDownloaded, userInitiated: false)

      #expect(
        !updater.standardUserDriverShouldHandleShowingScheduledUpdate(
          item, andInImmediateFocus: true))
      updater.markBrowserWindowVisible()
      updater.updater(sparkle, didFinishUpdateCycleFor: .updates, error: nil)

      updater.standardUserDriverWillHandleShowingUpdate(false, forUpdate: item, state: state)
      #expect(controller.checkCount == 0)
      #expect(!updater.hasPendingUpdatePresentation)
    }

    @Test func controllerForwardsCanCheckAndCheckForUpdates() {
      let controller = FakeUpdaterController()
      let updater = AppUpdater(
        enabled: false, controller: controller, notificationCenter: NotificationCenter())

      #expect(updater.canCheckForUpdates)
      controller.canCheckForUpdates = false
      #expect(!updater.canCheckForUpdates)

      updater.checkForUpdates()
      #expect(controller.checkCount == 1)
    }

    @Test func forMainBundleDisablesWithoutFeedAndUsesDefaultCallbacks() throws {
      let updater = AppUpdater.forMainBundle()
      let sparkle = SPUUpdater(
        hostBundle: .main, applicationBundle: .main,
        userDriver: SPUStandardUserDriver(hostBundle: .main, delegate: nil), delegate: nil)
      let item = SUAppcastItem.empty()
      let state = try makeUserUpdateState(stage: .notDownloaded, userInitiated: true)

      #expect(!updater.canCheckForUpdates)
      #expect(!updater.browserWindowVisible)

      updater.updaterWillRelaunchApplication(sparkle)
      updater.updater(sparkle, didFinishUpdateCycleFor: .updates, error: nil)
      updater.standardUserDriverWillHandleShowingUpdate(true, forUpdate: item, state: state)
      #expect(updater.hasPendingUpdatePresentation)

      updater.standardUserDriverWillFinishUpdateSession()
      #expect(!updater.hasPendingUpdatePresentation)
    }

    @Test func defaultWillRelaunchAndIsAppActiveClosuresHandleDeferredUpdates() throws {
      let controller = FakeUpdaterController()
      let center = NotificationCenter()
      let updater = AppUpdater(enabled: false, controller: controller, notificationCenter: center)
      let sparkle = SPUUpdater(
        hostBundle: .main, applicationBundle: .main,
        userDriver: SPUStandardUserDriver(hostBundle: .main, delegate: nil), delegate: nil)
      let item = SUAppcastItem.empty()
      let state = try makeUserUpdateState(stage: .notDownloaded, userInitiated: false)

      // Default willRelaunch closure runs and invalidates the pending cycle.
      #expect(
        !updater.standardUserDriverShouldHandleShowingScheduledUpdate(
          item, andInImmediateFocus: true))
      updater.standardUserDriverWillHandleShowingUpdate(false, forUpdate: item, state: state)
      #expect(updater.hasPendingUpdatePresentation)

      updater.updaterWillRelaunchApplication(sparkle)
      #expect(!updater.hasPendingUpdatePresentation)
      updater.standardUserDriverWillHandleShowingUpdate(false, forUpdate: item, state: state)
      #expect(controller.checkCount == 0)

      // Default isAppActive closure evaluates NSApp?.isActive ?? false without showing UI.
      #expect(
        !updater.standardUserDriverShouldHandleShowingScheduledUpdate(
          item, andInImmediateFocus: true))
      updater.standardUserDriverWillHandleShowingUpdate(false, forUpdate: item, state: state)
      let appIsActive = NSApp?.isActive ?? false
      updater.markBrowserWindowVisible()
      if appIsActive {
        #expect(controller.checkCount == 1)
        #expect(!updater.hasPendingUpdatePresentation)
      } else {
        #expect(controller.checkCount == 0)
        #expect(updater.hasPendingUpdatePresentation)
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(controller.checkCount == 1)
        #expect(!updater.hasPendingUpdatePresentation)
      }
    }

    @Test func willTerminateNotificationInvalidatesPendingUpdateAndBlocksLaterChecks() throws {
      let controller = FakeUpdaterController()
      let center = NotificationCenter()
      var appActive = false
      let updater = AppUpdater(
        enabled: false, controller: controller, isAppActive: { appActive },
        notificationCenter: center)
      let item = SUAppcastItem.empty()
      let state = try makeUserUpdateState(stage: .notDownloaded, userInitiated: false)

      #expect(
        !updater.standardUserDriverShouldHandleShowingScheduledUpdate(
          item, andInImmediateFocus: true))
      updater.standardUserDriverWillHandleShowingUpdate(false, forUpdate: item, state: state)
      updater.markBrowserWindowVisible()
      #expect(updater.hasPendingUpdatePresentation)
      #expect(controller.checkCount == 0)

      center.post(name: NSApplication.willTerminateNotification, object: nil)
      #expect(!updater.hasPendingUpdatePresentation)

      // Activation observer was removed and isTerminating blocks further updates.
      appActive = true
      center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
      updater.standardUserDriverWillHandleShowingUpdate(true, forUpdate: item, state: state)
      #expect(controller.checkCount == 0)
      #expect(!updater.hasPendingUpdatePresentation)
    }

    @Test func revealWhileQuittingClearsPendingDeferredUpdateWithoutPresenting() throws {
      let controller = FakeUpdaterController()
      var quitting = false
      let updater = AppUpdater(
        enabled: false, controller: controller, isAppActive: { true }, isQuitting: { quitting },
        notificationCenter: NotificationCenter())
      let item = SUAppcastItem.empty()
      let state = try makeUserUpdateState(stage: .notDownloaded, userInitiated: false)

      #expect(
        !updater.standardUserDriverShouldHandleShowingScheduledUpdate(
          item, andInImmediateFocus: true))
      updater.standardUserDriverWillHandleShowingUpdate(false, forUpdate: item, state: state)
      #expect(updater.hasPendingUpdatePresentation)

      quitting = true
      updater.markBrowserWindowVisible()
      #expect(updater.browserWindowVisible)
      #expect(!updater.hasPendingUpdatePresentation)
      #expect(controller.checkCount == 0)
    }

    @Test func repeatedRevealWhileInactiveInstallsOnlyOneActivationObserver() throws {
      let controller = FakeUpdaterController()
      let center = NotificationCenter()
      var appActive = false
      let updater = AppUpdater(
        enabled: false, controller: controller, isAppActive: { appActive },
        notificationCenter: center)
      let item = SUAppcastItem.empty()
      let state = try makeUserUpdateState(stage: .notDownloaded, userInitiated: false)

      #expect(
        !updater.standardUserDriverShouldHandleShowingScheduledUpdate(
          item, andInImmediateFocus: true))
      updater.standardUserDriverWillHandleShowingUpdate(false, forUpdate: item, state: state)

      updater.markBrowserWindowVisible()
      updater.markBrowserWindowVisible()
      #expect(controller.checkCount == 0)
      #expect(updater.hasPendingUpdatePresentation)

      appActive = true
      center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
      #expect(controller.checkCount == 1)
      #expect(!updater.hasPendingUpdatePresentation)
    }

    @Test func didBecomeActiveWhileQuittingClearsPendingUpdateWithoutChecking() throws {
      let controller = FakeUpdaterController()
      let center = NotificationCenter()
      var appActive = false
      var quitting = false
      let updater = AppUpdater(
        enabled: false, controller: controller, isAppActive: { appActive },
        isQuitting: { quitting }, notificationCenter: center)
      let item = SUAppcastItem.empty()
      let state = try makeUserUpdateState(stage: .notDownloaded, userInitiated: false)

      #expect(
        !updater.standardUserDriverShouldHandleShowingScheduledUpdate(
          item, andInImmediateFocus: true))
      updater.standardUserDriverWillHandleShowingUpdate(false, forUpdate: item, state: state)
      updater.markBrowserWindowVisible()
      #expect(updater.hasPendingUpdatePresentation)
      #expect(controller.checkCount == 0)

      quitting = true
      appActive = true
      center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
      #expect(controller.checkCount == 0)
      #expect(!updater.hasPendingUpdatePresentation)

      // Observer was removed even when presentation was skipped during quit.
      quitting = false
      center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
      #expect(controller.checkCount == 0)
    }

    @Test func deinitRemovesActivationAndTerminationObservers() throws {
      let controller = FakeUpdaterController()
      let center = NotificationCenter()
      let item = SUAppcastItem.empty()
      let state = try makeUserUpdateState(stage: .notDownloaded, userInitiated: false)
      weak var weakUpdater: AppUpdater?

      autoreleasepool {
        let updater = AppUpdater(
          enabled: false, controller: controller, isAppActive: { false },
          notificationCenter: center)
        weakUpdater = updater
        #expect(
          !updater.standardUserDriverShouldHandleShowingScheduledUpdate(
            item, andInImmediateFocus: true))
        updater.standardUserDriverWillHandleShowingUpdate(false, forUpdate: item, state: state)
        updater.markBrowserWindowVisible()
        #expect(updater.hasPendingUpdatePresentation)
      }

      #expect(weakUpdater == nil)
      center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
      center.post(name: NSApplication.willTerminateNotification, object: nil)
      #expect(controller.checkCount == 0)
    }

    @Test func willHandleWithoutPriorDeferralAndFinishWhileWaitingForActivation() throws {
      let controller = FakeUpdaterController()
      let center = NotificationCenter()
      let updater = AppUpdater(
        enabled: false, controller: controller, isAppActive: { false },
        notificationCenter: center)
      let item = SUAppcastItem.empty()
      let scheduledState = try makeUserUpdateState(stage: .notDownloaded, userInitiated: false)
      let manualState = try makeUserUpdateState(stage: .notDownloaded, userInitiated: true)

      // WillHandle(false, ...) without a matching deferred ShouldHandle is ignored.
      updater.standardUserDriverWillHandleShowingUpdate(
        false, forUpdate: item, state: scheduledState)
      #expect(!updater.hasPendingUpdatePresentation)
      #expect(controller.checkCount == 0)

      // Finish session while waiting for app activation removes the observer.
      #expect(
        !updater.standardUserDriverShouldHandleShowingScheduledUpdate(
          item, andInImmediateFocus: true))
      updater.standardUserDriverWillHandleShowingUpdate(
        false, forUpdate: item, state: scheduledState)
      updater.markBrowserWindowVisible()
      #expect(updater.hasPendingUpdatePresentation)

      updater.standardUserDriverWillFinishUpdateSession()
      #expect(!updater.hasPendingUpdatePresentation)
      center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
      #expect(controller.checkCount == 0)

      // Manual update after browser reveal does not queue a deferred presentation.
      updater.standardUserDriverWillHandleShowingUpdate(
        true, forUpdate: item, state: manualState)
      #expect(!updater.hasPendingUpdatePresentation)
      #expect(controller.checkCount == 0)
    }

    @Test func hostInstallMainBundleUpdaterWiresLifecycleAndQuittingGuards() throws {
      let runtime = UpdaterTestRuntime()
      let workspace = try BrowserWorkspaceStore()
      let sparkle = SPUUpdater(
        hostBundle: .main, applicationBundle: .main,
        userDriver: SPUStandardUserDriver(hostBundle: .main, delegate: nil), delegate: nil)
      let item = SUAppcastItem.empty()
      let state = try makeUserUpdateState(stage: .notDownloaded, userInitiated: true)
      weak var weakHost: NativeBrowserHost?

      let updater = try autoreleasepool { () -> AppUpdater in
        let host = NativeBrowserHost(
          events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
          presentation: .hiddenProbe, usesPrimaryWindow: false)
        weakHost = host
        defer { host.detach() }

        host.installMainBundleUpdater()
        let installed = try #require(host.updater)
        #expect(!installed.canCheckForUpdates)

        installed.updaterWillRelaunchApplication(sparkle)
        #expect(host.updateRelaunchPending)
        installed.updater(sparkle, didFinishUpdateCycleFor: .updates, error: nil)
        #expect(!host.updateRelaunchPending)

        // Not quitting: update before browser reveal marks pending presentation.
        installed.standardUserDriverWillHandleShowingUpdate(true, forUpdate: item, state: state)
        #expect(installed.hasPendingUpdatePresentation)
        installed.standardUserDriverWillFinishUpdateSession()
        #expect(!installed.hasPendingUpdatePresentation)

        // Router quitting: update presentation is ignored.
        host.events.router.prepareForQuit()
        installed.standardUserDriverWillHandleShowingUpdate(true, forUpdate: item, state: state)
        #expect(!installed.hasPendingUpdatePresentation)
        host.events.router.cancelQuit()

        // Runtime quitting: update presentation is ignored.
        runtime.quittingForTest = true
        installed.standardUserDriverWillHandleShowingUpdate(true, forUpdate: item, state: state)
        #expect(!installed.hasPendingUpdatePresentation)
        runtime.quittingForTest = false

        return installed
      }

      // Host released: weak isQuitting closure falls back to true and ignores update.
      #expect(weakHost == nil)
      updater.standardUserDriverWillHandleShowingUpdate(true, forUpdate: item, state: state)
      #expect(!updater.hasPendingUpdatePresentation)
    }

    @Test func hostNotifyUpdaterBrowserWindowVisibleRespectsQuittingAndCommands() throws {
      let runtime = UpdaterTestRuntime()
      let workspace = try BrowserWorkspaceStore()
      let host = NativeBrowserHost(
        events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
        presentation: .hiddenProbe, usesPrimaryWindow: false)
      defer { host.detach() }

      #expect(!host.canPerform(.checkForUpdates))

      let controller = FakeUpdaterController()
      let updater = AppUpdater(
        enabled: false, controller: controller, isAppActive: { true },
        notificationCenter: NotificationCenter())
      host.updater = updater

      #expect(host.canPerform(.checkForUpdates))
      host.perform(.checkForUpdates)
      #expect(controller.checkCount == 1)

      controller.canCheckForUpdates = false
      #expect(!host.canPerform(.checkForUpdates))
      controller.canCheckForUpdates = true

      // Update found before reveal (e.g. while splash or first-run setup is open) stays deferred.
      let item = SUAppcastItem.empty()
      let state = try makeUserUpdateState(stage: .notDownloaded, userInitiated: false)
      #expect(
        !updater.standardUserDriverShouldHandleShowingScheduledUpdate(
          item, andInImmediateFocus: true))
      updater.standardUserDriverWillHandleShowingUpdate(false, forUpdate: item, state: state)
      #expect(updater.hasPendingUpdatePresentation)

      // While quitting, browser reveal notification must not mark visible or present the update.
      runtime.quittingForTest = true
      host.notifyUpdaterBrowserWindowVisible()
      #expect(!updater.browserWindowVisible)
      #expect(controller.checkCount == 1)

      // Once not quitting, reveal marks browser visible and presents the deferred update.
      runtime.quittingForTest = false
      host.notifyUpdaterBrowserWindowVisible()
      #expect(updater.browserWindowVisible)
      #expect(!updater.hasPendingUpdatePresentation)
      #expect(controller.checkCount == 2)
    }
  }

  private final class UpdaterTestRuntime: ARCChromiumRuntime, @unchecked Sendable {
    nonisolated(unsafe) var quittingForTest = false
    override var isQuitting: Bool { quittingForTest }
  }

  @MainActor
  private final class FakeUpdaterController: UpdaterControlling {
    var canCheckForUpdates = true
    var automaticallyChecksForUpdates = false
    private(set) var checkCount = 0

    func checkForUpdates() {
      checkCount += 1
    }
  }

  private func makeUserUpdateState(stage: SPUUserUpdateStage, userInitiated: Bool) throws
    -> SPUUserUpdateState
  {
    let coder = UpdateStateCoder(stage: stage, userInitiated: userInitiated)
    return try #require(SPUUserUpdateState(coder: coder))
  }

  private final class UpdateStateCoder: NSCoder {
    private let stage: SPUUserUpdateStage
    private let userInitiated: Bool

    init(stage: SPUUserUpdateStage, userInitiated: Bool) {
      self.stage = stage
      self.userInitiated = userInitiated
      super.init()
    }

    override var allowsKeyedCoding: Bool { true }

    override func decodeInteger(forKey key: String) -> Int {
      key == "SPUUserUpdateStateStage" ? stage.rawValue : 0
    }

    override func decodeBool(forKey key: String) -> Bool {
      key == "SPUUserUpdateStateUserInitiated" ? userInitiated : false
    }
  }
#endif
