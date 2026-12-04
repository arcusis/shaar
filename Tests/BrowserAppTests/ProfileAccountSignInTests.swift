// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct ProfileAccountSignInTests {
  @Test func missingSignInPageLoadingLabelIsLocalized() {
    #expect(
      ProfileAccountSignInAccessibility.loadingLabel == SettingsL10n.string("Loading sign-in…"))
  }

  @Test func loadingPageAccessibilityLabelIsLocalized() {
    #expect(
      ProfileAccountSignInAccessibility.loadingPageLabel(language: .english)
        == "Loading sign-in page…")
    #expect(
      ProfileAccountSignInAccessibility.loadingPageLabel(language: .hebrew)
        == "טעינת דף ההתחברות…")
  }

  @Test func hiddenSignInOwnsItsWindowUntilCancellationAndFinishesOnce() throws {
    let runtime = SignInWindowTestRuntime()
    let profile = BrowserProfile(id: UUID(), name: "Work")
    let flow = try ProfileAccountSignIn(
      events: BrowserRuntimeEvents(runtime: runtime), profile: profile,
      provider: .google, purpose: .signIn, visible: false)
    let windowID = try #require(flow.windowIDs.first)
    var finishCount = 0
    flow.onFinished = { account in
      #expect(account == nil)
      finishCount += 1
    }

    #expect(flow.ownsWindow(windowID))
    #expect(flow.windowIDs == [windowID])
    #expect(!flow.window.isVisible)

    flow.cancel()
    flow.cancel()
    #expect(finishCount == 1)
    #expect(runtime.closedIDs == [windowID])
  }

  @Test func cancellingSignInClosesOwnedPopupWindowsAndFinishesOnce() throws {
    let runtime = SignInWindowTestRuntime()
    let flow = try ProfileAccountSignIn(
      events: BrowserRuntimeEvents(runtime: runtime),
      profile: BrowserProfile(id: UUID(), name: "Work"),
      provider: .google, purpose: .signIn, visible: false)
    let primaryWindowID = flow.engine.windowID
    let popupWindowID = try #require(flow.requestedWindow(type: "popup"))
    var finishCount = 0
    flow.onFinished = { _ in finishCount += 1 }

    #expect(flow.ownsWindow(primaryWindowID))
    #expect(flow.ownsWindow(popupWindowID))
    #expect(flow.windowIDs == [primaryWindowID, popupWindowID])

    flow.cancel()
    flow.cancel()

    #expect(finishCount == 1)
    #expect(flow.windowIDs.isEmpty)
    #expect(!flow.ownsWindow(primaryWindowID))
    #expect(!flow.ownsWindow(popupWindowID))
    #expect(runtime.closedIDs == [popupWindowID, primaryWindowID])
  }
  @Test @MainActor
  func shaarHostWindowDropsChromiumRedispatchedKeyEvent() throws {
    let hostWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 520, height: 680),
      styleMask: [.titled, .closable], backing: .buffered, defer: false)
    hostWindow.isReleasedWhenClosed = false
    let dispatcher = MockChromiumCommandDispatcher()
    let hiddenBrowserWindow = MockCommandDispatchingWindow(dispatcher: dispatcher)
    hiddenBrowserWindow.isReleasedWhenClosed = false
    defer {
      hostWindow.close()
      hiddenBrowserWindow.close()
    }

    let ownKey = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
        windowNumber: hostWindow.windowNumber, context: nil, characters: "d",
        charactersIgnoringModifiers: "d", isARepeat: false, keyCode: 2))
    #expect(!ARCShaarShouldDropRedispatchedKeyEvent(hostWindow, ownKey))
    #expect(dispatcher.preSendCount == 0)

    let redispatchedKey = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 2,
        windowNumber: hiddenBrowserWindow.windowNumber, context: nil, characters: "d",
        charactersIgnoringModifiers: "d", isARepeat: false, keyCode: 2))
    dispatcher.redispatching = false
    #expect(!ARCShaarShouldDropRedispatchedKeyEvent(hostWindow, redispatchedKey))
    #expect(dispatcher.preSendCount == 0)

    dispatcher.redispatching = true
    #expect(ARCShaarShouldDropRedispatchedKeyEvent(hostWindow, redispatchedKey))
    #expect(dispatcher.preSendCount == 1)
  }
}

private final class MockChromiumCommandDispatcher: NSObject {
  var redispatching = false
  var preSendCount = 0

  @objc(isEventBeingRedispatched:)
  func isEventBeingRedispatched(_ event: NSEvent) -> Bool {
    redispatching
  }

  @objc(preSendEvent:)
  func preSendEvent(_ event: NSEvent) -> Bool {
    preSendCount += 1
    return redispatching
  }
}

private final class MockCommandDispatchingWindow: NSWindow {
  private let mockDispatcher: MockChromiumCommandDispatcher

  init(dispatcher: MockChromiumCommandDispatcher) {
    self.mockDispatcher = dispatcher
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
      styleMask: [.titled], backing: .buffered, defer: false)
  }

  @objc var commandDispatcher: AnyObject { mockDispatcher }
}

private final class SignInWindowTestRuntime: ARCChromiumRuntime, @unchecked Sendable {
  var windows: [String: NSWindow] = [:]
  var closedIDs: [String] = []

  override func createWindowID(_ windowID: String) throws {
    MainActor.assumeIsolated {
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 520, height: 680),
        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      windows[windowID] = window
    }
  }

  override func closeWindowID(_ windowID: String) -> Bool {
    MainActor.assumeIsolated {
      closedIDs.append(windowID)
      windows.removeValue(forKey: windowID)?.close()
      return true
    }
  }

  override func window(forID windowID: String) -> NSWindow? {
    MainActor.assumeIsolated { windows[windowID] }
  }

  override func hostView(forWindowID windowID: String) -> NSView? {
    MainActor.assumeIsolated { windows[windowID]?.contentView }
  }
}
