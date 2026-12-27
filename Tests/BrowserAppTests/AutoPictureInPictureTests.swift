// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import XCTest

@testable import ArcusisBrowser

@MainActor
final class AutoPictureInPictureTests: XCTestCase {
  private var entered: [UUID] = []
  private var completions: [@MainActor @Sendable (Bool) -> Void] = []
  private var exited: [UUID] = []
  private var chromiumPages: Set<UUID> = []
  private let video = MediaSessionState(
    playbackState: .playing, actions: [.play, .pause], hasVideo: true)

  private func controller(deferred: Bool = false) -> AutoPictureInPicture {
    AutoPictureInPicture(
      engine: .init(
        enter: { [unowned self] page, completed in
          entered.append(page)
          if deferred { completions.append(completed) } else { completed(true) }
        },
        exit: { [unowned self] in exited.append($0) },
        handlesAutomatically: { [unowned self] in chromiumPages.contains($0) }))
  }

  func testLeavingPlayingVideoOpensAndReturningCloses() {
    let pip = controller()
    let page = UUID()
    let other = UUID()
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    pip.visiblePagesChanged(to: [other], sessions: [page: video], allowed: { _ in true })
    XCTAssertEqual(entered, [page])
    pip.pictureInPictureChanged(page, active: true)
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    XCTAssertEqual(exited, [page])
  }

  func testOnlyAudiblePlayingVideoQualifies() {
    var paused = video
    paused.playbackState = .paused
    var audio = video
    audio.hasVideo = false
    var silent = video
    silent.silent = true
    var muted = video
    muted.muted = true
    var zeroVolume = video
    zeroVolume.volume = 0
    for state in [paused, audio, silent, muted, zeroVolume] {
      let pip = controller()
      let page = UUID()
      pip.visiblePagesChanged(to: [page], sessions: [page: state], allowed: { _ in true })
      pip.visiblePagesChanged(to: [], sessions: [page: state], allowed: { _ in true })
    }
    XCTAssertEqual(entered, [])
  }

  func testVideoOnlyClipSkipsAutomaticEntryButLeavesManualPiPAlone() {
    let pip = controller()
    let page = UUID()
    var clip = video
    clip.videoOnlyClip = true
    pip.visiblePagesChanged(to: [page], sessions: [page: clip], allowed: { _ in true })
    pip.visiblePagesChanged(to: [], sessions: [page: clip], allowed: { _ in true })
    XCTAssertTrue(entered.isEmpty)
    pip.pictureInPictureChanged(page, active: true)
    pip.visiblePagesChanged(to: [page], sessions: [page: clip], allowed: { _ in true })
    XCTAssertTrue(exited.isEmpty)
  }

