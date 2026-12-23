// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

/// Transient state for a failed document. Its saved tab and profile survive native document loss.
struct RendererFailure: Identifiable, Equatable {
  let id = UUID()
  let profileID: UUID
  let tabID: UUID
  let pageURL: URL
  let status: String
  let exitCode: Int
  var reloading = false
  var loadingStarted = false

  private var neverLoaded: Bool { status == WebKitPageFailure.loadFailed.rawValue }

  var title: String {
    neverLoaded
      ? PanelsL10n.string("This page could not be opened")
      : PanelsL10n.string("This page stopped working")
  }

  var message: String {
    if neverLoaded {
      return PanelsL10n.string("Check the address and your internet connection, then try again.")
    }
    if status == "oom" || status == "evicted" {
      return PanelsL10n.string("This page ran out of memory. Reload it, or switch to another tab.")
    }
    return PanelsL10n.string("Reload this page, or switch to another tab to continue.")
  }

  func belongs(to session: BrowserSession) -> Bool {
    session.profileID(forTabID: tabID) == profileID
      && session.page(forTabID: tabID) != nil
  }
}
