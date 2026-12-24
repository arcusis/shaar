// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import Testing
import WebKit

@testable import ArcusisBrowser

/// The sidebar player for a WebKit page that is not on screen. The clip has no sound in it.
@Suite(.serialized, .playsMedia) @MainActor
struct WebKitBackgroundPlaybackTests {
  @Test func aPlayingPageGetsAPlayerOnlyWhileItIsOffScreen() async throws {
    let window = try await PlayingTab()
    #expect(window.card == nil)
    #expect(!window.playback.isWatching)

    try await window.leave()
    #expect(window.card?.playPauseAction == .pause)
    #expect(window.card?.canMute == true)
    #expect(window.store.miniPlayerItem?.pageTitle == "Player")
    #expect(window.playback.isWatching)

    window.store.selectPage(window.tab)
    #expect(window.card == nil)
    try await waitUntil("Nobody asks any more") { !window.playback.isWatching }
    #expect(try await window.isPlaying)
  }

  @Test func theOtherHalfOfASplitIsOnScreen() async throws {
    let window = try await PlayingTab()
    window.store.addToSplit(window.fixture.other.id, beside: window.tab, edge: .right)
    window.store.focusSplitTab(window.fixture.other.id)
    #expect(!window.playback.isWatching)

    window.store.receiveHTMLFullscreen(window.fixture.other.id, active: true)
    window.fixture.engine.reconcile()
    #expect(window.store.visiblePageIDs == [window.fixture.other.id])
    #expect(!window.playback.isWatching, "It is only covered for a while")
    #expect(window.card == nil)
  }

  @Test func pauseHoldsThePageUntilPlay() async throws {
    let window = try await PlayingTab()
    try await window.leave()

    #expect(window.send(.perform(.pause)))
    try await window.waitForPlaying(false)
    try await window.press()
    #expect(try await !window.isPlaying, "The page cannot go on by itself")
    try await window.run("document.title = 'Paused'")
    try await Task.sleep(for: .milliseconds(300))
    #expect(window.card?.playPauseAction == .play)
    #expect(!window.playback.isWatching)

    #expect(window.send(.perform(.play)))
    try await window.waitForPlaying(true)
    try await Task.sleep(for: .milliseconds(300))
    #expect(window.card?.playPauseAction == .pause)
  }

  @Test func thePagesOwnButtonWorksAfterTheReturn() async throws {
    let window = try await PlayingTab()
    try await window.leave()
    #expect(window.send(.perform(.pause)))

    window.store.selectPage(window.tab)
    try await window.waitForPlaying(false)
    #expect(await window.page.view.requestMediaPlaybackState() == .paused)
    try await window.press()
    try await window.waitForPlaying(true)
  }

  @Test func thePlayerGoesWhenThePageStopsAndReturnsWhenItGoesOn() async throws {
    let window = try await PlayingTab(patience: .milliseconds(300))
    try await window.leave()
    try await window.run("clip.pause()")
    try await waitUntil("The player goes") { window.card == nil }
    try await waitUntil("Nobody asks any more") { !window.playback.isWatching }

    try await window.press()
    try await window.run("document.title = 'Next part'")
    try await waitUntil("The player is back") { window.card?.isPlaying == true }
  }

  @Test(arguments: Gap.allCases)
  fileprivate func thePlayerComesBackByItselfAfterAGap(_ gap: Gap) async throws {
    let window = try await PlayingTab()
    try await window.leave()
    switch gap {
    case .stops: try await window.run("clip.pause()")
    case .nextPage:
      try await window.fixture.show(
        PlayingTab.html, at: "https://player.example/next", in: window.page)
    case .waitsAfterPlay:
      #expect(window.send(.perform(.pause)))
      #expect(window.send(.perform(.play)))
      try await window.run("clip.pause()")
    }
    try await waitUntil("The player goes") { window.card == nil }
    // The first of these answers can still be about the page before.
    let answered = window.answers.count
    try await waitUntil("The page answers twice") { window.answers.count >= answered + 2 }
    #expect(window.card == nil)

    try await window.press()
    try await waitUntil("The player is back") { window.card?.isPlaying == true }
  }

