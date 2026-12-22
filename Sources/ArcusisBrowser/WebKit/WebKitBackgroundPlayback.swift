// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import WebKit

/// The sidebar player for WebKit pages that are not on screen: whether they play, Pause and Play.
///
/// WebKit answers whether a page plays, but does not report a change. So a page is asked when it
/// leaves the screen and when it reports something else, and again only while it plays. WebKit does
/// not tell whether there is sound, and it has no public way to mute a page.
@MainActor
final class WebKitBackgroundPlayback {
  weak var tabs: WebKitTabs?
  private let interval: Duration
  private var offScreen: Set<UUID> = []
  /// Pages that play, or may do so. They are asked again after the interval.
  private var watched: Set<UUID> = []
  /// Pages that the user paused in the sidebar. WebKit lets nothing play in them until that ends.
  private var suspended: Set<UUID> = []
  private var watching: Task<Void, Never>?

  /// Whether any page is still asked. Nothing runs otherwise.
  var isWatching: Bool { watching != nil }

  init(interval: Duration = .seconds(3)) { self.interval = interval }

  func pagesOnScreenChanged(to onScreen: Set<UUID>) {
    guard let tabs else { return }
    for id in offScreen.intersection(onScreen) { forget(id) }
    for id in tabs.ids.subtracting(onScreen) where offScreen.insert(id).inserted { watch(id) }
  }

  /// The title or address changed, or a load ended. The page may play something else now.
  func pageChanged(_ id: UUID) {
    if offScreen.contains(id) { watch(id) }
  }

  /// A new document starts without the pause of the one before it.
  func documentChanged(_ id: UUID) {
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
      watched.remove(id)
      page.view.setAllMediaPlaybackSuspended(true, completionHandler: nil)
      show(.paused, for: id)
    case .perform(.play, _):
      guard suspended.remove(id) != nil else { return false }
      show(.playing, for: id)
      page.view.setAllMediaPlaybackSuspended(false) { [weak self] in self?.pageChanged(id) }
    default: return false
    }
    return true
  }

  /// Ends the pause, so that the site's own play button works again. The video itself stays paused.
  func forget(_ id: UUID) {
    offScreen.remove(id)
    watched.remove(id)
    tabs?.engine?.store?.media.remove(id)
    guard suspended.remove(id) != nil, let view = tabs?.page(id)?.view else { return }
    view.pauseAllMediaPlayback(completionHandler: nil)
    view.setAllMediaPlaybackSuspended(false, completionHandler: nil)
  }

  private func watch(_ id: UUID) {
    guard !suspended.contains(id) else { return }
    watched.insert(id)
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
    for id in watched {
      let page = tabs?.page(id)
      let plays = await page?.view.requestMediaPlaybackState() == .playing
      // The page may have been closed, paused or shown while WebKit answered.
      guard watched.contains(id), tabs?.page(id) === page else { continue }
      show(plays ? .playing : .none, for: id)
      if !plays { watched.remove(id) }
    }
    return true
  }

  private func show(_ playback: MediaPlaybackState, for id: UUID) {
    var state = MediaSessionState(playbackState: playback, actions: [.play, .pause])
    state.canMute = false
    tabs?.engine?.store?.media.update(id, state: state)
  }
}
