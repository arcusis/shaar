// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ChromiumBridge

/// An engine that knows which tab belongs to which window and profile, and answers the rest with
/// nothing. A test overrides what it watches.
@MainActor
class PageRuntimeStandIn: ARCChromiumRuntime {
  var tabOwners: [String: (windowID: String, profileID: String)] = [:]

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    completion(nil)
  }

  override func bookmarks(
    forProfileID profileID: String,
    completion: @escaping @MainActor ([AnyHashable: Any]?, Error?) -> Void
  ) {
    completion(nil, nil)
  }

  override func history(
    forProfileID profileID: String, limit: Int,
    completion: @escaping @MainActor ([[AnyHashable: Any]]?, Error?) -> Void
  ) {
    completion([], nil)
  }

  override func refreshDownloads(forProfileID profileID: String) {}
  override func activateProfileID(_ profileID: String, windowID: String) {}
  override func activateTabID(_ tabID: String) {}
  override func window(forID windowID: String) -> NSWindow? { nil }
  override func view(forTabID tabID: String) -> NSView? { nil }
  override func windowID(forTabID tabID: String) -> String? { tabOwners[tabID]?.windowID }
  override func profileID(forTabID tabID: String) -> String? { tabOwners[tabID]?.profileID }
  override func extensions(forProfileID profileID: String) -> [[String: Any]] { [] }
  override func favicon(
    forTabID tabID: String, profileID: String, windowID: String
  ) -> NSImage? {
    nil
  }
  override func placeTabIDs(
    _ tabIDs: [String], pinnedIDs: [String], profileID: String, windowID: String
  ) -> Bool {
    true
  }
  override func endDeveloperSession(forTabID tabID: String, profileID: String, windowID: String) {}
  override func isWindowOpenID(_ windowID: String) -> Bool { false }
}
