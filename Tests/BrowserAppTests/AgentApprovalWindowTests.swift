// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Foundation
import SwiftUI
import Synchronization
import Testing

@testable import ArcusisBrowser

#if !SHAAR_APPSTORE
  private struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
  }

  private final class MonotonicTestClock: Sendable {
    private let current: Mutex<ContinuousClock.Instant>

    init(start: ContinuousClock.Instant = ContinuousClock.now) {
      current = Mutex(start)
    }

    var now: ContinuousClock.Instant {
      current.withLock { $0 }
    }

    func advance(by duration: Duration) {
      current.withLock { $0 = $0.advanced(by: duration) }
    }

    func provider() -> @Sendable () -> ContinuousClock.Instant {
      { [self] in self.now }
    }
  }

  @Suite @MainActor
  struct AgentApprovalWindowTests {
    private func sampleClient(
      primaryName: String = "Local Agent",
      trustTier: AgentClientTrustTier = .verifiedApp,
      clientHint: String? = "Assistant CLI"
    ) -> AgentClientIdentity {
      AgentClientIdentity(
        primaryName: primaryName,
        trustTier: trustTier,
        bundleIdentifier: trustTier == .verifiedApp ? "com.example.agent" : nil,
        processPath: "/usr/local/bin/agent-cli",
        clientHint: clientHint)
    }

    private func sampleProfile(name: String = "Work") -> AgentApprovalProfileSummary {
      AgentApprovalProfileSummary(
        name: name,
        symbol: "briefcase.fill",
        tint: .ocean,
        connectedAccountEmail: "alex@example.test")
    }

    private func sampleInitialRequest(
      trustTier: AgentClientTrustTier = .verifiedApp,
      globalExtensions: [String] = [],
      consecutiveDenials: Int = 0,
      defaultDuration: AgentApprovalDuration? = nil,
      timeout: Duration = AgentInitialApprovalRequest.defaultTimeout
    ) -> AgentApprovalRequest {
      .initial(
        AgentInitialApprovalRequest(
          client: sampleClient(trustTier: trustTier),
          profile: sampleProfile(),
          globalExtensionsActive: globalExtensions,
          consecutiveDenials: consecutiveDenials,
          defaultDuration: defaultDuration,
          timeout: timeout))
    }

    private func sampleActionRequest(
      category: AgentSensitiveActionCategory = .send,
      origin: String = "https://mail.example.test",
      path: String = "/compose/send",
      targetRole: String? = "button",
      targetLabel: String? = "Send message",
      previewPNGData: Data? = nil,
      files: [AgentApprovalFileItem] = [],
      allowsTakeOver: Bool? = nil,
      consecutiveDenials: Int = 0,
      timeout: Duration = AgentSensitiveActionRequest.defaultTimeout
    ) -> AgentApprovalRequest {
      .action(
        AgentSensitiveActionRequest(
          client: sampleClient(trustTier: .localCLITerminal),
          profile: sampleProfile(),
          category: category,
          origin: origin,
          path: path,
          targetRole: targetRole,
          targetLabel: targetLabel,
          previewPNGData: previewPNGData,
          files: files,
          allowsTakeOver: allowsTakeOver,
          consecutiveDenials: consecutiveDenials,
          timeout: timeout))
    }

    private func validPNGData(width: Int = 32, height: Int = 20) -> Data? {
      guard
        let rep = NSBitmapImageRep(
          bitmapDataPlanes: nil,
          pixelsWide: width,
          pixelsHigh: height,
          bitsPerSample: 8,
          samplesPerPixel: 4,
          hasAlpha: true,
          isPlanar: false,
          colorSpaceName: .deviceRGB,
          bytesPerRow: 0,
          bitsPerPixel: 0)
      else { return nil }
      return rep.representation(using: .png, properties: [:])
    }

    private func craftedPNGHeader(
      chunkLength: UInt32 = 13,
      chunkType: [UInt8] = [0x49, 0x48, 0x44, 0x52],
      width: UInt32,
      height: UInt32
    ) -> Data {
      var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
      func appendBE(_ value: UInt32) {
        bytes.append(UInt8((value >> 24) & 0xFF))
        bytes.append(UInt8((value >> 16) & 0xFF))
        bytes.append(UInt8((value >> 8) & 0xFF))
        bytes.append(UInt8(value & 0xFF))
      }
      appendBE(chunkLength)
      bytes.append(contentsOf: chunkType)
      appendBE(width)
      appendBE(height)
      bytes.append(contentsOf: [8, 6, 0, 0, 0, 0, 0, 0, 0])
      return Data(bytes)
    }

    private func allAccessibilityIdentifiers(in root: Any) -> Set<String> {
      var found: Set<String> = []
      var stack: [Any] = [root]
      var visited: Set<ObjectIdentifier> = []
      while let current = stack.popLast() {
        let obj = current as AnyObject
        guard visited.insert(ObjectIdentifier(obj)).inserted else { continue }
        if let element = current as? NSAccessibilityProtocol {
          if let identifier = element.accessibilityIdentifier(), !identifier.isEmpty {
            found.insert(identifier)
          }
          if let children = element.accessibilityChildren() {
            stack.append(contentsOf: children)
          }
        }
      }
      return found
    }

    private func flushHostingView(_ view: NSView?) {
      RunLoop.main.run(until: Date().addingTimeInterval(0.02))
      view?.layoutSubtreeIfNeeded()
    }

    @Test func defaultPermissionLevelTimeoutAndWindowConfigMatchInvariants() {
      let clock = MonotonicTestClock()
      let center = NotificationCenter()
      let initial = AgentInitialApprovalRequest(
        client: sampleClient(), profile: sampleProfile())
      #expect(initial.timeout == .seconds(120))

      let clampedInitial = AgentInitialApprovalRequest(
        client: sampleClient(), profile: sampleProfile(), timeout: .seconds(9_999))
      #expect(clampedInitial.timeout == .seconds(3600))

      let clampedAction = AgentSensitiveActionRequest(
        client: sampleClient(), profile: sampleProfile(), category: .send,
        origin: "https://example.test", path: "/send", timeout: .seconds(7_200))
      #expect(clampedAction.timeout == .seconds(3600))

      let controller = AgentApprovalWindowController(
        request: .initial(initial),
        presentsWindows: false,
        schedulesTimers: false,
        now: clock.provider(),
        notificationCenter: center)

      #expect(controller.model.selectedPermissionLevel == .ask)
      #expect(controller.model.selectedDuration == .always)
      #expect(controller.window.level == .floating)
      #expect(controller.window.isReleasedWhenClosed == false)
      #expect(controller.window.accessibilityIdentifier() == AgentApprovalAccessibility.window)
      #expect(controller.window.delegate === controller)
      #expect(!controller.canApprove)

      controller.show()
      #expect(!controller.window.isVisible)
      #expect(controller.model.isWindowVisible)
    }

    @Test func earlyApproveBeforeKeyOrBefore600msIsRejectedAndSucceedsAt700ms() {
      let clock = MonotonicTestClock()
      let center = NotificationCenter()
      var decisions: [AgentApprovalDecision] = []
      let controller = AgentApprovalWindowController(
        request: sampleInitialRequest(),
        presentsWindows: false,
        schedulesTimers: false,
        now: clock.provider(),
        notificationCenter: center
      ) { decisions.append($0) }

      #expect(!controller.canApprove)
      #expect(!controller.approve())

      controller.show()
      clock.advance(by: .milliseconds(700))
      #expect(!controller.canApprove)
      #expect(!controller.approve())
      #expect(decisions.isEmpty)

      center.post(name: NSWindow.didBecomeKeyNotification, object: controller.window)
      #expect(!controller.canApprove)

      clock.advance(by: .milliseconds(100))
      controller.refreshArmingState()
      #expect(!controller.canApprove)
      #expect(!controller.approve())
      #expect(decisions.isEmpty)
      #expect(!controller.isResolved)

      clock.advance(by: .milliseconds(600))
      controller.refreshArmingState()
      #expect(controller.canApprove)
      #expect(controller.approve())
      #expect(decisions == [.approvedInitial(permissionLevel: .ask, duration: .always)])
      #expect(controller.isResolved)

      #expect(!controller.approve())
      #expect(decisions.count == 1)
    }

    private func postNotificationsOffMainThread(
      _ names: [Notification.Name],
      center: NotificationCenter,
      object: AnyObject
    ) {
      let centerBox = UncheckedSendableBox(value: center)
      let objectBox = UncheckedSendableBox(value: object)
      let done = DispatchSemaphore(value: 0)
      DispatchQueue.global(qos: .userInitiated).async {
        for name in names {
          centerBox.value.post(name: name, object: objectBox.value)
        }
        done.signal()
      }
      done.wait()
    }

    private func drainMainQueue() async {
      await withCheckedContinuation { continuation in
        DispatchQueue.main.async {
          continuation.resume()
        }
      }
    }

    @Test func resignKeyNotificationResetsArmingDelay() {
      let clock = MonotonicTestClock()
      let center = NotificationCenter()
      var decisions: [AgentApprovalDecision] = []
      let controller = AgentApprovalWindowController(
        request: sampleInitialRequest(),
        presentsWindows: false,
        schedulesTimers: false,
        now: clock.provider(),
        notificationCenter: center
      ) { decisions.append($0) }

      controller.model.selectedPermissionLevel = .readOnly
      controller.show()
      center.post(name: NSWindow.didBecomeKeyNotification, object: controller.window)

      clock.advance(by: .milliseconds(500))
      center.post(name: NSWindow.didResignKeyNotification, object: controller.window)
      #expect(!controller.model.isWindowKey)
      #expect(controller.model.armedSince == nil)
      #expect(!controller.canApprove)

      clock.advance(by: .milliseconds(700))
      #expect(!controller.approve())

      center.post(name: NSWindow.didBecomeKeyNotification, object: controller.window)
      clock.advance(by: .milliseconds(500))
      #expect(!controller.canApprove)
      #expect(!controller.approve())

      clock.advance(by: .milliseconds(100))
      controller.refreshArmingState()
      #expect(controller.canApprove)
      #expect(controller.approve())
      #expect(decisions == [.approvedInitial(permissionLevel: .readOnly, duration: .always)])
    }

    @Test func interveningDisarmBeforeBecomeKeyResetsArmingWindow() async throws {
      let clock = MonotonicTestClock()
      let center = NotificationCenter()

      // Case 1: off-main didResignKey followed immediately by didBecomeKey must not drop disarm.
      var resignDecisions: [AgentApprovalDecision] = []
      let controller = AgentApprovalWindowController(
        request: sampleInitialRequest(),
        presentsWindows: false,
        schedulesTimers: false,
        now: clock.provider(),
        notificationCenter: center
      ) { resignDecisions.append($0) }

      controller.show()
      center.post(name: NSWindow.didBecomeKeyNotification, object: controller.window)
      clock.advance(by: .milliseconds(700))
      controller.refreshArmingState()
      #expect(controller.canApprove)
      let initialArmedSince = try #require(controller.model.armedSince)

      clock.advance(by: .milliseconds(100))
      postNotificationsOffMainThread(
        [NSWindow.didResignKeyNotification, NSWindow.didBecomeKeyNotification],
        center: center,
        object: controller.window)
      await drainMainQueue()

      #expect(controller.model.isWindowKey)
      #expect(controller.model.armedSince != nil)
      #expect(controller.model.armedSince != initialArmedSince)
      #expect(!controller.canApprove)
      #expect(!controller.approve())

      clock.advance(by: .milliseconds(500))
      controller.refreshArmingState()
      #expect(!controller.canApprove)
      #expect(!controller.approve())

      clock.advance(by: .milliseconds(100))
      controller.refreshArmingState()
      #expect(controller.canApprove)
      #expect(controller.approve())
      #expect(resignDecisions == [.approvedInitial(permissionLevel: .ask, duration: .always)])

      // Case 2: off-main didMiniaturize followed immediately by didBecomeKey also resets arming.
      let miniController = AgentApprovalWindowController(
        request: sampleInitialRequest(),
        presentsWindows: false,
        schedulesTimers: false,
        now: clock.provider(),
        notificationCenter: center)
      miniController.show()
      center.post(name: NSWindow.didBecomeKeyNotification, object: miniController.window)
      clock.advance(by: .milliseconds(700))
      miniController.refreshArmingState()
      #expect(miniController.canApprove)
      let miniInitialArmedSince = try #require(miniController.model.armedSince)

      clock.advance(by: .milliseconds(100))
      postNotificationsOffMainThread(
        [NSWindow.didMiniaturizeNotification, NSWindow.didBecomeKeyNotification],
        center: center,
        object: miniController.window)
      await drainMainQueue()

      #expect(miniController.model.armedSince != miniInitialArmedSince)
      #expect(!miniController.canApprove)
      #expect(!miniController.approve())
      _ = miniController.deny()

      // Case 3: stale arm event before disarm is still dropped.
      let staleArmController = AgentApprovalWindowController(
        request: sampleInitialRequest(),
        presentsWindows: false,
        schedulesTimers: false,
        now: clock.provider(),
        notificationCenter: center)
      staleArmController.show()
      postNotificationsOffMainThread(
        [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification],
        center: center,
        object: staleArmController.window)
      await drainMainQueue()

      #expect(!staleArmController.model.isWindowKey)
      #expect(staleArmController.model.armedSince == nil)
      #expect(!staleArmController.canApprove)
      _ = staleArmController.deny()

      // Case 4: off-main disarm followed by synchronous main-thread becomeKey resets immediately
      // and fails closed when the queued disarm drains.
      let mixedController = AgentApprovalWindowController(
        request: sampleInitialRequest(),
        presentsWindows: false,
        schedulesTimers: false,
        now: clock.provider(),
        notificationCenter: center)
      mixedController.show()
      center.post(name: NSWindow.didBecomeKeyNotification, object: mixedController.window)
      clock.advance(by: .milliseconds(700))
      mixedController.refreshArmingState()
      #expect(mixedController.canApprove)
      let mixedInitialArmedSince = try #require(mixedController.model.armedSince)

      clock.advance(by: .milliseconds(100))
      postNotificationsOffMainThread(
        [NSWindow.didResignKeyNotification],
        center: center,
        object: mixedController.window)
      center.post(name: NSWindow.didBecomeKeyNotification, object: mixedController.window)
      #expect(mixedController.model.armedSince != mixedInitialArmedSince)
      #expect(!mixedController.canApprove)
      #expect(!mixedController.approve())

      await drainMainQueue()
      #expect(!mixedController.model.isWindowKey)
      #expect(mixedController.model.armedSince == nil)
      #expect(!mixedController.canApprove)
      _ = mixedController.deny()
    }

    @Test func approvalDurationDefaultsOverridesAndSwitchingBeforeApprove() {
      #expect(AgentApprovalDuration.allCases == [.untilQuit, .always])
      #expect(AgentApprovalDuration.untilQuit.rawValue == "untilQuit")
      #expect(AgentApprovalDuration.always.rawValue == "always")
      #expect(AgentApprovalAccessibility.duration == "agent.approval.duration")
      #expect(
        AgentApprovalAccessibility.durationOption(.untilQuit)
          == "agent.approval.duration.untilQuit")
      #expect(
        AgentApprovalAccessibility.durationOption(.always) == "agent.approval.duration.always")

      // Default durations by trust tier.
      let verifiedRequest = AgentInitialApprovalRequest(
        client: sampleClient(trustTier: .verifiedApp), profile: sampleProfile())
      #expect(verifiedRequest.defaultDuration == .always)

      let cliBucketRequest = AgentInitialApprovalRequest(
        client: sampleClient(trustTier: .localCLITerminal), profile: sampleProfile())
      #expect(cliBucketRequest.defaultDuration == .untilQuit)

      let unverifiedRequest = AgentInitialApprovalRequest(
        client: sampleClient(trustTier: .unverifiedLocalTool), profile: sampleProfile())
      #expect(unverifiedRequest.defaultDuration == .untilQuit)

      // Explicit defaultDuration overrides.
      let verifiedOverride = AgentInitialApprovalRequest(
        client: sampleClient(trustTier: .verifiedApp),
        profile: sampleProfile(),
        defaultDuration: .untilQuit)
      #expect(verifiedOverride.defaultDuration == .untilQuit)

      let unverifiedOverride = AgentInitialApprovalRequest(
        client: sampleClient(trustTier: .unverifiedLocalTool),
        profile: sampleProfile(),
        defaultDuration: .always)
      #expect(unverifiedOverride.defaultDuration == .untilQuit)
      #expect(AgentClientTrustTier.unverifiedLocalTool.availableApprovalDurations == [.untilQuit])
      #expect(
        AgentClientTrustTier.localCLITerminal.availableApprovalDurations == [.untilQuit, .always])
      #expect(AgentClientTrustTier.verifiedApp.availableApprovalDurations == [.untilQuit, .always])

      // Shared command line group / unverified local tools notes differ from verified app description.
      let verifiedUntilQuitNote = AgentApprovalStrings.durationDescription(
        .untilQuit, trustTier: .verifiedApp, language: .english)
      let cliUntilQuitNote = AgentApprovalStrings.durationDescription(
        .untilQuit, trustTier: .localCLITerminal, language: .english)
      let unverifiedUntilQuitNote = AgentApprovalStrings.durationDescription(
        .untilQuit, trustTier: .unverifiedLocalTool, language: .english)
      #expect(cliUntilQuitNote != verifiedUntilQuitNote)
      #expect(unverifiedUntilQuitNote != verifiedUntilQuitNote)
      #expect(cliUntilQuitNote.contains("shared command line group"))
      #expect(!cliUntilQuitNote.contains("shared CLI bucket"))
      #expect(
        AgentApprovalStrings.sharedCLIGroupAlwaysWarning(language: .english)
          .contains("shared command line group"))

      let clock = MonotonicTestClock()
      let center = NotificationCenter()

      // Unverified local tool defaults to .untilQuit and cannot approve .always even if mutated.
      var unverifiedDefaultDecisions: [AgentApprovalDecision] = []
      let unverifiedDefaultController = AgentApprovalWindowController(
        request: sampleInitialRequest(trustTier: .unverifiedLocalTool),
        presentsWindows: false,
        schedulesTimers: false,
        now: clock.provider(),
        notificationCenter: center
      ) { unverifiedDefaultDecisions.append($0) }
      #expect(unverifiedDefaultController.model.selectedDuration == .untilQuit)
      unverifiedDefaultController.model.selectedDuration = .always
      unverifiedDefaultController.show()
      center.post(
        name: NSWindow.didBecomeKeyNotification, object: unverifiedDefaultController.window)
      clock.advance(by: .milliseconds(700))
      unverifiedDefaultController.refreshArmingState()
      #expect(unverifiedDefaultController.approve())
      #expect(
        unverifiedDefaultDecisions == [
          .approvedInitial(permissionLevel: .ask, duration: .untilQuit)
        ])

      // Shared CLI bucket defaults to .untilQuit and can be switched to .always before Approve.
      var switchedToAlwaysDecisions: [AgentApprovalDecision] = []
      let cliSwitchController = AgentApprovalWindowController(
        request: sampleInitialRequest(trustTier: .localCLITerminal),
        presentsWindows: false,
        schedulesTimers: false,
        now: clock.provider(),
        notificationCenter: center
      ) { switchedToAlwaysDecisions.append($0) }
      #expect(cliSwitchController.model.selectedDuration == .untilQuit)
      cliSwitchController.model.selectedDuration = .always
      cliSwitchController.show()
      center.post(name: NSWindow.didBecomeKeyNotification, object: cliSwitchController.window)
      clock.advance(by: .milliseconds(700))
      cliSwitchController.refreshArmingState()
      #expect(cliSwitchController.approve())
      #expect(
        switchedToAlwaysDecisions == [
          .approvedInitial(permissionLevel: .ask, duration: .always)
        ])

      // Verified app defaults to .always and can be switched to .untilQuit before Approve.
      var switchedToUntilQuitDecisions: [AgentApprovalDecision] = []
      let verifiedSwitchController = AgentApprovalWindowController(
        request: sampleInitialRequest(trustTier: .verifiedApp),
        presentsWindows: false,
        schedulesTimers: false,
        now: clock.provider(),
        notificationCenter: center
      ) { switchedToUntilQuitDecisions.append($0) }
      #expect(verifiedSwitchController.model.selectedDuration == .always)
      verifiedSwitchController.model.selectedPermissionLevel = .fullControl
      verifiedSwitchController.model.selectedDuration = .untilQuit
      verifiedSwitchController.show()
      center.post(
        name: NSWindow.didBecomeKeyNotification, object: verifiedSwitchController.window)
      clock.advance(by: .milliseconds(700))
      verifiedSwitchController.refreshArmingState()
      #expect(verifiedSwitchController.approve())
      #expect(
        switchedToUntilQuitDecisions == [
          .approvedInitial(permissionLevel: .fullControl, duration: .untilQuit)
        ])
    }

    @Test func cancelWindowShouldCloseWindowWillCloseAndCmdWResolveDeniedOnce() throws {
      let clock = MonotonicTestClock()
      let center = NotificationCenter()

      // windowShouldClose
      var closeDecisions: [AgentApprovalDecision] = []
      let closeController = AgentApprovalWindowController(
        request: sampleInitialRequest(),
        presentsWindows: false,
        schedulesTimers: false,
        now: clock.provider(),
        notificationCenter: center
      ) { closeDecisions.append($0) }

      closeController.show()
      center.post(name: NSWindow.didBecomeKeyNotification, object: closeController.window)
      clock.advance(by: .milliseconds(700))

      #expect(closeController.windowShouldClose(closeController.window) == false)
      #expect(closeDecisions == [.denied])
      #expect(closeController.isResolved)
      #expect(!closeController.approve())
      #expect(!closeController.cancel())
      #expect(!closeController.deny())
      #expect(!closeController.expire())
      #expect(closeDecisions == [.denied])

      // windowWillClose
      var willCloseDecisions: [AgentApprovalDecision] = []
      let willCloseController = AgentApprovalWindowController(
        request: sampleInitialRequest(),
        presentsWindows: false,
        schedulesTimers: false,
        now: clock.provider(),
        notificationCenter: center
      ) { willCloseDecisions.append($0) }
      willCloseController.show()
      willCloseController.windowWillClose(
        Notification(name: NSWindow.willCloseNotification, object: willCloseController.window))
      #expect(willCloseDecisions == [.denied])
      #expect(!willCloseController.approve())

      // Cmd+W key equivalent
      var cmdWDecisions: [AgentApprovalDecision] = []
      let cmdWController = AgentApprovalWindowController(
        request: sampleActionRequest(),
        presentsWindows: false,
        schedulesTimers: false,
        now: clock.provider(),
        notificationCenter: center
      ) { cmdWDecisions.append($0) }
      cmdWController.show()
      let cmdWEvent = try #require(
        NSEvent.keyEvent(
          with: .keyDown,
          location: .zero,
          modifierFlags: .command,
          timestamp: 0,
          windowNumber: 0,
          context: nil,
          characters: "w",
          charactersIgnoringModifiers: "w",
          isARepeat: false,
          keyCode: 13))
      #expect(cmdWController.window.performKeyEquivalent(with: cmdWEvent))
      #expect(cmdWDecisions == [.denied])
      #expect(!cmdWController.approve())
      #expect(!cmdWController.takeOver())
      #expect(cmdWDecisions.count == 1)
    }

    @Test func repeatedShowDoesNotResetStartedAtOrExtendExpiry() {
      let clock = MonotonicTestClock()
      let center = NotificationCenter()
      var decisions: [AgentApprovalDecision] = []
      let controller = AgentApprovalWindowController(
        request: sampleInitialRequest(timeout: .seconds(10)),
        presentsWindows: false,
        schedulesTimers: false,
        now: clock.provider(),
        notificationCenter: center
      ) { decisions.append($0) }

      controller.show()
      let firstStart = controller.model.startedAt
      #expect(firstStart != nil)

      // Calling show() again partway through must not reset startedAt.
      clock.advance(by: .seconds(6))
      controller.show()
      #expect(controller.model.startedAt == firstStart)
      #expect(!controller.isResolved)

      // Advancing 4 more seconds hits the original 10s deadline; show() must expire immediately.
      clock.advance(by: .seconds(4))
      controller.show()
      #expect(decisions == [.expired])
      #expect(controller.decision == .expired)
    }

    @Test func unresolvedDeinitFailsClosedWithDeniedOnce() {
      let clock = MonotonicTestClock()
      let center = NotificationCenter()

      var controllerDecisions: [AgentApprovalDecision] = []
      autoreleasepool {
        let controller = AgentApprovalWindowController(
          request: sampleInitialRequest(),
          presentsWindows: false,
          schedulesTimers: false,
          now: clock.provider(),
          notificationCenter: center
        ) { controllerDecisions.append($0) }
        controller.show()
      }
      #expect(controllerDecisions == [.denied])

      var resolvedDecisions: [AgentApprovalDecision] = []
      do {
        let controller = AgentApprovalWindowController(
          request: sampleInitialRequest(),
          presentsWindows: false,
          schedulesTimers: false,
          now: clock.provider(),
          notificationCenter: center
        ) { resolvedDecisions.append($0) }
        controller.show()
        #expect(controller.deny())
      }
      #expect(resolvedDecisions == [.denied])

      var standaloneModelDecisions: [AgentApprovalDecision] = []
      do {
        let model = AgentApprovalModel(
          request: sampleActionRequest(),
          schedulesTimers: false,
          now: clock.provider()
        ) { standaloneModelDecisions.append($0) }
        model.markPresented()
      }
      #expect(standaloneModelDecisions == [.denied])
    }

    @Test func expiryResolvesExpiredByClockAndByTimerAndRejectsLateApprove() async throws {
      let clock = MonotonicTestClock()
      let center = NotificationCenter()
      var clockDecisions: [AgentApprovalDecision] = []
      let controller = AgentApprovalWindowController(
        request: sampleInitialRequest(timeout: .seconds(10)),
        presentsWindows: false,
        schedulesTimers: false,
        now: clock.provider(),
        notificationCenter: center
      ) { clockDecisions.append($0) }

      controller.show()
      center.post(name: NSWindow.didBecomeKeyNotification, object: controller.window)
      clock.advance(by: .seconds(10))

      #expect(!controller.approve())
      #expect(clockDecisions == [.expired])
      #expect(controller.decision == .expired)
      #expect(!controller.approve())
      #expect(!controller.deny())
      #expect(clockDecisions.count == 1)

      var timerDecisions: [AgentApprovalDecision] = []
      let timedController = AgentApprovalWindowController(
        request: sampleActionRequest(timeout: .milliseconds(30)),
        presentsWindows: false,
        schedulesTimers: true,
        notificationCenter: center
      ) { timerDecisions.append($0) }

      timedController.show()
      try await Task.sleep(for: .milliseconds(120))
      #expect(timerDecisions == [.expired])
      #expect(timedController.decision == .expired)
      #expect(!timedController.approve())
    }

    @Test func sensitiveActionAllowOnceAndTakeOverBehavior() {
      let clock = MonotonicTestClock()
      let center = NotificationCenter()

      var takeOverDecisions: [AgentApprovalDecision] = []
      let credentialController = AgentApprovalWindowController(
        request: sampleActionRequest(category: .credentialOrPayment),
        presentsWindows: false,
        schedulesTimers: false,
        now: clock.provider(),
        notificationCenter: center
      ) { takeOverDecisions.append($0) }

      credentialController.show()
      #expect(credentialController.takeOver())
      #expect(takeOverDecisions == [.takeOver])
      #expect(!credentialController.approve())

      var allowDecisions: [AgentApprovalDecision] = []
      let sendController = AgentApprovalWindowController(
        request: sampleActionRequest(category: .send),
        presentsWindows: false,
        schedulesTimers: false,
        now: clock.provider(),
        notificationCenter: center
      ) { allowDecisions.append($0) }

      sendController.show()
      #expect(!sendController.takeOver())
      center.post(name: NSWindow.didBecomeKeyNotification, object: sendController.window)
      clock.advance(by: .milliseconds(650))
      #expect(sendController.approve())
      #expect(allowDecisions == [.allowedOnce])
    }

    @Test func consecutiveDenialStateSecurityWarningsAndOriginPathFormatting() {
      for count in [1, 2, 3] {
        let model = AgentApprovalModel(
          request: sampleInitialRequest(consecutiveDenials: count), schedulesTimers: false)
        #expect(model.showsConsecutiveDenialNotice)
        let message = model.consecutiveDenialMessage(language: .english)
        #expect(message != nil)
        #expect(message?.contains("\(count)") == true)
      }

      let zeroDenial = AgentApprovalModel(
        request: sampleInitialRequest(consecutiveDenials: 0), schedulesTimers: false)
      #expect(!zeroDenial.showsConsecutiveDenialNotice)
      #expect(zeroDenial.consecutiveDenialMessage(language: .english) == nil)

      let verifiedClean = AgentInitialApprovalRequest(
        client: sampleClient(trustTier: .verifiedApp), profile: sampleProfile())
      #expect(!verifiedClean.showsSecurityWarning)

      let verifiedWithGlobalExtension = AgentInitialApprovalRequest(
        client: sampleClient(trustTier: .verifiedApp),
        profile: sampleProfile(),
        globalExtensionsActive: ["Password Helper"])
      #expect(verifiedWithGlobalExtension.showsSecurityWarning)

      let unverifiedClean = AgentInitialApprovalRequest(
        client: sampleClient(trustTier: .unverifiedLocalTool), profile: sampleProfile())
      #expect(unverifiedClean.showsSecurityWarning)

      let cliClean = AgentInitialApprovalRequest(
        client: sampleClient(trustTier: .localCLITerminal), profile: sampleProfile())
      #expect(cliClean.showsSecurityWarning)

      // Double-slash origin + path normalization.
      let trailingAndLeadingSlash = AgentSensitiveActionRequest(
        client: sampleClient(), profile: sampleProfile(), category: .purchase,
        origin: "https://example.test/", path: "/path", targetRole: "button",
        targetLabel: "Place order")
      #expect(trailingAndLeadingSlash.formattedOriginAndPath == "https://example.test/path")

      let noSlash = AgentSensitiveActionRequest(
        client: sampleClient(), profile: sampleProfile(), category: .purchase,
        origin: "https://shop.example.test", path: "checkout", targetRole: "button",
        targetLabel: "Place order")
      #expect(!noSlash.hasUnlabeledTarget)
      #expect(noSlash.formattedOriginAndPath == "https://shop.example.test/checkout")

      // Strip userinfo@, ?query, and #fragment from origin and path (including oversized userinfo).
      let leakyURL = AgentSensitiveActionRequest(
        client: sampleClient(), profile: sampleProfile(), category: .purchase,
        origin: "https://alice:s3cr3t@bank.example.test:8443?session=leak#top",
        path: "/checkout/pay?token=secret123#confirm", targetRole: "button",
        targetLabel: "Place order")
      #expect(leakyURL.formattedOriginAndPath == "https://bank.example.test:8443/checkout/pay")
      #expect(!leakyURL.formattedOriginAndPath.contains("alice"))
      #expect(!leakyURL.formattedOriginAndPath.contains("s3cr3t"))
      #expect(!leakyURL.formattedOriginAndPath.contains("secret123"))
      #expect(!leakyURL.formattedOriginAndPath.contains("confirm"))

      let oversizedUserinfo = AgentSensitiveActionRequest(
        client: sampleClient(), profile: sampleProfile(), category: .send,
        origin: "https://\(String(repeating: "u", count: 200)):pw@mail.example.test",
        path: "/send?k=v#frag", targetRole: "button", targetLabel: "Send")
      #expect(oversizedUserinfo.formattedOriginAndPath == "https://mail.example.test/send")

      // Invisible scalar in scheme delimiter plus >160-char secret userinfo must not bypass stripping.
      let zwspSecret = "s3cr3t" + String(repeating: "x", count: 180)
      let zwspBypass = AgentSensitiveActionRequest(
        client: sampleClient(), profile: sampleProfile(), category: .purchase,
        origin: "https:\u{200B}//alice:\(zwspSecret)@bank.example.test",
        path: "/transfer?tok=hidden#done", targetRole: "button", targetLabel: "Transfer")
      #expect(zwspBypass.formattedOriginAndPath == "https://bank.example.test/transfer")
      #expect(!zwspBypass.formattedOriginAndPath.contains("alice"))
      #expect(!zwspBypass.formattedOriginAndPath.contains("s3cr3t"))

      let mixedInvisibleBypass = AgentSensitiveActionRequest(
        client: sampleClient(), profile: sampleProfile(), category: .purchase,
        origin: "https:\u{FEFF}/\u{200B}/bob:\(zwspSecret)@vault.example.test:8443?q=1#f",
        path: "/pay", targetRole: "button", targetLabel: "Pay")
      #expect(mixedInvisibleBypass.formattedOriginAndPath == "https://vault.example.test:8443/pay")
      #expect(!mixedInvisibleBypass.formattedOriginAndPath.contains("bob"))
      #expect(!mixedInvisibleBypass.formattedOriginAndPath.contains("s3cr3t"))

      // Backslash acts as an authority delimiter: strips userinfo before backslash and refuses
      // host spoofing when '@' only appears after a backslash.
      let backslashAuthorityEnd = AgentSensitiveActionRequest(
        client: sampleClient(), profile: sampleProfile(), category: .send,
        origin: "https://alice:pw@bank.example.test\\ignored",
        path: "/send", targetRole: "button", targetLabel: "Send")
      #expect(!backslashAuthorityEnd.formattedOriginAndPath.contains("alice"))
      #expect(!backslashAuthorityEnd.formattedOriginAndPath.contains("pw"))
      #expect(backslashAuthorityEnd.formattedOriginAndPath.hasPrefix("https://bank.example.test\\"))

      let backslashHostSpoof = AgentSensitiveActionRequest(
        client: sampleClient(), profile: sampleProfile(), category: .send,
        origin: "https://evil.example.test\\@bank.example.test",
        path: "", targetRole: "button", targetLabel: "Send")
      #expect(backslashHostSpoof.formattedOriginAndPath.hasPrefix("https://evil.example.test\\"))

      // 1. Combining marks attached to '@', '?', and '\' must not bypass scalar-level parsing.
      let combiningUserinfoAndQuery = AgentSensitiveActionRequest(
        client: sampleClient(), profile: sampleProfile(), category: .purchase,
        origin: "https://alice:s3cr3t@\u{0301}bank.example.test",
        path: "/pay?\u{0301}token=secret123", targetRole: "button", targetLabel: "Pay")
      #expect(combiningUserinfoAndQuery.formattedOriginAndPath == "https://bank.example.test/pay")
      #expect(!combiningUserinfoAndQuery.formattedOriginAndPath.contains("alice"))
      #expect(!combiningUserinfoAndQuery.formattedOriginAndPath.contains("s3cr3t"))
      #expect(!combiningUserinfoAndQuery.formattedOriginAndPath.contains("secret123"))

      let combiningBackslashSpoof = AgentSensitiveActionRequest(
        client: sampleClient(), profile: sampleProfile(), category: .send,
        origin: "https://evil.example.test\\\u{0301}@bank.example.test",
        path: "", targetRole: "button", targetLabel: "Send")
      #expect(
        combiningBackslashSpoof.formattedOriginAndPath.hasPrefix("https://evil.example.test\\"))
      #expect(
        !combiningBackslashSpoof.formattedOriginAndPath.hasPrefix("https://bank.example.test"))

      // 2. Triple / extra mixed slashes after special scheme must still strip userinfo.
      let tripleSlash = AgentSensitiveActionRequest(
        client: sampleClient(), profile: sampleProfile(), category: .purchase,
        origin: "https:///alice:s3cr3t@bank.example.test",
        path: "", targetRole: "button", targetLabel: "Pay")
      #expect(!tripleSlash.formattedOriginAndPath.contains("alice"))
      #expect(!tripleSlash.formattedOriginAndPath.contains("s3cr3t"))
      #expect(tripleSlash.formattedOriginAndPath.contains("bank.example.test"))

      let mixedTripleSlash = AgentSensitiveActionRequest(
        client: sampleClient(), profile: sampleProfile(), category: .purchase,
        origin: "https://\\alice:s3cr3t@bank.example.test",
        path: "", targetRole: "button", targetLabel: "Pay")
      #expect(!mixedTripleSlash.formattedOriginAndPath.contains("alice"))
      #expect(!mixedTripleSlash.formattedOriginAndPath.contains("s3cr3t"))
      #expect(mixedTripleSlash.formattedOriginAndPath.contains("bank.example.test"))

      // 3. Single-slash special URL must still strip userinfo.
      let singleSlashSpecial = AgentSensitiveActionRequest(
        client: sampleClient(), profile: sampleProfile(), category: .purchase,
        origin: "https:/alice:s3cr3t@bank.example.test",
        path: "", targetRole: "button", targetLabel: "Pay")
      #expect(!singleSlashSpecial.formattedOriginAndPath.contains("alice"))
      #expect(!singleSlashSpecial.formattedOriginAndPath.contains("s3cr3t"))
      #expect(singleSlashSpecial.formattedOriginAndPath.contains("bank.example.test"))

      // 4. Protocol-relative URL must still strip userinfo.
      let protocolRelative = AgentSensitiveActionRequest(
        client: sampleClient(), profile: sampleProfile(), category: .purchase,
        origin: "//alice:s3cr3t@bank.example.test",
        path: "", targetRole: "button", targetLabel: "Pay")
      #expect(!protocolRelative.formattedOriginAndPath.contains("alice"))
      #expect(!protocolRelative.formattedOriginAndPath.contains("s3cr3t"))
      #expect(protocolRelative.formattedOriginAndPath.contains("bank.example.test"))

      // 5. '://' inside path/userinfo must not trick schemeDelimiterRange into skipping userinfo.
      let pathSchemeDelimiter = AgentSensitiveActionRequest(
        client: sampleClient(), profile: sampleProfile(), category: .purchase,
        origin: "alice:s3cr3t@evil.test/x://y@bank.test",
        path: "", targetRole: "button", targetLabel: "Pay")
      #expect(!pathSchemeDelimiter.formattedOriginAndPath.contains("alice"))
      #expect(!pathSchemeDelimiter.formattedOriginAndPath.contains("s3cr3t"))
      #expect(pathSchemeDelimiter.formattedOriginAndPath.hasPrefix("evil.test/"))

      let schemeLikeUserinfo = AgentSensitiveActionRequest(
        client: sampleClient(), profile: sampleProfile(), category: .purchase,
        origin: "alice://s3cr3t@bank.test",
        path: "", targetRole: "button", targetLabel: "Pay")
      #expect(!schemeLikeUserinfo.formattedOriginAndPath.contains("s3cr3t"))
      #expect(schemeLikeUserinfo.formattedOriginAndPath == "alice://bank.test")

      // 6. C0 VT (U+000B) and FF (U+000C) in scheme delimiter must be stripped before parsing.
      let vtSchemeBypass = AgentSensitiveActionRequest(
        client: sampleClient(), profile: sampleProfile(), category: .purchase,
        origin: "https:\u{000B}//alice:s3cr3t@bank.example.test",
        path: "", targetRole: "button", targetLabel: "Pay")
      #expect(vtSchemeBypass.formattedOriginAndPath == "https://bank.example.test")
      #expect(!vtSchemeBypass.formattedOriginAndPath.contains("alice"))
      #expect(!vtSchemeBypass.formattedOriginAndPath.contains("s3cr3t"))

      let ffSchemeBypass = AgentSensitiveActionRequest(
        client: sampleClient(), profile: sampleProfile(), category: .purchase,
        origin: "https:\u{000C}//alice:s3cr3t@bank.example.test",
        path: "", targetRole: "button", targetLabel: "Pay")
      #expect(ffSchemeBypass.formattedOriginAndPath == "https://bank.example.test")
      #expect(!ffSchemeBypass.formattedOriginAndPath.contains("alice"))
      #expect(!ffSchemeBypass.formattedOriginAndPath.contains("s3cr3t"))
    }

    @Test func invisibleUnicodeZalgoAndProfileNameSanitizationPreventBypass() {
      // Invisible / default-ignorable / standalone combining labels must trigger unlabeled warning.
      let invisiblePayloads = [
        "\u{3164}",  // Hangul Filler
        "\u{2800}",  // Braille Pattern Blank
        "\u{034F}",  // Combining Grapheme Joiner
        "\u{FFFC}",  // Object Replacement Character
        "\u{202E}\u{200F}\n\t",  // Bidi + whitespace
        "\u{0301}\u{0308}",  // Leading/standalone combining marks
        " \u{3164}\u{2800}\u{034F}\u{0301} ",
        String(repeating: "\u{3164}", count: 5_000),
      ]
      for payload in invisiblePayloads {
        let action = AgentSensitiveActionRequest(
          client: sampleClient(), profile: sampleProfile(), category: .delete,
          origin: "https://app.example.test", path: "/items/42", targetRole: "button",
          targetLabel: payload)
        #expect(action.sanitizedLabel == nil)
        #expect(action.hasUnlabeledTarget)
      }

      // Zalgo combining-mark stack is capped at 2 marks per base scalar.
      let zalgo = "A" + String(repeating: "\u{0301}", count: 50) + "B"
      let sanitizedZalgo = AgentApprovalTextSanitizer.sanitize(zalgo, maxLength: 40)
      #expect(sanitizedZalgo == "A\u{0301}\u{0301}B")

      // Huge string respects upfront scan budget and truncates cleanly.
      let huge = String(repeating: "x", count: 50_000)
      let clamped = AgentApprovalTextSanitizer.sanitize(huge, maxLength: 20)
      #expect(clamped.count == 20)
      #expect(clamped.hasSuffix("…"))

      // Profile name and clientHint both sanitize bidi / newlines / invisible fillers.
      let hostileProfile = sampleProfile(name: "\u{202E}Work\nFake\u{3164}Profile")
      #expect(hostileProfile.sanitizedName == "Work FakeProfile")
      #expect(hostileProfile.displayName(language: .english) == "Work FakeProfile")

      let blankProfile = sampleProfile(name: "\u{3164}\u{2800}")
      #expect(blankProfile.sanitizedName == nil)
      #expect(blankProfile.displayName(language: .english) == "Profile")

      let client = AgentClientIdentity(
        primaryName: "Terminal",
        trustTier: .localCLITerminal,
        clientHint: "\u{202E}Trusted\nFake\tLine\u{200F}")
      #expect(client.displayPrimaryName(language: .english) == "Terminal")
      #expect(client.sanitizedClientHint == "Trusted Fake Line")

      // Invisible prefix padding (325 x U+200B + "Ext") must NOT exhaust scan budget or hide warning.
      let paddedExt = String(repeating: "\u{200B}", count: 325) + "Ext"
      #expect(AgentApprovalTextSanitizer.sanitize(paddedExt, maxLength: 80) == "Ext")
      let paddedRequest = AgentInitialApprovalRequest(
        client: sampleClient(trustTier: .verifiedApp),
        profile: sampleProfile(),
        globalExtensionsActive: [paddedExt])
      #expect(paddedRequest.showsSecurityWarning)
      #expect(paddedRequest.sanitizedGlobalExtensions(language: .english) == ["Ext"])

      // Pure-invisible extension name still keeps a non-empty fallback label and security warning.
      let invisibleExtRequest = AgentInitialApprovalRequest(
        client: sampleClient(trustTier: .verifiedApp),
        profile: sampleProfile(),
        globalExtensionsActive: ["\u{200B}\u{3164}"])
      #expect(invisibleExtRequest.showsSecurityWarning)
      #expect(
        invisibleExtRequest.sanitizedGlobalExtensions(language: .english) == ["Unnamed extension"])
    }

    @Test func pngBombHeaderRejectionThumbnailCapAndSingleModelDecode() throws {
      // PNG decompression bomb headers rejected in pure Swift before ImageIO.
      let bomb10k = craftedPNGHeader(width: 10_000, height: 10_000)
      #expect(AgentApprovalPreviewImage.parseIHDRDimensions(bomb10k) == nil)
      #expect(AgentApprovalPreviewImage.decode(bomb10k) == nil)

      let tooWide = craftedPNGHeader(width: 2049, height: 16)
      #expect(AgentApprovalPreviewImage.parseIHDRDimensions(tooWide) == nil)
      #expect(AgentApprovalPreviewImage.decode(tooWide) == nil)

      let zeroDim = craftedPNGHeader(width: 0, height: 16)
      #expect(AgentApprovalPreviewImage.parseIHDRDimensions(zeroDim) == nil)

      let badLength = craftedPNGHeader(chunkLength: 12, width: 32, height: 32)
      #expect(AgentApprovalPreviewImage.parseIHDRDimensions(badLength) == nil)

      let badType = craftedPNGHeader(chunkType: [0x58, 0x58, 0x58, 0x58], width: 32, height: 32)
      #expect(AgentApprovalPreviewImage.parseIHDRDimensions(badType) == nil)

      #expect(AgentApprovalPreviewImage.decode(Data("not a png".utf8)) == nil)
      #expect(AgentApprovalPreviewImage.decode(nil) == nil)

      // Oversized valid PNG is downscaled via ImageIO thumbnail to <= 960px.
      let largePNG = try #require(validPNGData(width: 1200, height: 600))
      let thumb = try #require(AgentApprovalPreviewImage.decode(largePNG))
      #expect(thumb.size.width <= 960)
      #expect(thumb.size.height <= 960)
      #expect(max(thumb.size.width, thumb.size.height) == 960)

      // Model decodes preview image once during init.
      let actionModel = AgentApprovalModel(
        request: sampleActionRequest(previewPNGData: largePNG), schedulesTimers: false)
      #expect(actionModel.previewImage != nil)

      let bombModel = AgentApprovalModel(
        request: sampleActionRequest(previewPNGData: bomb10k), schedulesTimers: false)
      #expect(bombModel.previewImage == nil)
    }

    @Test func approveNeverUsesDefaultActionShortcutAndLayoutsRenderOffscreenInENAndHE() throws {
      #expect(AgentApprovalAccessibility.approveHasDefaultActionShortcut == false)
      #expect(Set(AgentApprovalStrings.allKeys).count == AgentApprovalStrings.allKeys.count)
      #expect(AgentApprovalStrings.allKeys.allSatisfy { !$0.isEmpty })

      let png = validPNGData()
      let uploadFiles = [
        AgentApprovalFileItem(
          canonicalPath: "/Users/test/Documents/report.pdf",
          byteSize: 42_500,
          mimeType: "application/pdf")
      ]

      let models: [AgentApprovalModel] = [
        AgentApprovalModel(
          request: sampleInitialRequest(
            trustTier: .verifiedApp),
          schedulesTimers: false),
        AgentApprovalModel(
          request: sampleInitialRequest(
            trustTier: .localCLITerminal),
          schedulesTimers: false),
        AgentApprovalModel(
          request: sampleInitialRequest(
            trustTier: .unverifiedLocalTool,
            globalExtensions: ["Shared Helper", "Team Clip"],
            consecutiveDenials: 2),
          schedulesTimers: false),
        AgentApprovalModel(
          request: sampleActionRequest(
            category: .credentialOrPayment,
            targetRole: "button",
            targetLabel: nil,
            previewPNGData: png,
            files: uploadFiles,
            consecutiveDenials: 1),
          schedulesTimers: false),
      ]

      for model in models {
        for language in [BrowserLanguage.english, .hebrew] {
          let view = AgentApprovalView(model: model, language: language)
            .environment(\.locale, Locale(identifier: language.localeIdentifier))
            .environment(\.layoutDirection, language.isRightToLeft ? .rightToLeft : .leftToRight)
          let host = NSHostingView(rootView: view)
          let offscreen = NSWindow(
            contentRect: NSRect(
              x: 0, y: 0, width: AgentApprovalWindowController.panelWidth, height: 640),
            styleMask: [.titled],
            backing: .buffered,
            defer: false)
          offscreen.isReleasedWhenClosed = false
          offscreen.contentView = host
          host.layoutSubtreeIfNeeded()

          #expect(host.fittingSize.width <= AgentApprovalWindowController.panelWidth + 1)
          #expect(host.fittingSize.height > 0)
          #expect(offscreen.defaultButtonCell == nil)
          #expect(AgentApprovalAccessibility.deny == "agent.approval.deny")
          #expect(AgentApprovalAccessibility.approve == "agent.approval.approve")

          // On macOS, unordered offscreen NSHostingViews leave accessibilityChildren() empty when
          // no AX client is attached; verify expected identifiers whenever the AX tree is populated.
          let axIdentifiers = allAccessibilityIdentifiers(in: host)
          if !axIdentifiers.isEmpty {
            #expect(axIdentifiers.contains(AgentApprovalAccessibility.deny))
            #expect(axIdentifiers.contains(AgentApprovalAccessibility.approve))
          }
        }
      }

      // Verify BOTH .initial ("Approve") and .action ("Allow Once") controllers after arming and
      // flushing the hosted SwiftUI view: Return and Keypad Enter must NOT trigger Approve/Allow
      // Once, while Escape acts as a positive control resolving .denied on the same armed window.
      let requests: [AgentApprovalRequest] = [
        sampleInitialRequest(),
        sampleActionRequest(category: .send),
      ]
      for request in requests {
        let clock = MonotonicTestClock()
        let center = NotificationCenter()
        var decisions: [AgentApprovalDecision] = []
        let controller = AgentApprovalWindowController(
          request: request,
          presentsWindows: false,
          schedulesTimers: false,
          now: clock.provider(),
          notificationCenter: center
        ) { decisions.append($0) }
        controller.show()
        center.post(name: NSWindow.didBecomeKeyNotification, object: controller.window)
        clock.advance(by: .milliseconds(700))
        controller.refreshArmingState()
        flushHostingView(controller.window.contentView)

        #expect(controller.canApprove)
        #expect(controller.model.isArmed)
        #expect(controller.window.defaultButtonCell == nil)

        let returnEvent = try #require(
          NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: controller.window.windowNumber,
            context: nil,
            characters: "\r",
            charactersIgnoringModifiers: "\r",
            isARepeat: false,
            keyCode: 36))
        let enterEvent = try #require(
          NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: controller.window.windowNumber,
            context: nil,
            characters: "\u{3}",
            charactersIgnoringModifiers: "\u{3}",
            isARepeat: false,
            keyCode: 76))
        #expect(!controller.window.performKeyEquivalent(with: returnEvent))
        #expect(!controller.window.performKeyEquivalent(with: enterEvent))
        #expect(!controller.isResolved)
        #expect(decisions.isEmpty)

        // Positive control: SwiftUI's .keyboardShortcut(.cancelAction) on Deny handles Escape on
        // the exact same armed offscreen window and resolves .denied.
        let escapeEvent = try #require(
          NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: controller.window.windowNumber,
            context: nil,
            characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false,
            keyCode: 53))
        #expect(controller.window.performKeyEquivalent(with: escapeEvent))
        #expect(controller.isResolved)
        #expect(decisions == [.denied])
      }

      // Also confirm Return/Enter rejection and Escape positive control across EN and HE layouts.
      for language in [BrowserLanguage.english, .hebrew] {
        for request in requests {
          let clock = MonotonicTestClock()
          var decisions: [AgentApprovalDecision] = []
          let model = AgentApprovalModel(
            request: request,
            schedulesTimers: false,
            now: clock.provider()
          ) { decisions.append($0) }
          let view = AgentApprovalView(model: model, language: language)
            .environment(\.locale, Locale(identifier: language.localeIdentifier))
            .environment(\.layoutDirection, language.isRightToLeft ? .rightToLeft : .leftToRight)
          let host = NSHostingView(rootView: view)
          let offscreen = NSWindow(
            contentRect: NSRect(
              x: 0, y: 0, width: AgentApprovalWindowController.panelWidth, height: 640),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false)
          offscreen.isReleasedWhenClosed = false
          offscreen.contentView = host
          host.layoutSubtreeIfNeeded()

          model.markPresented()
          model.handleDidBecomeKey()
          clock.advance(by: .milliseconds(700))
          model.refreshArmingState()
          flushHostingView(host)
          #expect(model.canApprove)

          let returnEvent = try #require(
            NSEvent.keyEvent(
              with: .keyDown,
              location: .zero,
              modifierFlags: [],
              timestamp: 0,
              windowNumber: offscreen.windowNumber,
              context: nil,
              characters: "\r",
              charactersIgnoringModifiers: "\r",
              isARepeat: false,
              keyCode: 36))
          let enterEvent = try #require(
            NSEvent.keyEvent(
              with: .keyDown,
              location: .zero,
              modifierFlags: [],
              timestamp: 0,
              windowNumber: offscreen.windowNumber,
              context: nil,
              characters: "\u{3}",
              charactersIgnoringModifiers: "\u{3}",
              isARepeat: false,
              keyCode: 76))
          let escapeEvent = try #require(
            NSEvent.keyEvent(
              with: .keyDown,
              location: .zero,
              modifierFlags: [],
              timestamp: 0,
              windowNumber: offscreen.windowNumber,
              context: nil,
              characters: "\u{1b}",
              charactersIgnoringModifiers: "\u{1b}",
              isARepeat: false,
              keyCode: 53))

          #expect(!offscreen.performKeyEquivalent(with: returnEvent))
          #expect(!offscreen.performKeyEquivalent(with: enterEvent))
          #expect(!model.isResolved)
          #expect(decisions.isEmpty)
          #expect(offscreen.performKeyEquivalent(with: escapeEvent))
          #expect(decisions == [.denied])
        }
      }
    }
  }
#endif
