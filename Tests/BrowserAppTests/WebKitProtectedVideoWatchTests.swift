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
      let time = 0;
      Object.defineProperty(clip, 'readyState', { value: 4 });
      Object.defineProperty(clip, 'currentTime', { get: () => time });
      \(Self.isEncrypted); \(Self.starts);
      window.going = setInterval(() => {
        time += 0.05; clip.dispatchEvent(new Event('timeupdate'))
      }, 50)
      """, in: page)
    try await Task.sleep(for: .milliseconds(1500))
    #expect(!offersSafari(fixture))
    try await pretend("clearInterval(going)", in: page)
    try await waitUntil("The notice appears once it stands still") { offersSafari(fixture) }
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
