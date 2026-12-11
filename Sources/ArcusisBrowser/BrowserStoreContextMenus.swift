// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Foundation

extension BrowserStore {
  static func canCopyURL(_ url: URL?) -> Bool {
    guard let url else { return false }
    return url.scheme?.lowercased() != "about"
  }

  @discardableResult
  func copyURL(_ url: URL, to pasteboard: NSPasteboard = .general) -> Bool {
    guard Self.canCopyURL(url) else { return false }
    pasteboard.clearContents()
    let copied = pasteboard.setString(CleanLink.clean(url).absoluteString, forType: .string)
    guard copied else { return false }
    showToast(ShellL10n.string("Copied URL"))
    return true
  }

  @discardableResult
  func copyTabURL(_ id: UUID, in spaceID: UUID, to pasteboard: NSPasteboard = .general) -> Bool {
    guard let space = session.spaces.first(where: { $0.id == spaceID }),
      let tab = space.tabs.first(where: { $0.id == id })
    else { return false }
    return copyURL(tab.url, to: pasteboard)
  }
}
