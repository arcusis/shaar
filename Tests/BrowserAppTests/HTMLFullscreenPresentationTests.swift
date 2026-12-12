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
}
