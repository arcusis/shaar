// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

enum JavaScriptDialogKind: String, Equatable {
  case alert, confirm, prompt, beforeUnload
}

struct JavaScriptDialogRequest: Identifiable, Equatable {
  let id: String
  let profileID: UUID
  let tabID: UUID
  /// Nil for a page that is no website, such as a local file. Only its question whether to leave is
  /// shown.
  let pageURL: URL?
  let origin: String
  let message: String
  let defaultPrompt: String
  let kind: JavaScriptDialogKind
  /// A beforeunload prompt that arrived while Sparkle's Install and Relaunch quits the app. Shaar
  /// asks whether to install the update and quit anyway, instead of the page's own question.
  var isUpdateRelaunch = false

  init?(payload: [String: Any]) {
    guard let id = payload["id"] as? String, !id.isEmpty, id.utf8.count <= 64,
      let profileID = (payload["profileID"] as? String).flatMap(UUID.init(uuidString:)),
      let tabID = (payload["tabID"] as? String).flatMap(UUID.init(uuidString:)),
      let kind = Self.kind(of: payload),
      let page = payload["pageURL"] as? String,
      let origin = payload["origin"] as? String, origin.utf8.count <= 2048,
      let message = payload["message"] as? String, message.utf8.count <= 4096,
      let defaultPrompt = payload["defaultPrompt"] as? String,
      defaultPrompt.utf8.count <= 4096
    else { return nil }
    let pageURL = page.utf8.count <= 4096 ? URL(string: page) : nil
    let isWebsite = pageURL.map(NavigationInput.isWebURL) == true
    guard isWebsite || kind == .beforeUnload else { return nil }
    self.id = id
    self.profileID = profileID
    self.tabID = tabID
    self.pageURL = isWebsite ? pageURL : nil
    self.origin = origin
    self.message = message
    self.defaultPrompt = defaultPrompt
    self.kind = kind
  }

  /// A page that stays although nobody saw its question could not be closed, and Shaar not quit. So
  /// it gets Leave, and every other dialog a no.
  static func answerWhenUnseen(_ payload: [String: Any]) -> Bool {
    kind(of: payload) == .beforeUnload
  }

  private static func kind(of payload: [String: Any]) -> JavaScriptDialogKind? {
    (payload["dialogType"] as? String).flatMap(JavaScriptDialogKind.init(rawValue:))
  }

  var sheetID: String { "javascript-dialog-\(id)" }

  func matches(_ session: BrowserSession) -> Bool {
    guard session.profileID(forTabID: tabID) == profileID,
      let page = session.page(forTabID: tabID)
    else { return false }
    // Chromium can change the selected tab while closing the page that owns a
    // beforeunload request, and a quit asks every page, also in other spaces.
    // Keep that request bound to its live owning page.
    if kind == .beforeUnload { return true }
    guard session.selectedSpace.profileID == profileID,
      session.selectedPage?.tab.id == tabID
    else { return false }
    return page.tab.url == pageURL
  }
}
