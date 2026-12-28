// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation

/// The engine asks the app to open an address for one of its tabs: a developer tools page as a tab
/// beside it, or a link in a new private window.
struct DevToolsOpenURLRequest {
  let windowID: String
  let tabID: UUID
  let profileID: UUID
  let contextID: String?
  let url: URL
  let opensPrivateWindow: Bool

  init?(_ payload: [String: Any]) {
    guard payload["schemaVersion"] as? Int == 1,
      payload["kind"] as? String == "openURLRequested",
      let disposition = payload["disposition"] as? String,
      ["newForegroundTab", "newPrivateWindow"].contains(disposition),
      let windowID = payload["sourceWindowID"] as? String,
      UUID(uuidString: windowID) != nil,
      let tab = payload["sourceTabID"] as? String, let tabID = UUID(uuidString: tab),
      let profile = payload["profileID"] as? String, let profileID = UUID(uuidString: profile),
      let address = payload["url"] as? String, address.utf8.count <= 8192,
      let url = URL(string: address),
      NavigationInput.isWebURL(url) || NavigationInput.isDevToolsFrontendURL(url)
    else { return nil }
    let contextID = payload["contextID"] as? String
    if let contextID, UUID(uuidString: contextID) == nil { return nil }
    let opensPrivateWindow = disposition == "newPrivateWindow"
    if opensPrivateWindow, contextID != nil || !NavigationInput.isWebURL(url) { return nil }
    self.windowID = windowID
    self.tabID = tabID
    self.profileID = profileID
    self.contextID = contextID
    self.url = url
    self.opensPrivateWindow = opensPrivateWindow
  }
}

extension BrowserEngine {
  @discardableResult
  func openChromiumDeveloperTools(for target: SiteControlTarget) -> Bool {
    guard siteControlTarget == target else { return false }
    return openChromiumDeveloperTools(for: target.tabID)
  }

  @discardableResult
  func openChromiumDeveloperTools(for tabID: UUID) -> Bool {
    guard !isClosed, liveTabs.contains(tabID),
      runtime.windowID(forTabID: tabID.uuidString) == windowID
    else { return false }
    guard runtime.showDevTools(forTabID: tabID.uuidString) else { return false }
    developerModels[tabID]?.developerToolsOpening()
    return true
  }

  func toggleChromiumDeveloperTools() {
    guard let target = siteControlTarget else { return }
    let identity = target.tabID.uuidString
    runtime.toggleDevTools(forTabID: identity) { [weak self] error in
      if error != nil {
        self?.reportNotice(ShellL10n.string("Could not open developer tools. Try again."))
      }
      self?.developerModels[target.tabID]?.update(target: target)
    }
  }

  func togglePublicDeveloperTools() {
    toggleChromiumDeveloperTools()
  }
}
