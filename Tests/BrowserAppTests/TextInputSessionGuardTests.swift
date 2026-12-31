// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import XCTest
import os

@testable import ArcusisBrowser

@MainActor
private final class FakeTextInputEnvironment: TextInputSessionEnvironment {
  var isAppActive = true
  var isSecureInputEnabled = false
  var currentPID: Int32 = 4242
  var hasCurrentInputContext = true
  var allWindows: [NSWindow] = []

  var firstResponderOwner: NSView?
  var inputContextOwnerView: NSView?
  var inputContextOwnerWindow: NSWindow?

  var events: [String] = []
  var endedEditingWindows: [ObjectIdentifier] = []
  var resignedWindows: [ObjectIdentifier] = []
  var loggedWarnings: [String] = []
  var secureInputSnapshot = SecureInputSnapshot(
    isEnabled: false, holderPID: nil, autoFillPanelPIDs: [])

  var markedText: String?
  var hasFirstResponder = true

  func isFirstResponderOwned(by pageView: NSView, in window: NSWindow) -> Bool {
    guard let owner = firstResponderOwner else { return false }
    return owner === pageView || owner.isDescendant(of: pageView)
  }

  func currentInputContextBelongs(to pageView: NSView) -> Bool {
    guard let owner = inputContextOwnerView else { return false }
    return owner === pageView || owner.isDescendant(of: pageView)
  }

