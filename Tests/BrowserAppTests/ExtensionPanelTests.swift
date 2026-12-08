// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite
struct ExtensionPanelTests {
  @Test func listRouteIdentityIncludesProfileAndOptionalTab() {
    let profileID = UUID()
    let tabID = UUID()
    let list = ExtensionPanelRoute.list(profileID: profileID, tabID: nil)
    let sameList = ExtensionPanelRoute.list(profileID: profileID, tabID: nil)
    let tabList = ExtensionPanelRoute.list(profileID: profileID, tabID: tabID)
    let otherProfile = ExtensionPanelRoute.list(profileID: UUID(), tabID: nil)

    #expect(tabList.id == "list-\(profileID)-\(tabID.uuidString)")
    #expect(list.id == sameList.id)
    #expect(list.id != tabList.id)
    #expect(list.id != otherProfile.id)
    #expect(tabList.id.contains(tabID.uuidString))
  }

  @Test func listRouteWithoutTabHasStableEmptyIdentity() {
    let profileID = UUID()

    #expect(
      ExtensionPanelRoute.list(profileID: profileID, tabID: nil).id == "list-\(profileID)-empty")
  }

  @Test func popupRouteUsesPopupIdentity() {
    let popupID = "extension-popup-42"
    let context = ExtensionPopupContext(
      id: popupID, profileID: UUID(), tabID: UUID(),
      extensionID: "example.extension", name: "Example")

    #expect(ExtensionPanelRoute.popup(context).id == popupID)
  }

  @Test @MainActor func extensionPopupContainerSyncsFrameAndAcceptsFirstMouse() {
    let container = ExtensionPopupContainerView(frame: NSRect(x: 0, y: 0, width: 380, height: 556))
    #expect(container.acceptsFirstMouse(for: nil))
    let page = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    page.isHidden = true
    container.attach(page)
    container.layout()
    #expect(page.superview === container)
    #expect(!page.isHidden)
    #expect(page.frame == container.bounds)
    page.frame = NSRect(x: 0, y: 0, width: 200, height: 200)
    container.layout()
    #expect(page.frame == container.bounds)
    container.attach(nil)
    #expect(page.superview == nil)
  }
}
