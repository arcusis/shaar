// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Testing

@testable import ArcusisBrowser

@Suite
struct HTMLFullscreenPresentationTests {
  private let frame = NSRect(x: -1500, y: 90, width: 980, height: 640)
  private let external = NSRect(x: -1680, y: 0, width: 1680, height: 1024)

  @Test func exitDuringEntryAndReentryDuringExitWaitForNativeCompletion() {
    var state = HTMLFullscreenState()
    state.requested = true
    #expect(state.next(native: false, frame: frame, sharedSpaceFrame: nil) == .enter)
    state.willTransition(.entering)
    state.requested = false
    #expect(state.next(native: true, frame: external, sharedSpaceFrame: nil) == nil)
    state.didTransition()
    #expect(state.next(native: true, frame: external, sharedSpaceFrame: nil) == .exit)
    state.willTransition(.exiting)
    state.requested = true
    #expect(state.next(native: false, frame: frame, sharedSpaceFrame: nil) == nil)
    state.didTransition()
    #expect(state.next(native: false, frame: frame, sharedSpaceFrame: nil) == .enter)
  }

  @Test func userEntryIsNeverOwnedAndManualExitDoesNotBounceBack() {
    var state = HTMLFullscreenState()
    state.willTransition(.entering)
    state.requested = true
    #expect(state.next(native: false, frame: frame, sharedSpaceFrame: nil) == nil)
    state.didTransition()
    #expect(state.next(native: true, frame: external, sharedSpaceFrame: nil) == nil)
    state.requested = false
    #expect(state.next(native: true, frame: external, sharedSpaceFrame: nil) == nil)

    state.requested = true
    #expect(state.next(native: false, frame: frame, sharedSpaceFrame: nil) == .enter)
    state.didTransition()
    state.willTransition(.exiting)
    state.didTransition()
    #expect(state.next(native: false, frame: frame, sharedSpaceFrame: nil) == nil)
    state.requested = false
    #expect(state.next(native: true, frame: external, sharedSpaceFrame: nil) == nil)
  }

  @Test func failedEntryDoesNotRetryOrExitNextUserFullscreen() {
    var state = HTMLFullscreenState()
    state.requested = true
    #expect(state.next(native: false, frame: frame, sharedSpaceFrame: nil) == .enter)
    state.didTransition(failed: true)
    #expect(state.next(native: false, frame: frame, sharedSpaceFrame: nil) == nil)
    state.requested = false
    #expect(state.next(native: true, frame: external, sharedSpaceFrame: nil) == nil)
  }

  @Test func failedExitLeavesNativeWindowUnderUserControl() {
    var state = HTMLFullscreenState()
    state.requested = true
    #expect(state.next(native: false, frame: frame, sharedSpaceFrame: nil) == .enter)
    state.didTransition()
    state.requested = false
    #expect(state.next(native: true, frame: external, sharedSpaceFrame: nil) == .exit)
    state.didTransition(failed: true)
    #expect(state.next(native: true, frame: external, sharedSpaceFrame: nil) == nil)
    state.requested = true
    #expect(state.next(native: true, frame: external, sharedSpaceFrame: nil) == nil)
    state.requested = false
    #expect(state.next(native: true, frame: external, sharedSpaceFrame: nil) == nil)
  }

