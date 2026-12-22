// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

/// One page that WebKit showed, for the profile's history.
struct WebKitVisit: Equatable {
  let address: URL
  let time: Date
  var title = ""

  /// The form that the engine's history import reads.
  var historyRow: [String: Any] {
    [
      "u": address.absoluteString, "t": title,
      "v": [(time.timeIntervalSince1970 * 1000).rounded()],
    ]
  }
}

/// Decides which documents of one WebKit page are visits. A visit waits a moment for its title:
/// WebKit reports it just after the page has loaded, and a script may have changed it by then.
struct WebKitVisitLog {
  private var address: URL?
  private var waiting: WebKitVisit?
  private var hasSettled = false

  /// A new document shows. A reload, and going on after a failed load, show the same address and
  /// are no visits. Returns the visit before this one if it is still waiting.
  mutating func arrived(at address: URL, time: Date = .now) -> WebKitVisit? {
    guard address != self.address else { return nil }
    self.address = address
    let earlier = takeWaiting()
    hasSettled = false
    if NavigationInput.isWebURL(address) { waiting = WebKitVisit(address: address, time: time) }
    return earlier
  }

  mutating func titleChanged(_ title: String) {
    if !title.isEmpty { waiting?.title = title }
  }

  /// The page has loaded. Returns the time of its visit once, so that it can be saved a moment
  /// later. A move inside the page is no visit, and reloading there is none either.
  mutating func settled(at address: URL) -> Date? {
    self.address = address
    guard !hasSettled else { return nil }
    hasSettled = true
    return waiting?.time
  }

  /// Returns the visit that still waits, or only the one of this time.
  mutating func takeWaiting(from time: Date? = nil) -> WebKitVisit? {
    guard time == nil || waiting?.time == time else { return nil }
    defer { waiting = nil }
    return waiting
  }
}
