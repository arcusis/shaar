// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import BrowserTestSupport
import Foundation
import Testing

@testable import ArcusisBrowser

@Test func browsingActivityAdvertisesOnlySafeWebPages() throws {
  let url = try #require(URL(string: "https://handoff.example/article"))
  let activity = NSUserActivity(activityType: BrowserHandoff.activityType)

  #expect(BrowserHandoff.update(activity, for: url, title: "  Article title  "))
  #expect(activity.webpageURL == url)
  #expect(activity.title == "Article title")
  #expect(activity.isEligibleForHandoff)
  #expect(!activity.isEligibleForSearch)
  #expect(!activity.isEligibleForPublicIndexing)
  #expect(BrowserHandoff.continuationURL(for: activity) == url)

  let credentialURL = try #require(URL(string: "https://name:secret@handoff.example/"))
  #expect(!BrowserHandoff.update(activity, for: credentialURL, title: nil))
  #expect(!activity.isEligibleForHandoff)
  #expect(activity.title == nil)
  #expect(activity.webpageURL == nil)
  #expect(BrowserHandoff.webURL(URL(string: "javascript:alert(1)")) == nil)
}

@Test func continuationRequiresTheBrowsingWebActivityType() throws {
  let activity = NSUserActivity(activityType: "com.example.unrelated")
  activity.webpageURL = URL(string: "https://handoff.example/")

  #expect(BrowserHandoff.continuationURL(for: activity) == nil)
}

@Test func privateWindowsOfferNothingToHandoff() throws {
  let url = try #require(URL(string: "https://handoff.example/private"))

  #expect(BrowserHandoff.publishedURL(url, isPrivate: true) == nil)
  #expect(BrowserHandoff.publishedURL(url, isPrivate: false) == url)
  #expect(BrowserHandoff.publishedURL(nil, isPrivate: false) == nil)
}

@Test func temporaryPagesAndFilesCannotReplaceAWebActivity() throws {
  for address in [
    "file:///tmp/private.html", "blob:https://example.org/id", "view-source:https://example.org/",
  ] {
    let activity = NSUserActivity(activityType: BrowserHandoff.activityType)
    let safe = try #require(URL(string: "https://example.org/"))
    #expect(BrowserHandoff.update(activity, for: safe, title: "Previous page"))
    let url = try #require(URL(string: address))
    #expect(BrowserHandoff.publishedURL(url, isPrivate: false) == nil)
    #expect(!BrowserHandoff.update(activity, for: url, title: "Sensitive title"))
    #expect(activity.webpageURL == nil && activity.title == nil)
    #expect(!activity.isEligibleForHandoff)
  }
}

@Test @MainActor func handoffWithdrawsOnHistoryFileAndLossOfFocus() async throws {
  let store = BrowserStore()
  let publisher = BrowserHandoff.Publisher { _ in }
  defer { publisher.stop() }
  let url = try #require(URL(string: "https://handoff.example/"))
  store.perform(.open(url))
  publisher.start(in: store)
  try #require(await eventually { publisher.activity?.webpageURL == url })
  let original = try #require(publisher.activity)
  store.showsHistoryPage = true
  try #require(await eventually { publisher.activity == nil })
  #expect(original.title == nil && original.webpageURL == nil && !original.isEligibleForHandoff)
  store.showsHistoryPage = false
  try #require(await eventually { publisher.activity?.webpageURL == url })
  store.perform(.open(URL(filePath: "/tmp/local.html")))
  try #require(await eventually { publisher.activity == nil })
  store.perform(.open(url))
  try #require(await eventually { publisher.activity?.webpageURL == url })
  let current = try #require(publisher.activity)
  publisher.stop()
  #expect(current.title == nil && current.webpageURL == nil && !current.isEligibleForHandoff)
  #expect(publisher.activity == nil)
}