  func testSiteSettingOffKeepsPageInTab() {
    let pip = controller()
    let page = UUID()
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in false })
    pip.visiblePagesChanged(to: [], sessions: [page: video], allowed: { _ in false })
    XCTAssertEqual(entered, [])
  }

  func testChromiumOwnAutomaticWindowIsNotRequestedTwice() {
    let pip = controller()
    let page = UUID()
    chromiumPages = [page]
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    pip.visiblePagesChanged(to: [], sessions: [page: video], allowed: { _ in true })
    XCTAssertEqual(entered, [])
    pip.pictureInPictureChanged(page, active: true)
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    XCTAssertEqual(exited, [page], "returning still closes the automatic window")
  }

  func testManualWindowStaysWhenReturning() {
    let pip = controller()
    let page = UUID()
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    pip.pictureInPictureChanged(page, active: true)
    pip.visiblePagesChanged(to: [], sessions: [page: video], allowed: { _ in true })
    XCTAssertEqual(entered, [], "already open")
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    XCTAssertEqual(exited, [], "the user opened it; Shaar leaves it")
  }

  func testWindowOpeningAfterReturnCloses() {
    let pip = controller()
    let page = UUID()
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    pip.visiblePagesChanged(to: [], sessions: [page: video], allowed: { _ in true })
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    XCTAssertEqual(exited, [], "nothing open yet")
    pip.pictureInPictureChanged(page, active: true)
    XCTAssertEqual(exited, [page])
  }

  func testLateMediaReportStartsPictureInPictureForAnAlreadyHiddenPage() {
    let pip = controller()
    let page = UUID()
    pip.visiblePagesChanged(to: [page], sessions: [:], allowed: { _ in true })
    pip.visiblePagesChanged(to: [], sessions: [:], allowed: { _ in true })
    pip.visiblePagesChanged(to: [], sessions: [page: video], allowed: { _ in true })
    XCTAssertEqual(entered, [page])
  }

  func testWindowReturningOnAnotherTabPreservesOnlyTheHiddenPagesDeadline() {
    let pip = controller()
    let first = UUID()
    let second = UUID()
    let start = ContinuousClock.Instant.now
    pip.visiblePagesChanged(to: [first, second], sessions: [:], now: start, allowed: { _ in true })
    pip.visiblePagesChanged(to: [], sessions: [:], now: start, allowed: { _ in true })
    pip.visiblePagesChanged(
      to: [second], sessions: [first: video, second: video],
      now: start.advanced(by: .milliseconds(100)), allowed: { _ in true })
    XCTAssertEqual(entered, [first])
    pip.pictureInPictureChanged(first, active: true)
    pip.visiblePagesChanged(to: [first, second], sessions: [:], allowed: { _ in true })
    XCTAssertEqual(exited, [first])
  }

  func testReentrantWindowCloseStopsEnteringForTheOtherPane() {
    let first = UUID()
    let second = UUID()
    weak var owner: AutoPictureInPicture?
    let pip = AutoPictureInPicture(
      engine: .init(
        enter: { [unowned self] page, completed in
          entered.append(page)
          owner?.forgetAll()
          completed(true)
        },
        exit: { _ in XCTFail("A closed window has no page to exit") },
        handlesAutomatically: { _ in false }))
    owner = pip
    pip.visiblePagesChanged(to: [first, second], sessions: [:], allowed: { _ in true })
    pip.visiblePagesChanged(
      to: [], sessions: [first: video, second: video], allowed: { _ in true })
    XCTAssertEqual(entered.count, 1)
    XCTAssertTrue(pip.visiblePages.isEmpty)
  }

  func testSwitchingPanesDoesNotExtendALateCaptureDeadline() {
    let pip = controller()
    let first = UUID()
    let second = UUID()
    let start = ContinuousClock.Instant.now
    pip.visiblePagesChanged(to: [first], sessions: [:], now: start, allowed: { _ in true })
    pip.visiblePagesChanged(to: [], sessions: [:], now: start, allowed: { _ in true })
    pip.visiblePagesChanged(
      to: [second], sessions: [:], now: start.advanced(by: .milliseconds(300)),
      allowed: { _ in true })
    pip.visiblePagesChanged(
      to: [second], sessions: [:], capturingPages: [first],
      now: start.advanced(by: .milliseconds(450)), allowed: { _ in true })
    XCTAssertTrue(entered.isEmpty)
  }

  func testClosingWindowDisarmsPendingActivationAndReleasesItsCaptures() throws {
    let store = BrowserStore(session: .fresh())
    let runtime = AutoPiPTestRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "pip-close", store: store,
      presentsNativePanels: false)
    let gate = engine.pictureInPictureEnterGate
    let page = UUID()
    gate.startSwitch()
    let request = gate.begin(for: page)
    weak var retained: NSObject?
    do {
      let capture = NSObject()
      retained = capture
      XCTAssertTrue(
        gate.deferActivationIfRequested(timeout: 60) {
          XCTFail("Activated a closed window with \(capture)")
        })
    }
    XCTAssertNotNil(retained)
    runtime.onWindowClosed?(engine.windowID, false)
    XCTAssertNil(retained)
    gate.end(generation: request, page: page)
    XCTAssertFalse(gate.updatePendingSwitch(for: []) { XCTFail("Reused a closed window") })
  }

  func testOldDepartureCannotPopOutUnrelatedPlaybackOrCapture() {
    let pip = controller()
    let page = UUID()
    let start = ContinuousClock.Instant.now
    pip.visiblePagesChanged(to: [page], sessions: [:], now: start, allowed: { _ in true })
    pip.visiblePagesChanged(to: [], sessions: [:], now: start, allowed: { _ in true })
    pip.visiblePagesChanged(
      to: [], sessions: [page: video], capturingPages: [page],
      now: start.advanced(by: .seconds(1)), allowed: { _ in true })
    XCTAssertTrue(entered.isEmpty)
  }

  func testIneligiblePlaybackConsumesDepartureButAllowsLateCapture() {
    let pip = controller()
    let page = UUID()
    let paused = MediaSessionState(playbackState: .paused, hasVideo: true)
    pip.visiblePagesChanged(to: [page], sessions: [page: paused], allowed: { _ in true })
    pip.visiblePagesChanged(to: [], sessions: [page: paused], allowed: { _ in true })
    pip.visiblePagesChanged(to: [], sessions: [page: video], allowed: { _ in true })
    XCTAssertTrue(entered.isEmpty)
    pip.visiblePagesChanged(to: [], sessions: [:], capturingPages: [page], allowed: { _ in true })
    XCTAssertEqual(entered, [page])
  }

  func testCommitCancelsLateReportAndPendingOwnershipWithoutClosingManualWindow() {
    let pip = controller(deferred: true)
    let page = UUID()
    pip.visiblePagesChanged(to: [page], sessions: [:], allowed: { _ in true })
    pip.visiblePagesChanged(to: [], sessions: [:], allowed: { _ in true })
    pip.documentCommitted(page)
    pip.visiblePagesChanged(to: [], sessions: [page: video], allowed: { _ in true })
    XCTAssertTrue(entered.isEmpty)

    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    pip.visiblePagesChanged(to: [], sessions: [page: video], allowed: { _ in true })
    XCTAssertEqual(entered, [page])
    pip.documentCommitted(page)
    completions.first?(true)
    pip.pictureInPictureChanged(page, active: true)
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    XCTAssertTrue(exited.isEmpty)
  }

  func testManualWindowArrivingBeforeFailedEntryIsNeverClosed() {
    let pip = controller(deferred: true)
    let page = UUID()
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    pip.visiblePagesChanged(to: [], sessions: [page: video], allowed: { _ in true })
    pip.pictureInPictureChanged(page, active: true)
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    XCTAssertTrue(exited.isEmpty)
    completions.first?(false)
    XCTAssertTrue(exited.isEmpty)
  }

  func testAutomaticWindowReportedBeforeSuccessClosesOnceAfterReturn() {
    let pip = controller(deferred: true)
    let page = UUID()
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    pip.visiblePagesChanged(to: [], sessions: [page: video], allowed: { _ in true })
    pip.pictureInPictureChanged(page, active: true)
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    XCTAssertTrue(exited.isEmpty)
    completions.first?(true)
    XCTAssertEqual(exited, [page])
    pip.pictureInPictureChanged(page, active: false)
    pip.pictureInPictureChanged(page, active: true)
    XCTAssertEqual(exited, [page])
  }

  func testClosingHiddenVideoStaysClosedUntilNextDeparture() {
    let pip = controller()
    let page = UUID()
    var playing = video
    pip.visiblePagesChanged(to: [page], sessions: [page: playing], allowed: { _ in true })
    pip.visiblePagesChanged(to: [], sessions: [page: playing], allowed: { _ in true })
    pip.pictureInPictureChanged(page, active: true)
    playing.pictureInPicture = PictureInPictureVideo(isPlaying: true, isLive: false)
    pip.visiblePagesChanged(to: [], sessions: [page: playing], allowed: { _ in true })

    // The bridge reports closure before publishing the updated playback snapshot.
    pip.pictureInPictureChanged(page, active: false)
    playing.pictureInPicture = nil
    pip.visiblePagesChanged(to: [], sessions: [page: playing], allowed: { _ in true })
    playing.title = "Next track"
    pip.visiblePagesChanged(to: [], sessions: [page: playing], allowed: { _ in true })
    XCTAssertEqual(entered, [page])

    pip.visiblePagesChanged(to: [page], sessions: [page: playing], allowed: { _ in true })
    pip.visiblePagesChanged(to: [], sessions: [page: playing], allowed: { _ in true })
    XCTAssertEqual(entered, [page, page])
  }

  func testBackgroundPlaybackWithoutDepartureDoesNotPopOut() {
    let pip = controller()
    let page = UUID()
    let other = UUID()
    pip.visiblePagesChanged(to: [other], sessions: [page: video], allowed: { _ in true })
    XCTAssertTrue(entered.isEmpty)
    pip.visiblePagesChanged(to: [page], sessions: [:], allowed: { _ in true })
    pip.visiblePagesChanged(to: [other], sessions: [:], allowed: { _ in true })
    pip.forget(page)
    pip.visiblePagesChanged(to: [other], sessions: [page: video], allowed: { _ in true })
    XCTAssertTrue(entered.isEmpty)
  }

  func testClosingCaptureStaysClosedWhileCaptureContinues() {
    let pip = controller()
    let page = UUID()
    pip.visiblePagesChanged(to: [page], sessions: [:], allowed: { _ in true })
    pip.visiblePagesChanged(to: [], sessions: [:], allowed: { _ in true })
    pip.visiblePagesChanged(to: [], sessions: [:], capturingPages: [page], allowed: { _ in true })
    pip.pictureInPictureChanged(page, active: true)
    pip.pictureInPictureChanged(page, active: false)
    pip.visiblePagesChanged(to: [], sessions: [:], capturingPages: [page], allowed: { _ in true })
    XCTAssertEqual(entered, [page])
  }

  func testFailedRequestDoesNotOwnLaterManualWindow() {
    let pip = controller(deferred: true)
    let page = UUID()
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    pip.visiblePagesChanged(to: [], sessions: [page: video], allowed: { _ in true })
    completions.first?(false)
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    pip.pictureInPictureChanged(page, active: true)
    XCTAssertEqual(entered, [page])
    XCTAssertTrue(exited.isEmpty)
  }

  func testStaleFailureCannotDisownNewerRequest() {
    let pip = controller(deferred: true)
    let page = UUID()
    for _ in 0..<2 {
      pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
      pip.visiblePagesChanged(to: [], sessions: [page: video], allowed: { _ in true })
    }
    XCTAssertEqual(entered, [page, page])
    completions.first?(false)
    completions.last?(true)
    pip.pictureInPictureChanged(page, active: true)
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    XCTAssertEqual(exited, [page])
  }

  private func departTwice(_ pip: AutoPictureInPicture, page: UUID) {
    for _ in 0..<2 {
      pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
      pip.visiblePagesChanged(to: [], sessions: [page: video], allowed: { _ in true })
    }
  }

  func testEarlierSuccessSurvivesLaterRejectionInEitherReplyOrder() throws {
    for successFirst in [true, false] {
      let pip = controller(deferred: true)
      let page = UUID()
      completions.removeAll()
      departTwice(pip, page: page)
      XCTAssertEqual(completions.count, 2)
      let earlier = try XCTUnwrap(completions.first)
      let later = try XCTUnwrap(completions.last)
      pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
      if successFirst {
        earlier(true)
        later(false)
        XCTAssertFalse(exited.contains(page))
        pip.pictureInPictureChanged(page, active: true)
      } else {
        later(false)
        pip.pictureInPictureChanged(page, active: true)
        XCTAssertFalse(exited.contains(page))
        earlier(true)
      }
      XCTAssertEqual(exited.filter { $0 == page }, [page])
    }
  }

  func testRejectedOverlappingEntriesLeaveManualWindowAlone() {
    let pip = controller(deferred: true)
    let page = UUID()
    departTwice(pip, page: page)
    pip.pictureInPictureChanged(page, active: true)
    for completion in completions.reversed() { completion(false) }
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    XCTAssertTrue(exited.isEmpty)
  }

  func testClosingWindowInvalidatesOutstandingEntriesBeforeManualReopen() {
    let pip = controller(deferred: true)
    let page = UUID()
    departTwice(pip, page: page)
    pip.pictureInPictureChanged(page, active: true)
    pip.pictureInPictureChanged(page, active: false)
    pip.pictureInPictureChanged(page, active: true)
    for completion in completions { completion(true) }
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    XCTAssertEqual(entered, [page, page])
    XCTAssertTrue(exited.isEmpty)
  }

  func testLateSuccessCannotOwnWindowAfterCommitOrForget() {
    let pip = controller(deferred: true)
    let page = UUID()
    let invalidations: [@MainActor (UUID) -> Void] = [
      pip.documentCommitted, pip.forget, { _ in pip.forgetAll() },
    ]
    for invalidate in invalidations {
      departTwice(pip, page: page)
      invalidate(page)
      pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
      pip.visiblePagesChanged(to: [], sessions: [page: video], allowed: { _ in true })
      completions.first?(true)
      completions.last?(false)
      pip.pictureInPictureChanged(page, active: true)
      pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
      XCTAssertTrue(exited.isEmpty)
      pip.pictureInPictureChanged(page, active: false)
      completions.removeAll()
    }
  }

  func testPausedMiniPlayerKeepsAutomaticOwnershipUntilDelayedWindowReport() {
    let pip = controller()
    let page = UUID()
    let other = UUID()
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    pip.visiblePagesChanged(to: [other], sessions: [page: video], allowed: { _ in true })
    let accepted = ContinuousClock.Instant.now
    var paused = video
    paused.playbackState = .paused
    pip.visiblePagesChanged(
      to: [other], sessions: [page: paused], now: accepted, allowed: { _ in true })

    // A paused tracker waits ten seconds before its next 250 ms sample.
    let report = accepted.advanced(by: .milliseconds(10_250))
    pip.pictureInPictureChanged(page, active: true, now: report)
    XCTAssertTrue(exited.isEmpty)
    pip.visiblePagesChanged(
      to: [page], sessions: [page: video], now: report, allowed: { _ in true })
    pip.visiblePagesChanged(
      to: [page], sessions: [page: video], now: report, allowed: { _ in true })
    XCTAssertEqual(entered, [page])
    XCTAssertEqual(exited, [page])
  }

  func testReturnBeforeDelayedFirstWindowReportClosesAutomaticWindowOnce() {
    let pip = controller()
    let page = UUID()
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    pip.visiblePagesChanged(to: [], sessions: [page: video], allowed: { _ in true })
    let accepted = ContinuousClock.Instant.now
    pip.visiblePagesChanged(
      to: [page], sessions: [page: video], now: accepted.advanced(by: .seconds(1)),
      allowed: { _ in true })
    XCTAssertTrue(exited.isEmpty)

    let report = accepted.advanced(by: .seconds(4))
    pip.pictureInPictureChanged(page, active: true, now: report)
    XCTAssertEqual(exited, [page])
    pip.pictureInPictureChanged(page, active: false, now: report)
    pip.pictureInPictureChanged(page, active: true, now: report)
    XCTAssertEqual(entered, [page])
    XCTAssertEqual(exited, [page], "the next manual window belongs to the user")
  }

  func testCommitInvalidatesAcceptedEntryBeforeFirstWindowReport() {
    let pip = controller()
    let page = UUID()
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    pip.visiblePagesChanged(to: [], sessions: [page: video], allowed: { _ in true })
    pip.documentCommitted(page)
    let report = ContinuousClock.Instant.now.advanced(by: .seconds(4))
    pip.pictureInPictureChanged(page, active: true, now: report)
    pip.visiblePagesChanged(
      to: [page], sessions: [page: video], now: report, allowed: { _ in true })
    XCTAssertEqual(entered, [page])
    XCTAssertTrue(exited.isEmpty)
  }

  func testAcceptedEntryIsNotReplayedAndCannotClaimMuchLaterManualWindow() {
    let pip = controller()
    let page = UUID()
    departTwice(pip, page: page)
    XCTAssertEqual(entered, [page])
    pip.pictureInPictureChanged(page, active: true, now: .now.advanced(by: .seconds(30)))
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    XCTAssertTrue(exited.isEmpty)
  }

  func testConfirmedWindowRemainsAutomaticUntilReturnOrDocumentChange() {
    for commit in [false, true] {
      let pip = controller()
      let page = UUID()
      let start = ContinuousClock.Instant.now
      pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
      pip.visiblePagesChanged(to: [], sessions: [page: video], allowed: { _ in true })
      pip.pictureInPictureChanged(page, active: true, now: start.advanced(by: .seconds(2)))
      if commit { pip.documentCommitted(page) }
      pip.visiblePagesChanged(
        to: [page], sessions: [page: video], now: start.advanced(by: .seconds(30)),
        allowed: { _ in true })
      XCTAssertEqual(exited.contains(page), !commit)
    }
  }

  func testActiveMeetingCaptureEntersPictureInPictureWhenLeavingTab() {
    let pip = controller()
    let meeting = UUID()
    let other = UUID()
    pip.visiblePagesChanged(
      to: [meeting], sessions: [:], capturingPages: [meeting], allowed: { _ in true })
    pip.visiblePagesChanged(
      to: [other], sessions: [:], capturingPages: [meeting], allowed: { _ in true })
    XCTAssertEqual(entered, [meeting])
    pip.pictureInPictureChanged(meeting, active: true)
    pip.visiblePagesChanged(
      to: [meeting], sessions: [:], capturingPages: [meeting], allowed: { _ in true })
    XCTAssertEqual(exited, [meeting])
  }

  func testStoreSettingIsPerSiteAndProfile() throws {
    var session = BrowserSession.fresh()
    let video = try XCTUnwrap(session.open(URL(string: "https://www.youtube.com/watch?v=1")!))
    let store = BrowserStore(session: session)
    let profile = store.session.selectedSpace.profileID
    var changes: [(String, UUID)] = []
    store.onAutomaticPictureInPictureChanged = { changes.append(($0, $1)) }
    let watch = URL(string: "https://www.youtube.com/watch?v=2")!
    XCTAssertTrue(store.automaticPictureInPictureAllowed(for: watch, profileID: profile))
    XCTAssertTrue(store.automaticPictureInPictureAllowed(forTab: video))

    store.setAutomaticPictureInPicture(false, for: watch, profileID: profile)
    XCTAssertFalse(store.automaticPictureInPictureAllowed(forTab: video))
    XCTAssertTrue(
      store.automaticPictureInPictureAllowed(
        for: URL(string: "https://vimeo.com")!, profileID: profile))
    XCTAssertTrue(store.automaticPictureInPictureAllowed(for: watch, profileID: UUID()))
    XCTAssertEqual(changes.map(\.0), ["www.youtube.com"])

    store.setAutomaticPictureInPicture(true, for: watch, profileID: profile)
    XCTAssertTrue(store.automaticPictureInPictureAllowed(forTab: video))
  }

  func testReplyThatArrivesBeforeActivationIsArmedDoesNotWait() {
    let gate = PictureInPictureEnterGate()
    var activations = 0
    gate.startSwitch()
    let started = gate.begin()
    gate.end(generation: started)
    let deferred = gate.deferActivationIfRequested(timeout: 1) { activations += 1 }
    XCTAssertFalse(deferred)
    XCTAssertEqual(activations, 0)
  }

  func testEnterReplyActivatesOnceAndCancelsTheFallback() {
    let gate = PictureInPictureEnterGate()
    var activations = 0
    gate.startSwitch()
    let started = gate.begin()
    XCTAssertTrue(gate.deferActivationIfRequested(timeout: 0.05) { activations += 1 })
    gate.end(generation: started)
    XCTAssertEqual(activations, 1)
    gate.end(generation: started)
    let quiet = expectation(description: "cancelled fallback stays quiet")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
      XCTAssertEqual(activations, 1)
      quiet.fulfill()
    }
    wait(for: [quiet], timeout: 30)
  }

  func testSwitchWithoutAPlayingVideoDoesNotWait() {
    let gate = PictureInPictureEnterGate()
    var activations: [String] = []
    gate.startSwitch()
    let playing = gate.begin()
    XCTAssertTrue(gate.deferActivationIfRequested(timeout: 1) { activations.append("playing") })

    gate.startSwitch()
    let started = Date()
    let deferred = gate.deferActivationIfRequested(timeout: 1) { activations.append("plain") }
    XCTAssertFalse(deferred)
    XCTAssertLessThan(Date().timeIntervalSince(started), 0.1)
    gate.end(generation: playing)
    XCTAssertEqual(activations, [])
  }

  func testLostEnterReplyUsesTheFallbackOnce() async {
    let gate = PictureInPictureEnterGate()
    var activations = 0
    gate.startSwitch()
    let started = gate.begin()
    XCTAssertTrue(gate.deferActivationIfRequested(timeout: 0.05) { activations += 1 })
    let fired = await eventually { activations > 0 }
    XCTAssertTrue(fired)
    gate.end(generation: started)
    XCTAssertEqual(activations, 1)
  }

  func testTwoQuickSwitchesDropTheStaleActivation() {
    let gate = PictureInPictureEnterGate()
    var activations: [String] = []
    gate.startSwitch()
    let first = gate.begin()
    XCTAssertTrue(gate.deferActivationIfRequested(timeout: 0.05) { activations.append("first") })

    gate.startSwitch()
    let second = gate.begin()
    XCTAssertTrue(gate.deferActivationIfRequested(timeout: 1) { activations.append("second") })
    gate.end(generation: first)
    XCTAssertEqual(activations, [], "the first switch was replaced")
    gate.end(generation: second)
    XCTAssertEqual(activations, ["second"])

    let quiet = expectation(description: "replaced fallback stays quiet")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
      XCTAssertEqual(activations, ["second"])
      quiet.fulfill()
    }
    wait(for: [quiet], timeout: 30)
  }

  func testSiteSettingPersists() {
    let file = FileManager.default.temporaryDirectory.appending(
      path: "\(UUID().uuidString)/preferences.json")
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let profile = UUID()
    let preferences = BrowserPreferencesStore(fileURL: file)
    preferences.setAutomaticPictureInPicture(false, on: "www.youtube.com", for: profile)
    preferences.flush()
    let reloaded = BrowserPreferencesStore(fileURL: file)
    XCTAssertFalse(reloaded.allowsAutomaticPictureInPicture(on: "www.youtube.com", for: profile))
    XCTAssertTrue(reloaded.allowsAutomaticPictureInPicture(on: "vimeo.com", for: profile))
    XCTAssertNil(reloaded.storageNotice)
  }

  func testReentrantReconcileForSameTargetPreservesGateAndRunsLatestClosure() {
    let gate = PictureInPictureEnterGate()
    let playing = UUID()
    let target = Set([UUID()])
    var activations: [String] = []

    gate.startSwitch(target: target)
    _ = gate.begin(for: playing)
    XCTAssertTrue(
      gate.deferActivationIfRequested(timeout: 0.4) { activations.append("gen1") })

    // Re-entrant reconcile for the same target preserves the wait and updates the closure.
    XCTAssertTrue(
      gate.updatePendingSwitch(for: target) { activations.append("gen2") })
    XCTAssertEqual(activations, [], "re-entrant reconcile must not activate prematurely")

    // Returning to the pending page does not preserve the wait (caller must disarm).
    XCTAssertFalse(
      gate.updatePendingSwitch(for: [playing]) { activations.append("backToPlaying") })

    // Confirming PiP opened releases the gate and runs the latest closure once.
    gate.pictureInPictureOpened(for: playing)
    XCTAssertEqual(activations, ["gen2"])
  }

  func testRapidDoubleSwitchKeepsPiPGateHeldAndActivatesFinalTarget() async throws {
    let profile = BrowserProfile(name: "Default")
    let tabA = BrowserTab(url: URL(string: "https://www.youtube.com/watch?v=double")!)
    let tabB = BrowserTab(url: URL(string: "https://example.com/b")!)
    let tabC = BrowserTab(url: URL(string: "https://example.com/c")!)
    let space = BrowserSpace(
      profileID: profile.id, name: "Main", symbol: "house", tint: .ocean,
      tabs: [tabA, tabB, tabC], selectedTabID: tabA.id)
    let session = try BrowserSession(
      profiles: [profile], spaces: [space], selectedSpaceID: space.id)
    let store = BrowserStore(session: session)
    let runtime = AutoPiPTestRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "pip-double-switch", store: store,
      presentsNativePanels: false)
    defer {
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
      engine.memoryPressureSource = nil
    }
    store.library.onLoad = nil

    engine.reconcile()
    let didOpen = await eventually { engine.liveTabs.contains(tabA.id) }
    XCTAssertTrue(didOpen)
    engine.receiveMediaSession(
      tabA.id.uuidString,
      payload: [
        "playbackState": "playing", "hasVideo": true, "silent": false,
        "actions": ["play", "pause"],
      ])

    runtime.enterPiPResult = true
    runtime.activatedTabs.removeAll()

    // First switch: tabA (playing) -> tabB arms the PiP gate.
    store.selectPage(tabB.id)
    XCTAssertEqual(runtime.enteredPiPTabs, [tabA.id.uuidString])
    XCTAssertEqual(runtime.activatedTabs, [], "tabB must wait until tabA enters PiP")

    // Rapid second switch: tabB -> tabC while tabA's PiP enter is still pending.
    store.selectPage(tabC.id)
    XCTAssertEqual(
      runtime.activatedTabs, [],
      "rapid double-switch must keep the PiP gate held instead of hiding tabA prematurely")
    XCTAssertEqual(runtime.enteredPiPTabs, [tabA.id.uuidString])

    // Once tabA enters PiP, the gate releases and activates tabC directly.
    engine.receivePictureInPicture(tabA.id.uuidString, active: true)
    XCTAssertEqual(runtime.activatedTabs, [tabC.id.uuidString])

    // Returning to tabA closes the automatic PiP window.
    store.selectPage(tabA.id)
    XCTAssertEqual(runtime.exitedPiPTabs, [tabA.id.uuidString])
  }

  func testUnloadedProfileSwitchSyncsVisiblePagesAfterGateFires() async throws {
    let profileA = BrowserProfile(name: "A")
    let profileB = BrowserProfile(name: "B")
    let tabA = BrowserTab(url: URL(string: "https://www.youtube.com/watch?v=unloaded")!)
    let tabB = BrowserTab(url: URL(string: "https://www.youtube.com/watch?v=profile-b")!)
    let tabC = BrowserTab(url: URL(string: "https://example.com/profile-b-other")!)
    let spaceA = BrowserSpace(
      profileID: profileA.id, name: "Space A", symbol: "house", tint: .ocean,
      tabs: [tabA], selectedTabID: tabA.id)
    let spaceB = BrowserSpace(
      profileID: profileB.id, name: "Space B", symbol: "folder", tint: .forest,
      tabs: [tabB, tabC], selectedTabID: tabB.id)
    let session = try BrowserSession(
      profiles: [profileA, profileB], spaces: [spaceA, spaceB], selectedSpaceID: spaceA.id)
    let store = BrowserStore(session: session)
    let runtime = AutoPiPTestRuntime()
    runtime.deferredProfileIDs = [profileB.id.uuidString]
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "pip-unloaded-profile",
      store: store, presentsNativePanels: false)
    defer {
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
      engine.memoryPressureSource = nil
    }
    store.library.onLoad = nil

    engine.reconcile()
    let didOpen = await eventually { engine.liveTabs.contains(tabA.id) }
    XCTAssertTrue(didOpen)
    XCTAssertFalse(engine.liveTabs.contains(tabB.id), "Profile B must still be loading")
    engine.receiveMediaSession(
      tabA.id.uuidString,
      payload: [
        "playbackState": "playing", "hasVideo": true, "silent": false,
        "actions": ["play", "pause"],
      ])

    runtime.enterPiPResult = true
    runtime.activatedTabs.removeAll()

    // Switch to Space B while Profile B is unloaded -> visiblePages becomes [] while gate holds.
    store.perform(.space(spaceB.id))
    XCTAssertEqual(runtime.enteredPiPTabs, [tabA.id.uuidString])
    XCTAssertEqual(runtime.activatedTabs, [])

    // Profile B finishes loading during the gate wait; reconcile materializes tabB but keeps gate.
    runtime.finishDeferredProfileLoad(profileB.id.uuidString)
    let didOpenSecond = await eventually { engine.liveTabs.contains(tabB.id) }
    XCTAssertTrue(didOpenSecond)
    XCTAssertEqual(runtime.activatedTabs, [], "gate must still wait for tabA PiP")

    // Confirming tabA PiP activates tabB and syncs autoPictureInPicture.visiblePages to {tabB}.
    engine.receivePictureInPicture(tabA.id.uuidString, active: true)
    XCTAssertEqual(runtime.activatedTabs, [tabB.id.uuidString])

    // If tabB starts playing video and we switch to tabC, tabB must enter PiP (proving
    // visiblePages was synced to {tabB} rather than staying []).
    engine.receiveMediaSession(
      tabB.id.uuidString,
      payload: [
        "playbackState": "playing", "hasVideo": true, "silent": false,
        "actions": ["play", "pause"],
      ])
    store.selectPage(tabC.id)
    XCTAssertEqual(runtime.enteredPiPTabs, [tabA.id.uuidString, tabB.id.uuidString])
  }

  func testSyncEnterTrueHoldsGateUntilPiPOpensWhileFalseReleasesImmediately() async throws {
    let profile = BrowserProfile(name: "Default")
    let videoTab = BrowserTab(url: URL(string: "https://www.youtube.com/watch?v=1")!)
    let otherTab = BrowserTab(url: URL(string: "https://example.com/other")!)
    let space = BrowserSpace(
      profileID: profile.id, name: "Main", symbol: "house", tint: .ocean,
      tabs: [videoTab, otherTab], selectedTabID: videoTab.id)
    let session = try BrowserSession(
      profiles: [profile], spaces: [space], selectedSpaceID: space.id)
    let store = BrowserStore(session: session)
    let runtime = AutoPiPTestRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "pip-window", store: store,
      presentsNativePanels: false)
    defer {
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
      engine.memoryPressureSource = nil
    }
    store.library.onLoad = nil

    engine.reconcile()
    let didOpen = await eventually { engine.liveTabs.contains(videoTab.id) }
    XCTAssertTrue(didOpen)
    engine.receiveMediaSession(
      videoTab.id.uuidString,
      payload: [
        "playbackState": "playing", "hasVideo": true, "silent": false,
        "actions": ["play", "pause"],
      ])

    // 1. enterPictureInPicture synchronously returns true -> gate stays held until PiP opens.
    runtime.enterPiPResult = true
    runtime.activatedTabs.removeAll()
    store.selectPage(otherTab.id)
    XCTAssertEqual(runtime.enteredPiPTabs, [videoTab.id.uuidString])
    XCTAssertEqual(
      runtime.activatedTabs, [],
      "sync completion(true) must hold tab activation until PiP actually opens")

    engine.receivePictureInPicture(videoTab.id.uuidString, active: true)
    XCTAssertEqual(
      runtime.activatedTabs, [otherTab.id.uuidString],
      "confirming PiP active releases the gate immediately")

    // Return to video tab and close PiP.
    store.selectPage(videoTab.id)
    XCTAssertEqual(runtime.exitedPiPTabs, [videoTab.id.uuidString])
    engine.receivePictureInPicture(videoTab.id.uuidString, active: false)

    // 2. enterPictureInPicture returns false -> gate releases immediately without waiting.
    runtime.enterPiPResult = false
    runtime.activatedTabs.removeAll()
    store.selectPage(otherTab.id)
    XCTAssertEqual(
      runtime.activatedTabs, [otherTab.id.uuidString],
      "completion(false) must release the gate immediately")

    store.selectPage(videoTab.id)
    engine.receivePictureInPicture(videoTab.id.uuidString, active: true)
    XCTAssertEqual(
      runtime.exitedPiPTabs, [videoTab.id.uuidString],
      "failed automatic entry must not close a subsequent manual window")
    engine.receivePictureInPicture(videoTab.id.uuidString, active: false)
  }

  func testSpaceSwitchAutoPiPAndReentrantReconcileDoNotHidePlayingTabPrematurely() async throws {
    let profileA = BrowserProfile(name: "A")
    let profileB = BrowserProfile(name: "B")
    let videoTab = BrowserTab(url: URL(string: "https://www.youtube.com/watch?v=2")!)
    let spaceBTab = BrowserTab(url: URL(string: "https://example.com/space-b")!)
    let spaceA = BrowserSpace(
      profileID: profileA.id, name: "Space A", symbol: "house", tint: .ocean,
      tabs: [videoTab], selectedTabID: videoTab.id)
    let spaceB = BrowserSpace(
      profileID: profileB.id, name: "Space B", symbol: "folder", tint: .forest,
      tabs: [spaceBTab], selectedTabID: spaceBTab.id)
    let session = try BrowserSession(
      profiles: [profileA, profileB], spaces: [spaceA, spaceB], selectedSpaceID: spaceA.id)
    let store = BrowserStore(session: session)
    let runtime = AutoPiPTestRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "pip-space-window", store: store,
      presentsNativePanels: false)
    defer {
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
      engine.memoryPressureSource = nil
    }
    store.library.onLoad = nil

    engine.reconcile()
    let didOpen = await eventually {
      engine.liveTabs.contains(videoTab.id) && engine.liveTabs.contains(spaceBTab.id)
    }
    XCTAssertTrue(didOpen)
    engine.receiveMediaSession(
      videoTab.id.uuidString,
      payload: [
        "playbackState": "playing", "hasVideo": true, "silent": false,
        "actions": ["play", "pause"],
      ])

    runtime.enterPiPResult = true
    runtime.activatedTabs.removeAll()

    // Switch to Space B.
    store.perform(.space(spaceB.id))
    XCTAssertEqual(runtime.enteredPiPTabs, [videoTab.id.uuidString])
    XCTAssertEqual(runtime.activatedTabs, [], "Space B must wait until PiP opens")

    // Re-entrant reconcile (e.g. from onTabChanged or profile load) must NOT disarm the gate.
    engine.reconcile()
    XCTAssertEqual(
      runtime.activatedTabs, [],
      "re-entrant reconcile for the same Space must not hide the playing tab prematurely")

    // Once PiP actually opens, Space B activates with the latest reconciliation generation.
    engine.receivePictureInPicture(videoTab.id.uuidString, active: true)
    XCTAssertEqual(runtime.activatedTabs, [spaceBTab.id.uuidString])

    // Switching back to Space A closes the automatic PiP window.
    store.perform(.space(spaceA.id))
    XCTAssertEqual(runtime.exitedPiPTabs, [videoTab.id.uuidString])
  }
}