  @Test func aPageThatNeverPlayedIsAskedOnce() async throws {
    let playback = WebKitBackgroundPlayback(interval: .milliseconds(100))
    let fixture = try WebKitTabFixture(playback: playback)
    _ = try await fixture.open(PlayingTab.html)
    fixture.engine.reconcile()
    fixture.store.selectPage(fixture.other.id)
    #expect(playback.isWatching)
    try await waitUntil("Nobody asks any more") { !playback.isWatching }
    #expect(fixture.store.media.sessions.isEmpty)
  }

  /// Many services play a clip that is not in the document, or keep a second one that is paused.
  @Test(arguments: [
    "window.clip = new Audio(clip.src); document.querySelector('audio').remove(); setTimeout(() => clip.play(), 100)",
    "window.second = new Audio(clip.src); second.play().then(() => second.pause())",
    "navigator.mediaSession.playbackState = 'none'",
  ])
  func aPageThatPlaysIsFound(_ change: String) async throws {
    let window = try await PlayingTab()
    try await window.run(change)
    try await Task.sleep(for: .milliseconds(300))
    try await window.leave()
  }

  @Test func aNewPageInThePausedTabCanPlay() async throws {
    let window = try await PlayingTab()
    try await window.leave()
    #expect(window.send(.perform(.pause)))
    try await window.fixture.show(
      PlayingTab.html, at: "https://player.example/next", in: window.page)
    #expect(window.card == nil)
    try await window.press()
    try await window.waitForPlaying(true)
  }

  @Test func aPausedPageThatFailsLosesItsPlayer() async throws {
    let window = try await PlayingTab()
    try await window.leave()
    #expect(window.send(.perform(.pause)))
    window.fixture.engine.webKitTabs.page(window.page, failed: .processEnded)
    #expect(window.card == nil)
    try await waitUntil("Nobody asks any more") { !window.playback.isWatching }
  }

  @Test(arguments: [true, false])
  func thePlayerGoesWithThePage(_ closes: Bool) async throws {
    let window = try await PlayingTab()
    try await window.leave()
    if closes {
      window.store.closeTab(window.tab)
    } else {
      #expect(
        window.fixture.engine.navigateOutsideChromium(
          window.tab, to: URL(string: "https://earlier.example/")!))
    }
    #expect(window.fixture.engine.webKitTabs.page(window.tab) == nil)
    #expect(window.card == nil)
    try await waitUntil("Nobody asks any more") { !window.playback.isWatching }
    #expect(window.card == nil)
  }

  @Test func thePlayerMutesThePage() async throws {
    let window = try await PlayingTab()
    try await window.leave()
    for muted in [true, false] {
      #expect(window.send(.setMuted(muted)))
      #expect(window.card?.muted == muted)
      try await Task.sleep(for: .milliseconds(300))
      #expect(window.card?.muted == muted, "The next answer of the page keeps it")
      #expect(window.card?.isPlaying == true)
    }
    #expect(!window.send(.setVolume(0.5)))
  }

  @Test func muteAndVolumeAreMissingWhereWebKitHasNone() async throws {
    let window = try await PlayingTab(canMute: false)
    try await window.leave()
    #expect(!window.send(.setMuted(true)))
    #expect(!window.send(.setVolume(0.5)))
    let state = try #require(window.card)
    #expect(try drawing(of: state, muted: true) == drawing(of: state, muted: false))
    var withMute = state
    withMute.canMute = true
    #expect(try drawing(of: withMute, muted: true) != drawing(of: withMute, muted: false))
    #expect(height(of: state) < height(of: withMute), "The volume needs no place")
  }

  /// The player as it looks with the pointer over it.
  private func player(_ state: MediaSessionState) -> SidebarMediaPlayer {
    SidebarMediaPlayer(
      volumeIsVisible: true,
      item: MiniPlayerItem(tabID: UUID(), pageTitle: "Player", favicon: nil, state: state),
      onSelect: {}, onCommand: { _ in })
  }

  private func drawing(of state: MediaSessionState, muted: Bool) throws -> Data {
    var state = state
    state.muted = muted
    return try VisualCapture.pngOffscreen(player(state), size: NSSize(width: 200, height: 120))
  }

  private func height(of state: MediaSessionState) -> CGFloat {
    NSHostingView(rootView: player(state)).fittingSize.height
  }
}

