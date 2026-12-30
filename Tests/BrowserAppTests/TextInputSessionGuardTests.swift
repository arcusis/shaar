// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import os
import XCTest

@testable import ArcusisBrowser

@MainActor
private final class FakeTextInputEnvironment: TextInputSessionEnvironment {
  var isAppActive = true
  var currentPID: Int32 = 4242
  var hasCurrentInputContext = true
  var allWindows: [NSWindow] = []

  var events: [String] = []
  var loggedWarnings: [String] = []
  var secureInputSnapshot = SecureInputSnapshot(isEnabled: false, holderPID: nil, autoFillPanelPIDs: [])

  // Simulated IME marked text & cursor/first-responder state to verify counter-tests.
  var markedText: String?
  var hasFirstResponder = true

  func deactivateCurrentInputContext() {
    events.append("deactivate")
  }

  func activateCurrentInputContext() {
    events.append("activate")
  }

  func discardMarkedTextInCurrentInputContext() {
    markedText = nil
    events.append("discardMarkedText")
  }

  func endEditing(in window: NSWindow) {
    events.append("endEditing")
  }

  func resignFirstResponder(in window: NSWindow) {
    hasFirstResponder = false
    events.append("makeFirstResponder(nil)")
  }

  func updateWindows() {
    events.append("updateWindows")
  }

  func readSecureInputSnapshot() -> SecureInputSnapshot {
    secureInputSnapshot
  }

  func logWarning(_ message: String) {
    loggedWarnings.append(message)
  }
}

@MainActor
final class TextInputSessionGuardTests: XCTestCase {
  func testAppSwitchOnlyDeactivatesAndReactivatesPreservingCursorAndHebrewJapaneseIME() {
    for sample in ["שלום", "にほんご"] {
      let env = FakeTextInputEnvironment()
      env.markedText = sample
      env.hasFirstResponder = true
      let guardObj = TextInputSessionGuard(environment: env)

      env.isAppActive = false
      guardObj.handleApplicationDidResignActive()

      XCTAssertEqual(env.events, ["deactivate"])
      XCTAssertEqual(env.markedText, sample, "IME marked text must survive app switch")
      XCTAssertTrue(env.hasFirstResponder, "First responder / cursor must survive app switch")

      env.isAppActive = true
      guardObj.handleApplicationDidBecomeActive()
      XCTAssertEqual(env.events, ["deactivate", "activate"])
      XCTAssertEqual(env.markedText, sample)
      XCTAssertTrue(env.hasFirstResponder)
    }
  }

  func testCounterTestSecureInputStaysUntouchedWhilePersonTypesPasswordInFront() {
    let env = FakeTextInputEnvironment()
    env.isAppActive = true
    env.secureInputSnapshot = SecureInputSnapshot(
      isEnabled: true, holderPID: env.currentPID, autoFillPanelPIDs: [])
    let guardObj = TextInputSessionGuard(environment: env)

    let triggered = guardObj.enforceBackgroundSecureInputGuard(reason: "active-check")
    XCTAssertFalse(triggered)
    XCTAssertTrue(env.events.isEmpty)
    XCTAssertTrue(env.loggedWarnings.isEmpty)
  }

  func testTabSwitchOnlyDeactivatesInputContextKeepingPageFocusRemembered() {
    let env = FakeTextInputEnvironment()
    env.hasFirstResponder = true
    let guardObj = TextInputSessionGuard(environment: env)

    guardObj.deactivateForTabSwitch()

    XCTAssertEqual(env.events, ["deactivate", "updateWindows"])
    XCTAssertTrue(env.hasFirstResponder)
  }

  func testDepartingPageEndsEditingResignsDiscardsDeactivatesAndUpdatesWindows() {
    let env = FakeTextInputEnvironment()
    env.markedText = "שלום"
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
      styleMask: [.titled], backing: .buffered, defer: true)
    let guardObj = TextInputSessionGuard(environment: env)

    guardObj.endSessionForDepartingPage(in: window, reason: "tab-close")

    XCTAssertEqual(
      env.events,
      ["endEditing", "makeFirstResponder(nil)", "discardMarkedText", "deactivate", "updateWindows"])
    XCTAssertNil(env.markedText)
    XCTAssertFalse(env.hasFirstResponder)
  }

  func testApplicationWillTerminateTearsDownAllWindows() {
    let env = FakeTextInputEnvironment()
    let winA = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
      styleMask: [.titled], backing: .buffered, defer: true)
    let winB = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
      styleMask: [.titled], backing: .buffered, defer: true)
    env.allWindows = [winA, winB]
    let guardObj = TextInputSessionGuard(environment: env)

    guardObj.handleApplicationWillTerminate()

    XCTAssertEqual(
      env.events,
      [
        "endEditing", "makeFirstResponder(nil)",
        "endEditing", "makeFirstResponder(nil)",
        "discardMarkedText", "deactivate", "updateWindows",
      ])
  }

  func testSecondLineOfDefenseDeactivatesOnceAndLogsTimestampAndReasonWithZeroURLs() {
    let env = FakeTextInputEnvironment()
    env.isAppActive = false
    env.secureInputSnapshot = SecureInputSnapshot(
      isEnabled: true, holderPID: 9999, autoFillPanelPIDs: [9999])
    let fixedDate = Date(timeIntervalSince1970: 1_735_600_000)
    let guardObj = TextInputSessionGuard(environment: env, now: { fixedDate })

    let triggered = guardObj.enforceBackgroundSecureInputGuard(reason: "app-resign-active")

    XCTAssertTrue(triggered)
    XCTAssertEqual(env.events, ["deactivate"])
    XCTAssertEqual(env.loggedWarnings.count, 1)
    let logLine = env.loggedWarnings[0]
    XCTAssertTrue(logLine.contains("2024-12-30T23:06:40Z"), logLine)
    XCTAssertTrue(logLine.contains("reason=app-resign-active"), logLine)
    XCTAssertFalse(logLine.contains("http://"))
    XCTAssertFalse(logLine.contains("https://"))
  }

  func testRunWithHardCapCompletesFastCleanupAndAbortsStalledCleanupWithin200ms() {
    let fastExited = expectation(description: "fast cleanup exits immediately")
    let fastCleanupRan = OSAllocatedUnfairLock(initialState: false)
    TextInputSessionGuard.runWithHardCap(
      timeoutSeconds: 0.2,
      cleanup: { fastCleanupRan.withLock { $0 = true } },
      onExit: { fastExited.fulfill() }
    )
    wait(for: [fastExited], timeout: 1.0)
    XCTAssertTrue(fastCleanupRan.withLock { $0 })

    let stalledExited = expectation(description: "stalled cleanup capped at 200ms")
    let unblock = DispatchSemaphore(value: 0)
    let start = ContinuousClock.now
    DispatchQueue.global(qos: .userInitiated).async {
      TextInputSessionGuard.runWithHardCap(
        timeoutSeconds: 0.2,
        cleanup: { _ = unblock.wait(timeout: .now() + 2.0) },
        onExit: { stalledExited.fulfill() }
      )
    }
    wait(for: [stalledExited], timeout: 1.0)
    let elapsed = ContinuousClock.now - start
    unblock.signal()
    XCTAssertLessThan(elapsed, .milliseconds(600), "200ms cap must prevent hang")
  }
}
