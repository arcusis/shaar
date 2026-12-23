// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import BrowserTestSupport
import Foundation
import Testing
import WebKit

@testable import ArcusisBrowser

/// Where WebKit cannot mute a page, sound in a tab that the user muted waits for a press on play.
@Suite(.serialized, .playsMedia) @MainActor
struct WebKitMutedTabTests {
  private static let player = URL(string: "https://player.example/watch")!
  private static let ordinary = URL(string: "https://earlier.example/")!

  @Test(arguments: [true, false])
  func aMutedTabKeepsItsSilenceWhenItsEngineChanges(isMuted: Bool) async throws {
    let runtime = MutingRuntime()
    let fixture = try await openTab(BrowserTab(url: Self.ordinary), runtime: runtime)
    if isMuted {
      #expect(fixture.engine.performMedia(.setMuted(true), tabID: fixture.tab.id))
    }
    #expect(fixture.engine.navigateCurrentPage(to: Self.player))
    let page = try await webKitPage(of: fixture)
    #expect(needsPress(page) == isMuted)
    #expect(savedTab(of: fixture)?.soundNeedsPress == isMuted)
    #expect(
      fixture.engine.engineNotices[fixture.tab.id]?.kind == .usesWebKit(soundNeedsPress: isMuted))

    runtime.muted = []
    #expect(fixture.engine.navigateCurrentPage(to: Self.ordinary))
    #expect(runtime.muted == (isMuted ? [fixture.tab.id.uuidString] : []))
    #expect(savedTab(of: fixture)?.soundNeedsPress == false)
  }

  /// The notice of a service appears once. That of a muted tab explains why it is silent.
  @Test func aMutedTabSaysSoEachTime() async throws {
    let fixture = try await openTab(BrowserTab(url: Self.ordinary), runtime: MutingRuntime())
    let id = fixture.tab.id
    fixture.store.preferences.noteWebKitNotice(for: Self.player, profileID: fixture.profileID)
    #expect(fixture.engine.navigateCurrentPage(to: Self.player))
    _ = try await webKitPage(of: fixture)
    #expect(fixture.engine.engineNotices.isEmpty)

    #expect(fixture.engine.navigateCurrentPage(to: Self.ordinary))
    #expect(fixture.engine.performMedia(.setMuted(true), tabID: id))
    #expect(fixture.engine.navigateCurrentPage(to: Self.player))
    _ = try await webKitPage(of: fixture)
    #expect(fixture.engine.engineNotices[id]?.kind == .usesWebKit(soundNeedsPress: true))
  }

  @Test(arguments: [true, false])
  func aSavedTabRemembersItsSilenceAfterARestart(isMuted: Bool) async throws {
    let runtime = MutingRuntime()
    let tab = BrowserTab(url: Self.player, soundNeedsPress: isMuted)
    let fixture = try await openTab(tab, runtime: runtime)
    #expect(needsPress(try await webKitPage(of: fixture)) == isMuted)
    #expect(savedTab(of: fixture)?.soundNeedsPress == isMuted)
    #expect(fixture.engine.navigateCurrentPage(to: Self.ordinary))
    #expect(runtime.muted == (isMuted ? [tab.id.uuidString] : []))
  }

  /// An extension can unmute the tab after the user.
  @Test func aTabThatIsAudibleAgainMovesWithItsSound() async throws {
    let fixture = try await openTab(BrowserTab(url: Self.ordinary), runtime: MutingRuntime())
    #expect(fixture.engine.performMedia(.setMuted(true), tabID: fixture.tab.id))
    fixture.store.media.update(
      fixture.tab.id, state: MediaSessionState(playbackState: .playing, muted: false))
    #expect(fixture.engine.navigateCurrentPage(to: Self.player))
    #expect(!needsPress(try await webKitPage(of: fixture)))
  }

  /// The sidebar player of a WebKit page always says that the page is not muted.
  @Test func aPageThatPlaysInWebKitDoesNotTakeTheMuteBack() async throws {
    let tab = BrowserTab(url: Self.player, soundNeedsPress: true)
    let fixture = try await openTab(tab, runtime: MutingRuntime())
    fixture.store.media.update(tab.id, state: MediaSessionState(playbackState: .playing))
    fixture.engine.forgetOverriddenMute(tab.id)
    #expect(fixture.engine.tabsMutedByUser == [tab.id])
  }

  @Test func aClosedTabIsForgotten() async throws {
    let fixture = try await openTab(
      BrowserTab(url: Self.player, soundNeedsPress: true), runtime: MutingRuntime())
    #expect(fixture.engine.tabsMutedByUser == [fixture.tab.id])
    fixture.store.closeTab(fixture.tab.id)
    #expect(fixture.engine.tabsMutedByUser.isEmpty)
  }

  /// The page asks to play again and again. Shaar's own questions to it must not count as a press.
  @Test(arguments: [true, false])
  func soundStartsByItselfOnlyInATabThatWasNotMuted(isMuted: Bool) async throws {
    let playback = WebKitBackgroundPlayback(interval: .milliseconds(50))
    let fixture = try WebKitTabFixture(playback: playback, canMute: false)
    let address = Self.player
    try #require(
      fixture.engine.webKitTabs.open(
        fixture.tab.id, profileID: fixture.profileID, address: address, isMuted: isMuted))
    let page = try #require(fixture.engine.webKitTabs.page(fixture.tab.id))
    try await fixture.show(Self.insistentPage, at: address.absoluteString, in: page)
    playback.pagesOnScreenChanged(to: [])
    try await waitUntil("The page has tried") { tries(of: page) >= 5 || !isMuted }
    if isMuted {
      #expect(try await plays(page) == false)
      // Scripts of the app count as the user's press in WebKit.
      _ = try await page.view.evaluateJavaScript("clip.play(); 0")
    }
    #expect(try await startsToPlay(page))
  }

  // MARK: Where WebKit can mute a page

  @Test func aMutedTabStaysMutedInWebKitAndPlays() async throws {
    let runtime = MutingRuntime()
    let fixture = try await openTab(
      BrowserTab(url: Self.ordinary), runtime: runtime, canMute: true)
    let id = fixture.tab.id
    #expect(fixture.engine.performMedia(.setMuted(true), tabID: id))
    #expect(fixture.engine.navigateCurrentPage(to: Self.player))
    let page = try await webKitPage(of: fixture)
    #expect(isMuted(page))
    #expect(!needsPress(page))
    #expect(savedTab(of: fixture)?.soundNeedsPress == true, "It is silent after a restart too")
    #expect(fixture.engine.engineNotices[id]?.kind == .usesWebKit(soundNeedsPress: false))

    #expect(fixture.engine.performMedia(.setMuted(false), tabID: id))
    #expect(!isMuted(page))
    #expect(savedTab(of: fixture)?.soundNeedsPress == false)
    runtime.muted = []
    #expect(fixture.engine.navigateCurrentPage(to: Self.ordinary))
    #expect(runtime.muted.isEmpty)
  }

  @Test func aTabMutedInWebKitIsMutedInChromium() async throws {
    let runtime = MutingRuntime()
    let fixture = try await openTab(BrowserTab(url: Self.player), runtime: runtime, canMute: true)
    let page = try await webKitPage(of: fixture)
    #expect(!isMuted(page))
    #expect(fixture.engine.performMedia(.setMuted(true), tabID: fixture.tab.id))
    #expect(isMuted(page))
    #expect(fixture.engine.navigateCurrentPage(to: Self.ordinary))
    #expect(runtime.muted == [fixture.tab.id.uuidString])
  }

  private func isMuted(_ page: WebKitPage) -> Bool {
    (page.view.value(forKey: "_mediaMutedState") as? UInt ?? 0) & 1 == 1
  }

  private func openTab(
    _ tab: BrowserTab, runtime: MutingRuntime, canMute: Bool = false
  ) async throws -> WebKitTabFixture {
    let fixture = try WebKitTabFixture(tab, runtime: runtime, canMute: canMute)
    fixture.engine.reconcile()
    try await waitUntil("The tab opens") { fixture.engine.shownTabs.contains(tab.id) }
    return fixture
  }

  private func webKitPage(of fixture: WebKitTabFixture) async throws -> WebKitPage {
    try await waitUntil("WebKit has the tab") {
      fixture.engine.webKitTabs.page(fixture.tab.id) != nil
    }
    return try #require(fixture.engine.webKitTabs.page(fixture.tab.id))
  }

  private func savedTab(of fixture: WebKitTabFixture) -> BrowserTab? {
    fixture.store.session.page(forTabID: fixture.tab.id)?.tab
  }

  private func needsPress(_ page: WebKitPage) -> Bool {
    page.view.configuration.mediaTypesRequiringUserActionForPlayback.contains(.audio)
  }

  private func plays(_ page: WebKitPage) async throws -> Bool {
    try await page.view.evaluateJavaScript("!clip.paused") as? Bool ?? false
  }

  /// The page counts on while the test sleeps, so the test may never see a certain number.
  private func tries(of page: WebKitPage) -> Int {
    page.title.split(separator: " ").last.flatMap { Int($0) } ?? 0
  }

  private func startsToPlay(_ page: WebKitPage) async throws -> Bool {
    for _ in 0..<300 {
      if try await plays(page) { return true }
      try await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  /// A clip with a quiet tone that the page starts by itself.
  private static let insistentPage = """
    <title>Player</title><audio id="clip" loop></audio><script>
    const rate = 8000, data = new DataView(new ArrayBuffer(44 + rate * 2));
    const text = (at, s) => [...s].forEach((c, i) => data.setUint8(at + i, c.charCodeAt(0)));
    text(0, 'RIFF'); data.setUint32(4, 36 + rate * 2, true); text(8, 'WAVEfmt ');
    data.setUint32(16, 16, true); data.setUint16(20, 1, true); data.setUint16(22, 1, true);
    data.setUint32(24, rate, true); data.setUint32(28, rate * 2, true);
    data.setUint16(32, 2, true); data.setUint16(34, 16, true);
    text(36, 'data'); data.setUint32(40, rate * 2, true);
    for (let i = 0; i < rate; i++) data.setInt16(44 + i * 2, i % 2, true);
    clip.src = URL.createObjectURL(new Blob([data], { type: 'audio/wav' }));
    let tries = 0;
    const count = (tries) => { document.title = `Player tried ${tries}`; };
    count(tries);
    // WebKit slows the timers of a hidden page, but not those of its workers.
    const clock = new Blob(['setInterval(() => postMessage(0), 20)']);
    new Worker(URL.createObjectURL(clock)).onmessage = () => {
      if (clip.paused) clip.play().catch(() => {});
      count(++tries);
    };
    </script>
    """
}

private final class MutingRuntime: ChromiumTabsRuntime, @unchecked Sendable {
  nonisolated(unsafe) var muted: [String] = []

  override func setMuted(_ muted: Bool, tabID: String) -> Bool {
    if muted { self.muted.append(tabID) }
    return true
  }
}
