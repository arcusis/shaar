// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import CoreGraphics
import Foundation

/// A find query belongs to one selected document and is never saved in the session.
struct PageFindState: Identifiable {
  let id = UUID()
  let profileID: UUID
  let tabID: UUID
  var focusRequest = UUID()
  var requestID = UUID()
  var query = ""
  var matchCount: Int?
  var activeMatch = 0
  /// False when the page only says whether a match exists.
  var countsMatches = true
  var searching = false
  var unavailable = false
  var activeMatchRect: CGRect? = nil

  var canMove: Bool { !query.isEmpty && (matchCount ?? 0) > 0 && !searching && !unavailable }

  var status: String {
    if query.isEmpty { return "" }
    if unavailable { return PanelsL10n.string("Page unavailable") }
    guard let count = matchCount else { return PanelsL10n.string("Searching…") }
    if count == 0 { return PanelsL10n.string(searching ? "Searching…" : "No matches") }
    if !countsMatches { return PanelsL10n.string("Found") }
    if activeMatch > 0 {
      return PanelsL10n.format("%d of %d", .integer(activeMatch), .integer(count))
    }
    return PanelsL10n.plural("%d matches", count: count)
  }

  /// The address may change before or after a history commit. Only the engine
  /// can say whether the document was replaced.
  func matches(_ session: BrowserSession) -> Bool {
    session.selectedSpace.profileID == profileID
      && session.selectedPage?.tab.id == tabID
      && session.profileID(forTabID: tabID) == profileID
  }
}
