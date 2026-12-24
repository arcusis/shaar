// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import WebKit

/// The sidebar player for WebKit pages that are not on screen: whether they play, Pause and Play.
///
/// WebKit does not report when playback starts or stops. So a page is asked when it leaves the
/// screen and when it reports something else. It is asked again only while it plays, and for a
/// minute after that, because the next episode or track may follow. A silent clip counts as
/// playing.
@MainActor
final class WebKitBackgroundPlayback {
  /// `requestMediaPlaybackState` is wrong too often: it says playing for a clip that never played,
  /// and paused when a second clip is. WebKit sets the page's media session after the clip that
  /// last started or stopped, also outside the document. That can be the wrong one of two clips,
  /// and a page can overwrite it, so the clips in the document count as well. The script runs
  /// apart from the page's own scripts.
  private static let playsScript = """
    navigator.mediaSession?.playbackState === 'playing'
      || [...document.querySelectorAll('audio, video')].some(clip => !clip.paused)
    """

  weak var tabs: WebKitTabs?
  private let interval: Duration
  /// How long a page that stopped is still asked.
  private let patience: Duration
  private var offScreen: Set<UUID> = []
  /// Pages that play, or may do so. They are asked after each interval, once at least. A page that
  /// does not play is dropped when its time is up.
  private var watched: [UUID: ContinuousClock.Instant] = [:]
  /// Pages that the user paused in the sidebar. WebKit lets nothing play in them until that ends.
  private var suspended: Set<UUID> = []
  private var watching: Task<Void, Never>?
  private let plays: @MainActor (WKWebView?) async -> Bool

  /// Whether any page is still asked. Nothing runs otherwise.
  var isWatching: Bool { watching != nil }

  init(
    interval: Duration = .seconds(3), patience: Duration = .seconds(60),
    plays: @escaping @MainActor (WKWebView?) async -> Bool = WebKitBackgroundPlayback.plays
  ) {
    self.interval = interval
    self.patience = patience
    self.plays = plays
  }

  func pagesOnScreenChanged(to onScreen: Set<UUID>) {
    guard let tabs else { return }
    for id in offScreen.intersection(onScreen) { forget(id) }
    for id in tabs.ids.subtracting(onScreen) where offScreen.insert(id).inserted { watch(id) }
  }

  /// The title or address changed, or a load ended. The page may play something else now.
  func pageChanged(_ id: UUID) {
    if offScreen.contains(id) { watch(id) }
  }

  /// A new document starts without the pause of the one before it. It may be the next episode, so
  /// the time that is left to the page stays.
  func documentChanged(_ id: UUID) {
    let end = watched[id]
    pageFailed(id)
    watched[id] = end
  }

  func pageFailed(_ id: UUID) {
    guard offScreen.contains(id) else { return }
    forget(id)
    offScreen.insert(id)
  }

  func perform(_ command: MediaCommand, on page: WebKitPage) -> Bool {
    let id = page.tabID
    guard offScreen.contains(id) else { return false }
    switch command {
    case .perform(.pause, _):
      guard suspended.insert(id).inserted else { return true }
      watched[id] = nil
      page.view.setAllMediaPlaybackSuspended(true, completionHandler: nil)
      show(.paused, for: id)
    case .perform(.play, _):
      guard suspended.remove(id) != nil else { return false }
      show(.playing, for: id)
      page.view.setAllMediaPlaybackSuspended(false) { [weak self] in
        guard let self, offScreen.contains(id) else { return }
        watch(id, for: patience)
      }
    default: return false
    }
    return true
  }

  func muteChanged(_ id: UUID) {
    guard let state = tabs?.engine?.store?.media.sessions[id] else { return }
    show(state.playbackState, for: id)
  }

  /// Ends the pause, so that the site's own play button works again. The video itself stays paused.
  func forget(_ id: UUID) {
    offScreen.remove(id)
    watched[id] = nil
    tabs?.engine?.store?.media.remove(id)
    guard suspended.remove(id) != nil, let view = tabs?.page(id)?.view else { return }
    view.pauseAllMediaPlayback(completionHandler: nil)
    view.setAllMediaPlaybackSuspended(false, completionHandler: nil)
  }

  private func watch(_ id: UUID, for time: Duration = .zero) {
    guard !suspended.contains(id) else { return }
    let end = ContinuousClock.now + time
    watched[id] = max(watched[id] ?? end, end)
    guard watching == nil else { return }
    watching = Task { [weak self, interval] in
      while await self?.askWatchedPages() == true { try? await Task.sleep(for: interval) }
    }
  }

  /// Returns whether to ask again later. The wait also follows the last answer, so a page that
  /// reports many changes is not asked more often.
  private func askWatchedPages() async -> Bool {
    guard !watched.isEmpty else {
      watching = nil
      return false
    }
    for id in watched.keys {
      let page = tabs?.page(id)
      let document = tabs?.engine?.pages[id]?.documentID
      let plays = await self.plays(page?.view)
      // The page may have been closed, paused, shown or replaced by the next one while WebKit
      // answered.
      guard let end = watched[id], tabs?.page(id) === page,
        tabs?.engine?.pages[id]?.documentID == document
      else { continue }
      show(plays ? .playing : .none, for: id)
      if plays {
        watched[id] = .now + patience
      } else if end <= .now {
        watched[id] = nil
      }
    }
    return true
  }

  static func plays(_ view: WKWebView?) async -> Bool {
    let answer = try? await view?.evaluateJavaScript(
      playsScript, in: nil, contentWorld: .defaultClient)
    return answer as? Bool ?? false
  }

  private func show(_ playback: MediaPlaybackState, for id: UUID) {
    var state = MediaSessionState(playbackState: playback, actions: [.play, .pause])
    state.canMute = tabs?.canMute == true
    state.muted = state.canMute && tabs?.engine?.tabsMutedByUser.contains(id) == true
    tabs?.engine?.store?.media.update(id, state: state)
  }
}
