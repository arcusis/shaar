// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

@testable import ArcusisBrowser

/// A clip that says it is encrypted and has nothing to play stands for one without its key.
@Suite(.serialized) @MainActor
struct WebKitProtectedVideoWatchTests {
  private static let html = "<title>Player</title><video id='clip' muted></video>"

  private func open(patience: Duration = .milliseconds(200)) async throws -> (
    WebKitTabFixture, WebKitPage
  ) {
    let fixture = try WebKitTabFixture(
      protectedVideo: WebKitProtectedVideoWatch(patience: patience))
    return (fixture, try await fixture.open(Self.html))
  }

  private func run(_ script: String, in page: WebKitPage) async throws {
    _ = try await page.view.evaluateJavaScript("\(script); 0")
  }

  /// The watch does not see what the page's own scripts change about a clip, so this runs beside it.
  private func pretend(_ script: String, in page: WebKitPage) async throws {
    _ = try await page.view.evaluateJavaScript("\(script); 0", contentWorld: .defaultClient)
  }

  private func offersSafari(_ fixture: WebKitTabFixture) -> Bool {
    fixture.engine.engineNotices[fixture.tab.id]?.kind == .offersSafari
  }

  private nonisolated static let isEncrypted = "clip.dispatchEvent(new Event('encrypted'))"
  private nonisolated static let starts = "clip.play().catch(() => {})"

  @Test func aProtectedClipThatStandsStillOffersSafari() async throws {
    let (fixture, page) = try await open()
    try await run("\(Self.isEncrypted); \(Self.starts)", in: page)
    try await waitUntil("The notice appears") { offersSafari(fixture) }
    #expect(fixture.engine.engineNotices[fixture.tab.id]?.address == page.address)

    fixture.engine.dismissEngineNotice(for: fixture.tab.id)
    try await run("clip.dispatchEvent(new Event('waiting'))", in: page)
    try await Task.sleep(for: .milliseconds(500))
    #expect(!offersSafari(fixture), "A dismissed notice stays away on this page")
  }

  /// A live stream jumps to the present first. That reports a new time although nothing plays.
  @Test func aClipThatStandsStillAfterAJumpOffersSafari() async throws {
    let (fixture, page) = try await open()
    try await pretend(
      """
      Object.defineProperty(clip, 'readyState', { value: 4 });
      \(Self.isEncrypted); \(Self.starts); clip.dispatchEvent(new Event('timeupdate'))
      """, in: page)
    try await waitUntil("The notice appears") { offersSafari(fixture) }
  }

  @Test func aClipThatGoesOnOffersNothing() async throws {
    let (fixture, page) = try await open(patience: .milliseconds(600))
    try await pretend(
      """
      // The clock and not a timer, because WebKit holds up the timers of a page that nobody sees.
      window.stoppedAt = null;
      Object.defineProperty(clip, 'readyState', { value: 4 });
      Object.defineProperty(clip, 'currentTime', { get: () => stoppedAt ?? performance.now() });
      \(Self.isEncrypted); \(Self.starts);
      window.going = setInterval(() => clip.dispatchEvent(new Event('timeupdate')), 50)
      """, in: page)
    try await Task.sleep(for: .milliseconds(1500))
    #expect(!offersSafari(fixture))
    try await pretend(
      """
      clearInterval(going); stoppedAt = performance.now();
      clip.dispatchEvent(new Event('timeupdate'))
      """, in: page)
    try await waitUntil("The notice appears once it stands still") { offersSafari(fixture) }
  }

  /// Counts what the watch does with a clip that has data and stands still.
  private nonisolated static let standsStill = """
    window.calls = [];
    window.ready = 4;
    Object.defineProperty(clip, 'readyState', { get: () => ready });
    for (const name of ['pause', 'play']) {
      const call = clip[name];
      clip[name] = () => { calls.push(name); return call.call(clip); };
    }
    \(isEncrypted); HTMLMediaElement.prototype.play.call(clip).catch(() => {})
    """

  private func calls(in page: WebKitPage) async throws -> String? {
    try await page.view.evaluateJavaScript("calls.join(' ')", contentWorld: .defaultClient)
      as? String
  }

  @Test func aClipThatStandsStillIsPausedAndPlayedOnce() async throws {
    let (fixture, page) = try await open(patience: .milliseconds(400))
    try await pretend(Self.standsStill, in: page)
    try await waitUntil("The notice appears") { offersSafari(fixture) }
    try await pretend("clip.dispatchEvent(new Event('timeupdate'))", in: page)
    try await Task.sleep(for: .milliseconds(600))
    #expect(try await calls(in: page) == "pause play")
    try await pretend("clip.dispatchEvent(new Event('emptied'))", in: page)
    try await pretend("clip.dispatchEvent(new Event('timeupdate'))", in: page)
    try await Task.sleep(for: .milliseconds(300))
    #expect(try await calls(in: page) == "pause play pause play", "The next stream may need it too")
  }

  @Test(arguments: [
    "ready = 2", "HTMLMediaElement.prototype.pause.call(clip)",
    "Object.defineProperty(clip, 'seeking', { value: true })",
  ])
  func noOtherClipIsRestarted(_ change: String) async throws {
    let (fixture, page) = try await open(patience: .milliseconds(400))
    try await pretend("\(Self.standsStill); \(change)", in: page)
    try await Task.sleep(for: .milliseconds(600))
    #expect(try await calls(in: page) == "")
    withExtendedLifetime(fixture) {}
  }

  @Test func theNextPageTakesTheNoticeAway() async throws {
    let (fixture, page) = try await open()
    try await run("\(Self.starts); \(Self.isEncrypted)", in: page)
    try await waitUntil("The notice appears") { offersSafari(fixture) }
    try await fixture.show(Self.html, at: "https://player.example/next", in: page)
    #expect(!offersSafari(fixture))
  }

  @Test(arguments: [
    // Not protected, only prepared, and stopped by the user in time.
    starts, isEncrypted, "\(isEncrypted); \(starts); clip.pause()",
  ])
  func noOtherClipOffersSafari(_ script: String) async throws {
    let (fixture, page) = try await open()
    try await run(script, in: page)
    try await Task.sleep(for: .milliseconds(600))
    #expect(!offersSafari(fixture))
  }

  @Test func aLateReportOfAClosedPageDoesNothing() async throws {
    let (fixture, page) = try await open()
    fixture.store.closeTab(fixture.tab.id)
    fixture.engine.protectedVideo(in: page, fails: true)
    #expect(fixture.engine.engineNotices.isEmpty)
  }
}
