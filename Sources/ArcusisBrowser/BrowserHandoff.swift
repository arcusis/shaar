// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Observation

enum BrowserHandoff {
  static let activityType = NSUserActivityTypeBrowsingWeb

  static func webURL(_ url: URL?) -> URL? {
    guard let url else { return nil }
    return IncomingURLPolicy.url(from: url.absoluteString)
  }

  /// The page a window may offer to Handoff. Private windows offer nothing,
  /// so their pages never reach the user's other devices.
  static func publishedURL(_ url: URL?, isPrivate: Bool) -> URL? {
    isPrivate ? nil : webURL(url)
  }

  @discardableResult
  static func update(
    _ activity: NSUserActivity, for url: URL?, title: String?
  ) -> Bool {
    guard let url = webURL(url) else {
      activity.isEligibleForHandoff = false
      activity.webpageURL = nil
      activity.title = nil
      return false
    }
    let pageTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
    activity.title = pageTitle?.isEmpty == false ? pageTitle : url.host()
    activity.webpageURL = url
    activity.isEligibleForHandoff = true
    activity.isEligibleForSearch = false
    activity.isEligibleForPublicIndexing = false
    return true
  }

  static func continuationURL(for activity: NSUserActivity) -> URL? {
    guard activity.activityType == activityType else { return nil }
    return webURL(activity.webpageURL)
  }

  /// Owned only by a regular browser window. Resigning key withdraws its page
  /// synchronously, even when the next window is private or has no SwiftUI view.
  @MainActor
  final class Publisher {
    private let publish: (NSUserActivity) -> Void
    private var observation: Task<Void, Never>?
    private(set) var activity: NSUserActivity?

    init(publish: @escaping (NSUserActivity) -> Void = { $0.becomeCurrent() }) {
      self.publish = publish
    }

    func start(in store: BrowserStore) {
      guard observation == nil, !store.isPrivate else { return }
      let pages = Observations { [weak store] in
        guard let store, !store.showsHistoryPage, let tab = store.session.selectedPage?.tab,
          let url = publishedURL(tab.url, isPrivate: store.isPrivate)
        else { return nil as Page? }
        return Page(url: url, title: tab.title)
      }
      observation = Task { [weak self] in
        var previous: Page?
        for await page in pages {
          guard !Task.isCancelled, let self else { return }
          guard page != previous else { continue }
          previous = page
          guard let page else {
            withdraw()
            continue
          }
          if activity?.webpageURL != page.url { withdraw() }
          let current = activity ?? NSUserActivity(activityType: activityType)
          update(current, for: page.url, title: page.title)
          if activity == nil {
            activity = current
            publish(current)
          }
        }
      }
    }

    func stop() {
      observation?.cancel()
      observation = nil
      withdraw()
    }

    private func withdraw() {
      guard let activity else { return }
      activity.resignCurrent()
      update(activity, for: nil, title: nil)
      activity.invalidate()
      self.activity = nil
    }

    isolated deinit { stop() }

    private struct Page: Equatable, Sendable {
      let url: URL
      let title: String
    }
  }
}
