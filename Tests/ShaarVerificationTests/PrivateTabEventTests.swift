// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ChromiumBridgeVerification
import Foundation
import Testing

@Suite @MainActor
struct PrivateTabEventTests {
  private let probe = ARCPrivateTabEventProbe()

  private func send(
    _ kind: String = "opened", _ fields: [String: Any] = [:], tab: String? = nil,
    window: String? = nil, context: String? = nil, profile: String? = nil
  ) -> String {
    let tabID = tab ?? UUID().uuidString
    let payload: [String: Any] = [
      "kind": kind, "schemaVersion": 1, "url": "https://example.com/page",
      "openerTabID": probe.tabID, "foreground": true,
    ]
    probe.sendTabEvent(
      payload.merging(fields) { $1 }, tabID: tabID, windowID: window ?? probe.windowID,
      contextID: context ?? probe.contextID, profileID: profile ?? probe.profileID)
    return tabID
  }

  @Test func openedPageBelongsToItsPrivateWindow() throws {
    let tab = send()
    let opened = try #require(probe.openedTabs.first)
    #expect(opened["contextID"] as? String == probe.contextID)
    #expect(opened["windowID"] as? String == probe.windowID)
    #expect(opened["tabID"] as? String == tab)
    #expect(opened["url"] as? String == "https://example.com/page")
    #expect(opened["openerTabID"] as? String == probe.tabID)
    #expect(opened["foreground"] as? Bool == true)
    #expect(probe.claimedTabIDs == [tab])
    #expect(probe.regularEventCount == 0)

    _ = send(tab: tab)
    #expect(probe.openedTabs.count == 1)
  }

  @Test(
    arguments: [
      ("", "about:blank"), ("about:blank", "about:blank"), ("http://example.com/", nil),
      ("blob:https://example.com/3f0c", nil), ("blob:http://example.com/3f0c", nil),
    ] as [(String, String?)])
  func webAndBlankPagesOpen(address: String, delivered: String?) {
    _ = send("opened", ["url": address])
    #expect(probe.openedTabs.first?["url"] as? String == delivered ?? address)
  }

  @Test(arguments: [
    "file:///tmp/page.html", "data:text/html,page", "chrome://settings/", "javascript:void(0)",
    "devtools://devtools/bundled/inspector.html", "chrome-extension://abc/page.html",
    "blob:null/3f0c", "blob:file:///3f0c", "blob:about:blank", "https://user:word@example.com/",
  ])
  func otherAddressesAreLeftToTheEngineToClose(address: String) {
    _ = send("opened", ["url": address])
    #expect(probe.openedTabs.isEmpty)
    #expect(probe.claimedTabIDs.isEmpty)
  }

  @Test func onlyTheOwningOpenWindowReceivesThePage() {
    _ = send(window: UUID().uuidString)
    _ = send(context: UUID().uuidString)
    _ = send(profile: UUID().uuidString)
    _ = send(tab: "not-an-identifier")
    _ = send("opened", ["schemaVersion": 2])
    _ = send("opened", ["url": 1])
    probe.windowIsClosing = true
    _ = send()
    #expect(probe.openedTabs.isEmpty)
    #expect(probe.claimedTabIDs.isEmpty)
    #expect(probe.regularEventCount == 0)
  }

  @Test func openerFromAnotherWindowIsNotPassedOn() {
    _ = send("opened", ["openerTabID": UUID().uuidString, "foreground": false])
    #expect(probe.openedTabs.first?["openerTabID"] as? String == "")
    #expect(probe.openedTabs.first?["foreground"] as? Bool == false)
  }

  @Test func pageThatIsGoneIsNotShown() {
    probe.engineHasOpenedTab = false
    _ = send()
    #expect(probe.openedTabs.isEmpty)
  }

  @Test func pageTheWindowDoesNotShowCloses() async throws {
    probe.showsOpenedTabs = false
    let tab = send()
    #expect(probe.closedTabIDs.isEmpty)
    for _ in 0..<100 where probe.closedTabIDs.isEmpty {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(probe.closedTabIDs == [tab])
  }

  @Test func requestToShowATabStaysInItsPrivateWindow() {
    _ = send("activationRequested", tab: probe.tabID, window: UUID().uuidString)
    _ = send("activationRequested", tab: probe.tabID, context: UUID().uuidString)
    _ = send("activationRequested", tab: probe.tabID, profile: UUID().uuidString)
    _ = send("activationRequested", ["schemaVersion": 2], tab: probe.tabID)
    _ = send("activationRequested")
    #expect(probe.requestedTabIDs.isEmpty)
    _ = send("activationRequested", tab: probe.tabID)
    #expect(probe.requestedTabIDs == [probe.tabID])
    probe.windowIsClosing = true
    _ = send("activationRequested", tab: probe.tabID)
    #expect(probe.requestedTabIDs == [probe.tabID])
    #expect(probe.regularEventCount == 0)
  }

  /// Without this, macOS keeps the video behind another app's fullscreen window.
  @Test func floatingVideoOfAPrivateTabMayAppearOverFullscreenApps() {
    let video = FloatingVideo()
    probe.floatingVideo = video
    let opened: [String: Any] = [
      "kind": "pip_changed", "schemaVersion": 1, "state": "inPictureInPicture",
    ]
    probe.sendMediaEvent(opened, tabID: UUID().uuidString)
    probe.sendMediaEvent(opened.merging(["schemaVersion": 2]) { $1 }, tabID: probe.tabID)
    probe.sendMediaEvent(opened.merging(["state": "none"]) { $1 }, tabID: probe.tabID)
    #expect(!video.isIndependent)
    #expect(!video.collectionBehavior.contains(.fullScreenAuxiliary))

    probe.sendMediaEvent(opened, tabID: probe.tabID)
    #expect(video.isIndependent)
    #expect(video.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary]))

    probe.floatingVideo = nil
    probe.sendMediaEvent(opened, tabID: probe.tabID)
    #expect(probe.regularEventCount == 0)
  }
}

/// Has the switch of Chromium's windows and is never shown.
private final class FloatingVideo: NSWindow {
  private(set) var isIndependent = false

  init() {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 356, height: 200), styleMask: .borderless,
      backing: .buffered, defer: true)
    isReleasedWhenClosed = false
    level = .floating
    collectionBehavior = [.canJoinAllSpaces, .managed]
  }

  @objc func setActivationIndependence(_ independence: Bool) { isIndependent = independence }
}