  func currentInputContextBelongs(to window: NSWindow) -> Bool {
    inputContextOwnerWindow === window
  }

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
    endedEditingWindows.append(ObjectIdentifier(window))
    events.append("endEditing")
  }

  func resignFirstResponder(in window: NSWindow) {
    resignedWindows.append(ObjectIdentifier(window))
    hasFirstResponder = false
    firstResponderOwner = nil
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
  private func makeWindow() -> NSWindow {
    NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
      styleMask: [.titled], backing: .buffered, defer: true)
  }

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
    env.isSecureInputEnabled = true
    env.secureInputSnapshot = SecureInputSnapshot(
      isEnabled: true, holderPID: env.currentPID, autoFillPanelPIDs: [])
    let guardObj = TextInputSessionGuard(environment: env)

    let triggered = guardObj.enforceBackgroundSecureInputGuard(reason: "active-check")
    XCTAssertFalse(triggered)
    XCTAssertTrue(env.events.isEmpty)
    XCTAssertTrue(env.loggedWarnings.isEmpty)
  }

  func testTabSwitchOnlyDeactivatesWhenDepartingPageOwnsInputContext() {
    let env = FakeTextInputEnvironment()
    let departingPage = NSView()
    let otherWindowPage = NSView()
    let guardObj = TextInputSessionGuard(environment: env)

    env.inputContextOwnerView = otherWindowPage
    guardObj.deactivateForTabSwitch(departingPageView: departingPage)
    XCTAssertTrue(env.events.isEmpty)

    env.inputContextOwnerView = departingPage
    guardObj.deactivateForTabSwitch(departingPageView: departingPage)
    XCTAssertEqual(env.events, ["deactivate", "updateWindows"])
    XCTAssertTrue(env.hasFirstResponder)
  }

  func testNilPageViewForSleepingOrGoneTabLeavesAddressBarUntouched() {
    let env = FakeTextInputEnvironment()
    let window = makeWindow()
    let addressBarField = NSView()
    env.firstResponderOwner = addressBarField
    env.inputContextOwnerView = addressBarField
    env.inputContextOwnerWindow = window
    env.markedText = "shaar.app"
    let guardObj = TextInputSessionGuard(environment: env)

    let pageHadKeyboard = guardObj.endSessionForDepartingPage(
      nil, in: window, reason: "tab-close")

    XCTAssertFalse(pageHadKeyboard)
    XCTAssertTrue(env.events.isEmpty, "Closing a sleeping/gone tab must never touch the window")
    XCTAssertEqual(env.markedText, "shaar.app")
    XCTAssertTrue(env.hasFirstResponder)
  }

  func testDocumentCommitWithSecureInputOffNeverResignsOrRefocuses() {
    let env = FakeTextInputEnvironment()
    let window = makeWindow()
    let pageView = NSView()
    env.isSecureInputEnabled = false
    env.firstResponderOwner = pageView
    env.inputContextOwnerView = pageView
    let guardObj = TextInputSessionGuard(environment: env)

    let pageHadKeyboard = guardObj.endSessionForDepartingPage(
      pageView, in: window, reason: "document-committed", onlyIfSecureInputEnabled: true)

    XCTAssertFalse(pageHadKeyboard)
    XCTAssertTrue(
      env.events.isEmpty, "Normal non-password navigation must not emit blur/focus/VoiceOver churn")
    XCTAssertTrue(env.hasFirstResponder)
  }

  func testDocumentCommitWithSecureInputOnResignsAndReportsKeyboardForTakeFreeKeyboard() {
    let env = FakeTextInputEnvironment()
    let window = makeWindow()
    let pageView = NSView()
    env.isSecureInputEnabled = true
    env.firstResponderOwner = pageView
    env.inputContextOwnerView = pageView
    env.markedText = "שלום"
    let guardObj = TextInputSessionGuard(environment: env)

    let pageHadKeyboard = guardObj.endSessionForDepartingPage(
      pageView, in: window, reason: "document-committed", onlyIfSecureInputEnabled: true)

    XCTAssertTrue(pageHadKeyboard)
    XCTAssertEqual(
      env.events,
      ["endEditing", "makeFirstResponder(nil)", "discardMarkedText", "deactivate", "updateWindows"])
    XCTAssertNil(env.markedText)
    XCTAssertFalse(env.hasFirstResponder)
  }

  func testDepartingPageNeverTouchesShaarUIFieldSuchAsAddressBarOrFindBar() {
    let env = FakeTextInputEnvironment()
    let window = makeWindow()
    let pageView = NSView()
    let addressBarField = NSView()
    env.isSecureInputEnabled = true
    env.firstResponderOwner = addressBarField
    env.inputContextOwnerView = addressBarField
    env.markedText = "shaar.app"
    let guardObj = TextInputSessionGuard(environment: env)

    let pageHadKeyboard = guardObj.endSessionForDepartingPage(
      pageView, in: window, reason: "document-committed", onlyIfSecureInputEnabled: true)

    XCTAssertFalse(pageHadKeyboard)
    XCTAssertTrue(env.events.isEmpty)
    XCTAssertEqual(env.markedText, "shaar.app")
    XCTAssertTrue(env.hasFirstResponder)
  }

  func testDepartingPageAndClosingWindowBNeverTouchWindowAInputContextOrIME() {
    let env = FakeTextInputEnvironment()
    let windowA = makeWindow()
    let windowB = makeWindow()
    let pageA = NSView()
    let pageB = NSView()
    env.firstResponderOwner = pageA
    env.inputContextOwnerView = pageA
    env.inputContextOwnerWindow = windowA
    env.markedText = "にほんご"
    let guardObj = TextInputSessionGuard(environment: env)

    let pageHadKeyboard = guardObj.endSessionForDepartingPage(
      pageB, in: windowB, reason: "tab-close")

    XCTAssertFalse(pageHadKeyboard)
    XCTAssertTrue(env.events.isEmpty)
    XCTAssertEqual(env.markedText, "にほんご")

    guardObj.endSessionForClosingWindow(windowB, reason: "window-close")
    XCTAssertEqual(env.events, ["endEditing", "makeFirstResponder(nil)", "updateWindows"])
    XCTAssertEqual(env.markedText, "にほんご")
  }

  func testTakeFreeKeyboardLeavesFocusedTextFieldUntouched() throws {
    @MainActor
    final class FakePageKeyboard: PageKeyboard {
      var store: BrowserStore?
      var isClosed = false
      var view: NSView?
      var focusedTabIDs: [UUID] = []
      func pageView(for id: UUID) -> NSView? { view }
      func focusInEngine(_ id: UUID) { focusedTabIDs.append(id) }
    }

    let window = makeWindow()
    let pageView = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 50))
    let field = NSTextField(frame: NSRect(x: 10, y: 60, width: 120, height: 24))
    window.contentView?.addSubview(pageView)
    window.contentView?.addSubview(field)
    XCTAssertTrue(window.makeFirstResponder(field))

    let tabID = UUID()
    let store = BrowserStore(
      privateSession: try BrowserSession.privateWindow(sourceProfileID: UUID(), firstTabID: tabID))
    let keyboard = FakePageKeyboard()
    keyboard.store = store
    keyboard.view = pageView

    keyboard.takeFreeKeyboard(for: tabID)

    XCTAssertTrue(
      keyboard.focusedTabIDs.isEmpty,
      "takeFreeKeyboard must not steal focus when a text field like the address bar is first responder"
    )
    XCTAssertTrue(
      (window.firstResponder as? NSView)?.isDescendant(of: field) == true
        || window.firstResponder === field
    )
  }

  func testApplicationWillTerminateTearsDownSeveralWindowsEachExactlyOnce() {
    let env = FakeTextInputEnvironment()
    let winA = makeWindow()
    let winB = makeWindow()
    let winC = makeWindow()
    env.allWindows = [winA, winB, winC]
    let guardObj = TextInputSessionGuard(environment: env)

    guardObj.handleApplicationWillTerminate()

    let expectedIDs = [ObjectIdentifier(winA), ObjectIdentifier(winB), ObjectIdentifier(winC)]
    XCTAssertEqual(env.endedEditingWindows, expectedIDs)
    XCTAssertEqual(env.resignedWindows, expectedIDs)
    XCTAssertEqual(
      env.events,
      [
        "endEditing", "makeFirstResponder(nil)",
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

  func testSharedARCRunWithHardCapCompletesFastCleanupAndAbortsStalledCleanupWithin200ms() {
    let fastExited = expectation(description: "fast cleanup exits immediately")
    let fastCleanupRan = OSAllocatedUnfairLock(initialState: false)
    ARCRunWithHardCap(
      0.2,
      { fastCleanupRan.withLock { $0 = true } },
      { fastExited.fulfill() }
    )
    wait(for: [fastExited], timeout: 1.0)
    XCTAssertTrue(fastCleanupRan.withLock { $0 })

    let stalledExited = expectation(description: "stalled cleanup capped at 200ms")
    let unblock = DispatchSemaphore(value: 0)
    let start = ContinuousClock.now
    DispatchQueue.global(qos: .userInitiated).async {
      ARCRunWithHardCap(
        0.2,
        { _ = unblock.wait(timeout: .now() + 2.0) },
        { stalledExited.fulfill() }
      )
    }
    wait(for: [stalledExited], timeout: 1.0)
    let elapsed = ContinuousClock.now - start
    unblock.signal()
    XCTAssertLessThan(elapsed, .milliseconds(600), "200ms cap must prevent hang")
  }

  func testInstallAppLifecycleObserversRoutesPrivateNotificationCenterEvents() {
    let env = FakeTextInputEnvironment()
    env.allWindows = [makeWindow()]
    let guardObj = TextInputSessionGuard(environment: env)
    let center = NotificationCenter()

    guardObj.installAppLifecycleObservers(in: center)
    // Calling twice is idempotent and does not register duplicate observers.
    guardObj.installAppLifecycleObservers(in: center)

    env.isAppActive = false
    center.post(name: NSApplication.didResignActiveNotification, object: nil)
    XCTAssertEqual(env.events, ["deactivate"])

    env.isAppActive = true
    center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    XCTAssertEqual(env.events, ["deactivate", "activate"])

    center.post(name: NSApplication.willTerminateNotification, object: nil)
    XCTAssertEqual(
      env.events,
      [
        "deactivate", "activate",
        "endEditing", "makeFirstResponder(nil)", "discardMarkedText", "deactivate", "updateWindows",
      ])
  }

  func testGuardEdgeBranchesForResignBecomeClosingWindowAndBackgroundDefense() {
    let env = FakeTextInputEnvironment()
    let guardObj = TextInputSessionGuard(environment: env)

    // Resign when no input context is active -> becomeActive is a no-op.
    env.hasCurrentInputContext = false
    env.isAppActive = false
    guardObj.handleApplicationDidResignActive()
    env.isAppActive = true
    guardObj.handleApplicationDidBecomeActive()
    XCTAssertTrue(env.events.isEmpty)

    // Background defense: no holder PID or unrelated PID -> does not fire.
    env.isAppActive = false
    env.secureInputSnapshot = SecureInputSnapshot(
      isEnabled: true, holderPID: nil, autoFillPanelPIDs: [])
    XCTAssertFalse(guardObj.enforceBackgroundSecureInputGuard(reason: "no-pid"))
    env.secureInputSnapshot = SecureInputSnapshot(
      isEnabled: true, holderPID: 7777, autoFillPanelPIDs: [8888])
    XCTAssertFalse(guardObj.enforceBackgroundSecureInputGuard(reason: "other-pid"))
    XCTAssertTrue(env.events.isEmpty)

    // Background defense: held by Shaar PID directly -> deactivates once and logs.
    env.secureInputSnapshot = SecureInputSnapshot(
      isEnabled: true, holderPID: env.currentPID, autoFillPanelPIDs: [])
    XCTAssertTrue(guardObj.enforceBackgroundSecureInputGuard(reason: "shaar-pid"))
    XCTAssertEqual(env.events, ["deactivate"])
    XCTAssertEqual(env.loggedWarnings.count, 1)

    // Closing nil window is a no-op; closing window that owns input context discards & deactivates.
    env.events.removeAll()
    guardObj.endSessionForClosingWindow(nil, reason: "nil-window")
    XCTAssertTrue(env.events.isEmpty)

    let closingWindow = makeWindow()
    env.inputContextOwnerWindow = closingWindow
    guardObj.endSessionForClosingWindow(closingWindow, reason: "owned-window")
    XCTAssertEqual(
      env.events,
      ["endEditing", "makeFirstResponder(nil)", "discardMarkedText", "deactivate", "updateWindows"])

    // Departing page owns input context without being first responder -> cleans context only.
    env.events.removeAll()
    let pageView = NSView()
    env.firstResponderOwner = nil
    env.inputContextOwnerView = pageView
    let hadKeyboard = guardObj.endSessionForDepartingPage(
      pageView, in: closingWindow, reason: "tab-close")
    XCTAssertFalse(hadKeyboard)
    XCTAssertEqual(env.events, ["discardMarkedText", "deactivate", "updateWindows"])
  }

  func testLiveTextInputSessionEnvironmentFirstResponderAndSnapshotConsistency() {
    let env = LiveTextInputSessionEnvironment()
    XCTAssertEqual(env.currentPID, getpid())
    XCTAssertFalse(env.isAppActive)

    let window = makeWindow()
    let pageView = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    let childView = NSTextField(frame: NSRect(x: 10, y: 10, width: 80, height: 24))
    let otherView = NSTextField(frame: NSRect(x: 10, y: 50, width: 80, height: 24))
    pageView.addSubview(childView)
    window.contentView?.addSubview(pageView)
    window.contentView?.addSubview(otherView)

    XCTAssertTrue(window.makeFirstResponder(childView))
    XCTAssertTrue(env.isFirstResponderOwned(by: pageView, in: window))
    XCTAssertFalse(env.isFirstResponderOwned(by: otherView, in: window))
    XCTAssertFalse(env.currentInputContextBelongs(to: pageView))
    XCTAssertFalse(env.currentInputContextBelongs(to: window))

    env.endEditing(in: window)
    env.resignFirstResponder(in: window)
    XCTAssertFalse(env.isFirstResponderOwned(by: pageView, in: window))

    let snapshot = env.readSecureInputSnapshot()
    XCTAssertEqual(snapshot.isEnabled, env.isSecureInputEnabled)
    XCTAssertFalse(snapshot.autoFillPanelPIDs.contains(env.currentPID))
  }

  func testDocumentCommitSkipsResignWhenUnrelatedProcessHoldsSecureInput() {
    let env = FakeTextInputEnvironment()
    let guardObj = TextInputSessionGuard(environment: env)
    let window = NSWindow()
    let pageView = NSView()
    env.isSecureInputEnabled = true
    env.secureInputSnapshot = SecureInputSnapshot(
      isEnabled: true, holderPID: 9999, autoFillPanelPIDs: [])
    env.firstResponderOwner = pageView
    env.inputContextOwnerView = pageView

    let resigned = guardObj.endSessionForDepartingPage(
      pageView, in: window, reason: "document-committed", onlyIfSecureInputEnabled: true)

    XCTAssertFalse(resigned)
    XCTAssertTrue(env.events.isEmpty)
  }
}