/// What a page says too late. Nothing plays here: the test answers for the page.
@Suite(.serialized) @MainActor
struct WebKitLatePlaybackAnswerTests {
  @Test(arguments: [true, false])
  func anAnswerCountsOnlyForThePageThatWasAsked(_ goesOn: Bool) async throws {
    let question = HeldQuestion()
    let playback = WebKitBackgroundPlayback(
      interval: .milliseconds(10), plays: { _ in await question.ask() })
    let fixture = try WebKitTabFixture(playback: playback)
    let page = try await fixture.open()
    fixture.engine.reconcile()
    fixture.store.selectPage(fixture.other.id)
    try await waitUntil("The page is asked") { question.isOpen }

    if goesOn {
      try await fixture.show("<title>Next</title>", at: "https://player.example/next", in: page)
    }
    question.answer(true)
    try await waitUntil("The page is asked again") { question.isOpen }
    let card = fixture.store.media.sessions[page.tabID]
    #expect((card?.isPlaying == true) != goesOn)

    question.answer(true)
    try await waitUntil("The page is asked once more") { question.isOpen }
    #expect(fixture.store.media.sessions[page.tabID]?.isPlaying == true)
    fixture.store.closeTab(page.tabID)
    question.answer(false)
    try await waitUntil("Nobody asks any more") { !playback.isWatching }
  }
}

/// Keeps the question to the page open until the test answers it.
@MainActor
private final class HeldQuestion {
  private var waiting: CheckedContinuation<Bool, Never>?
  var isOpen: Bool { waiting != nil }

  func ask() async -> Bool { await withCheckedContinuation { waiting = $0 } }

  func answer(_ plays: Bool) {
    waiting?.resume(returning: plays)
    waiting = nil
  }
}

@MainActor
private final class AnswerCount { var count = 0 }

/// Why a page that has played off screen is silent for a while.
private enum Gap: CaseIterable {
  case stops, nextPage, waitsAfterPlay
}

/// A selected WebKit tab that plays a clip, and another tab.
@MainActor
private final class PlayingTab {
  let fixture: WebKitTabFixture
  let page: WebKitPage
  let playback: WebKitBackgroundPlayback
  let answers = AnswerCount()

  var store: BrowserStore { fixture.store }
  var tab: UUID { page.tabID }
  var card: MediaSessionState? { store.media.sessions[tab] }
  var isPlaying: Bool {
    get async throws { try await page.view.evaluateJavaScript("!clip.paused") as? Bool ?? false }
  }

  init(patience: Duration = .seconds(60), canMute: Bool = true) async throws {
    playback = WebKitBackgroundPlayback(
      interval: .milliseconds(100), patience: patience,
      plays: { [answers] view in
        let plays = await WebKitBackgroundPlayback.plays(view)
        answers.count += 1
        return plays
      })
    fixture = try WebKitTabFixture(playback: playback, canMute: canMute)
    page = try await fixture.open(Self.html)
    fixture.engine.reconcile()
    try await press()
    try await waitForPlaying(true)
  }

  func leave() async throws {
    store.selectPage(fixture.other.id)
    try await waitUntil("The player shows the page") { card?.isPlaying == true }
  }

  func send(_ command: MediaCommand) -> Bool { store.performMedia(command, tabID: tab) }

  func waitForPlaying(_ expected: Bool, sourceLocation: SourceLocation = #_sourceLocation)
    async throws
  {
    for _ in 0..<300 {
      if try await isPlaying == expected { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("The clip plays: \(!expected)", sourceLocation: sourceLocation)
  }

  /// The page's own play button.
  func press() async throws { try await run("clip.play()") }

  func run(_ script: String) async throws {
    _ = try await page.view.evaluateJavaScript("\(script); 0")
  }

  /// Ten seconds of silence, made in the page.
  static let html = """
    <title>Player</title><audio id="clip" loop></audio><script>
    const rate = 8000, data = new DataView(new ArrayBuffer(44 + rate * 20));
    const text = (at, s) => [...s].forEach((c, i) => data.setUint8(at + i, c.charCodeAt(0)));
    text(0, 'RIFF'); data.setUint32(4, 36 + rate * 20, true); text(8, 'WAVEfmt ');
    data.setUint32(16, 16, true); data.setUint16(20, 1, true); data.setUint16(22, 1, true);
    data.setUint32(24, rate, true); data.setUint32(28, rate * 2, true);
    data.setUint16(32, 2, true); data.setUint16(34, 16, true);
    text(36, 'data'); data.setUint32(40, rate * 20, true);
    clip.src = URL.createObjectURL(new Blob([data], { type: 'audio/wav' }));
    </script>
    """
}
