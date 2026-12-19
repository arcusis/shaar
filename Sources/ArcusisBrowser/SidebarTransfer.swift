// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// Local identity-only payloads; another app or browser launch cannot move these tabs.
enum SidebarTransfer: Codable, Transferable, Equatable {
  case tab(sessionID: UUID, sourceSpaceID: UUID, tabID: UUID)
  case split(sessionID: UUID, sourceSpaceID: UUID, splitID: UUID)
  case favorite(ProfileFavoriteDrag)
  case url(URL)
  case space(sessionID: UUID, spaceID: UUID)
  case folder(sessionID: UUID, sourceSpaceID: UUID, folderID: UUID)

  static let contentType = UTType(
    exportedAs: "com.arcusis.browser.sidebar-item", conformingTo: .data)

  static var transferRepresentation: some TransferRepresentation {
    CodableRepresentation(contentType: contentType)
      .visibility(.ownProcess)
    ProxyRepresentation(importing: { (url: URL) in SidebarTransfer.url(url) })
  }
}