  @Test func sharedSpacesUseOnlyOwnerDisplayAndRestoreExactFrameOnce() {
    var state = HTMLFullscreenState()
    state.requested = true
    #expect(
      state.next(native: false, frame: frame, sharedSpaceFrame: external) == .resize(external))
    #expect(state.next(native: false, frame: external, sharedSpaceFrame: external) == nil)
    #expect(state.restoreFrame == frame)
    state.requested = false
    #expect(
      state.next(native: false, frame: external, sharedSpaceFrame: external) == .resize(frame))
    #expect(state.restoreFrame == nil)
    #expect(state.next(native: false, frame: frame, sharedSpaceFrame: external) == nil)
  }

  @MainActor @Test func sharedPresentationTracksDisplayChangesUntilExit() async {
    let original = NSRect(x: 80, y: 60, width: 600, height: 420)
    let window = OnScreenWindowDouble(
      contentRect: original, styleMask: [.borderless], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let first = NSRect(x: 0, y: 0, width: 1024, height: 768)
    let smaller = NSRect(x: 0, y: 20, width: 800, height: 560)
    @MainActor final class Desktop {
      var displays: HTMLFullscreenPresentation.Displays?
    }
    let desktop = Desktop()
    desktop.displays = .init(current: first, frames: [first, external], shareSpace: true)
    let presentation = HTMLFullscreenPresentation { _ in desktop.displays }
    presentation.attach(to: window)
    defer {
      presentation.detach()
      window.close()
    }
    presentation.request(true)
    await mainQueueTurns()
    #expect(window.frame == first)
    #expect(presentation.restoreFrame == original)

    window.loseKeyboard()
    desktop.displays = .init(current: smaller, frames: [smaller], shareSpace: false)
    NotificationCenter.default.post(
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    await mainQueueTurns()
    #expect(window.frame == smaller)
    #expect(window.toggles == 0)
    #expect(presentation.restoreFrame == original)

    desktop.displays = nil
    presentation.request(false)
    await mainQueueTurns()
    #expect(presentation.restoreFrame == original)
    desktop.displays = .init(current: smaller, frames: [smaller], shareSpace: false)
    window.report(NSWindow.didChangeScreenNotification)
    await mainQueueTurns()
    #expect(window.frame == original)
    #expect(presentation.restoreFrame == nil)
    #expect(window.toggles == 0)
  }

  @Test func restorationFitsTheRemainingDisplayAndPreservesReachableWindows() {
    let screen = NSRect(x: 0, y: 20, width: 1280, height: 720)
    let desktop = HTMLFullscreenPresentation.Displays(
      current: screen, frames: [screen], shareSpace: false)
    let original = [screen, external]
    let partial = NSRect(x: -560, y: 300, width: 580, height: 500)
    #expect(
      desktop.restoredFrame(partial, originalDisplays: original)
        == NSRect(x: 0, y: 240, width: 580, height: 500))
    #expect(desktop.restoredFrame(external, originalDisplays: original) == screen)
    #expect(desktop.restoredFrame(partial, originalDisplays: [screen]) == partial)
    let expanded = HTMLFullscreenPresentation.Displays(
      current: screen, frames: original, shareSpace: true)
    #expect(expanded.restoredFrame(frame, originalDisplays: [external]) == frame)
  }

  @MainActor @Test func detachingDiscardsPendingWorkAndReleasesTheDelegate() async {
    let window = OnScreenWindowDouble(
      contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    weak var released: HTMLFullscreenPresentation?
    do {
      let presentation = HTMLFullscreenPresentation()
      released = presentation
      presentation.attach(to: window)
      presentation.request(true)
      presentation.detach()
      #expect(window.delegate == nil)
      presentation.attach(to: window)
      await mainQueueTurns()
      #expect(window.toggles == 0)
      #expect(presentation.restoreFrame == nil)
    }
    #expect(released == nil)
    #expect(window.delegate == nil)
  }

  @Test func deferredSharedSpaceRestoreSurvivesMinimizationAndRespectsReentry() {
    var state = HTMLFullscreenState()
    state.requested = true
    #expect(
      state.next(native: false, frame: frame, sharedSpaceFrame: external) == .resize(external))
    #expect(!state.needsFrameRestore)

    // Exit while minimized. AppKit skips the update until the window reappears.
    state.requested = false
    #expect(state.needsFrameRestore)
    state.requested = true
    #expect(!state.needsFrameRestore)
    #expect(state.next(native: false, frame: external, sharedSpaceFrame: external) == nil)
    state.requested = false
    #expect(state.needsFrameRestore)
    #expect(state.next(native: false, frame: external, sharedSpaceFrame: nil) == .resize(frame))
    #expect(!state.needsFrameRestore)
  }

  @Test @MainActor func droppedFullscreenTransitionWatchdogFailsAndDismisses() async {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 320, height: 240), styleMask: .titled,
      backing: .buffered, defer: true)
    let presentation = HTMLFullscreenPresentation(transitionTimeout: .milliseconds(30))
    presentation.attach(to: window)
    defer { presentation.detach() }

    var ended = 0
    var dismissed = 0
    let (events, continuation) = AsyncStream<String>.makeStream()
    presentation.onTransitionEnded = {
      ended += 1
      continuation.yield("ended")
    }
    presentation.onDismiss = {
      dismissed += 1
      continuation.yield("dismissed")
    }

    // Dropped entry: window stays non-fullscreen, so watchdog calls transitionFailed and onDismiss.
    presentation.request(true)
    presentation.windowWillEnterFullScreen(
      Notification(name: NSWindow.willEnterFullScreenNotification))
    #expect(presentation.transitioning)
    var iterator = events.makeAsyncIterator()
    #expect(await iterator.next() == "ended")
    #expect(await iterator.next() == "dismissed")
    #expect(!presentation.transitioning)
    #expect(ended == 1 && dismissed == 1)

    // Dropped exit when already non-fullscreen: settles without another dismissal.
    presentation.windowWillExitFullScreen(
      Notification(name: NSWindow.willExitFullScreenNotification))
    #expect(presentation.transitioning)
    #expect(await iterator.next() == "ended")
    #expect(!presentation.transitioning)
    #expect(ended == 2 && dismissed == 1)
  }
}