private final class AutoPiPTestRuntime: ARCChromiumRuntime, @unchecked Sendable {
  nonisolated(unsafe) var enterPiPResult = true
  nonisolated(unsafe) var enteredPiPTabs: [String] = []
  nonisolated(unsafe) var exitedPiPTabs: [String] = []
  nonisolated(unsafe) var activatedTabs: [String] = []
  nonisolated(unsafe) var tabOwners: [String: (windowID: String, profileID: String)] = [:]
  nonisolated(unsafe) var deferredProfileIDs: Set<String> = []
  nonisolated(unsafe) var deferredProfileCompletions: [String: (Error?) -> Void] = [:]

  override func isWindowOpenID(_ windowID: String) -> Bool { true }

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    if deferredProfileIDs.contains(profileID) {
      deferredProfileCompletions[profileID] = completion
      return
    }
    completion(nil)
  }

  func finishDeferredProfileLoad(_ profileID: String) {
    deferredProfileIDs.remove(profileID)
    deferredProfileCompletions.removeValue(forKey: profileID)?(nil)
  }

  override func openTabID(
    _ tabID: String, profileID: String, windowID: String, url: String
  ) throws {
    tabOwners[tabID] = (windowID, profileID)
  }

  override func windowID(forTabID tabID: String) -> String? { tabOwners[tabID]?.windowID }

  override func profileID(forTabID tabID: String) -> String? { tabOwners[tabID]?.profileID }

  override func activateProfileID(_ profileID: String, windowID: String) {}

  override func activateTabID(_ tabID: String) {
    activatedTabs.append(tabID)
  }

  override func extensions(forProfileID profileID: String) -> [[String: Any]] { [] }

  override func placeTabIDs(
    _ tabIDs: [String], pinnedIDs: [String], profileID: String, windowID: String
  ) -> Bool {
    true
  }

  override func refreshDownloads(forProfileID profileID: String) {}

  override func engineHandlesAutoPictureInPicture(forTabID tabID: String) -> Bool { false }

  override func enterPictureInPicture(
    inTabID tabID: String, completion: @escaping (Bool) -> Void
  ) {
    enteredPiPTabs.append(tabID)
    completion(enterPiPResult)
  }

  override func exitPictureInPicture(inTabID tabID: String) {
    exitedPiPTabs.append(tabID)
  }
}
