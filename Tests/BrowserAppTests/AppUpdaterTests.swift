// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import Sparkle
  import Testing

  @testable import ArcusisBrowser

  @Suite @MainActor struct AppUpdaterTests {
    @Test func scheduledUpdateBeforeRevealWaitsAndPresentsOnceVisible() throws {
      let controller = FakeUpdaterController()
      let updater = AppUpdater(enabled: false, controller: controller)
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
      let updater = AppUpdater(enabled: false, controller: controller)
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
      let updater = AppUpdater(enabled: false, controller: controller)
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
      let updater = AppUpdater(enabled: false, controller: controller)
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
      let updater = AppUpdater(enabled: false, controller: controller)
      let item = SUAppcastItem.empty()

      updater.markBrowserWindowVisible()
      #expect(
        updater.standardUserDriverShouldHandleShowingScheduledUpdate(
          item, andInImmediateFocus: true))
      #expect(controller.checkCount == 0)
    }
  }

  @MainActor
  private final class FakeUpdaterController: UpdaterControlling {
    var canCheckForUpdates = true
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
