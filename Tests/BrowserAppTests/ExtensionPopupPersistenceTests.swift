// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct ExtensionPopupPersistenceTests {
  private static let extensionID = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

  private func makeFixture(isPrivate: Bool = false) throws -> (
    store: BrowserStore, engine: BrowserEngine, runtime: PopupTrackingRuntime,
    profileID: UUID, tabA: UUID, tabB: UUID
  ) {
    let store = isPrivate ? BrowserStore(privateSession: .fresh()) : BrowserStore()
    let urlA = try #require(URL(string: "https://alpha.example/login"))
    let urlB = try #require(URL(string: "https://beta.example/account"))
    store.perform(.open(urlA))
    let tabA = try #require(store.session.selectedSpace.selectedTab?.id)
    store.perform(.open(urlB))
    let tabB = try #require(store.session.selectedSpace.selectedTab?.id)
    store.session.selectTab(tabA, in: store.session.selectedSpaceID)
    let profileID = store.session.selectedSpace.profileID
    let runtime = PopupTrackingRuntime()
    let events = BrowserRuntimeEvents(runtime: runtime)
    let engine = try BrowserEngine(
      events: events, windowID: "popup-persistence-window",
      store: store,
      webKitTabs: WebKitTabs(isEnabled: true, data: WebKitProfileData(savedStores: { [] })))
    engine.liveTabs.insert(tabA)
    engine.liveTabs.insert(tabB)
    events.router.bindTab(tabA.uuidString, windowID: engine.windowID)
    events.router.bindTab(tabB.uuidString, windowID: engine.windowID)
    store.engine = engine
    return (store, engine, runtime, profileID, tabA, tabB)
  }

  private func openPopup(
    in engine: BrowserEngine, profileID: UUID, tabID: UUID, id: String = "popup-1"
  ) -> ExtensionPopupContext {
    let context = ExtensionPopupContext(
      id: id, profileID: profileID, tabID: tabID,
      extensionID: Self.extensionID, name: "Vault")
    engine.extensionPanel = .popup(context)
    return context
  }

  @Test func popupStaysOpenAndRebindsAcrossSameProfileTabSwitch() throws {
    let (store, engine, runtime, profileID, tabA, tabB) = try makeFixture()
    defer { engine.suspensionTask?.cancel() }
    let popup = openPopup(in: engine, profileID: profileID, tabID: tabA)

    store.session.selectTab(tabB, in: store.session.selectedSpaceID)
    engine.reconcile()

    #expect(runtime.closedPopupWindows.isEmpty)
    guard case .popup(let rebound) = engine.extensionPanel else {
      Issue.record("Expected extension popup to remain open across same-profile tab switch")
      return
    }
    #expect(rebound.id == popup.id)
    #expect(rebound.profileID == profileID)
    #expect(rebound.tabID == tabB)
    #expect(engine.visibleExtensionPopup == rebound)
    #expect(!engine.isExtensionPopupHidden)
  }

  @Test func popupStaysOpenAcrossSameProfileSpaceSwitch() throws {
    let (store, engine, runtime, profileID, tabA, _) = try makeFixture()
    defer { engine.suspensionTask?.cancel() }
    let firstSpaceID = store.session.selectedSpaceID
    let addedSecond = store.session.addSpace(
      name: "Work Same Profile", sharingProfile: profileID)
    let secondSpaceID = try #require(addedSecond)
    store.session.selectSpace(secondSpaceID)
    store.perform(.open(try #require(URL(string: "https://gamma.example"))))
    let tabInSecondSpace = try #require(store.session.selectedSpace.selectedTab?.id)
    engine.liveTabs.insert(tabInSecondSpace)
    store.session.selectSpace(firstSpaceID)
    store.session.selectTab(tabA, in: firstSpaceID)
    engine.reconcile()

    let popup = openPopup(in: engine, profileID: profileID, tabID: tabA)
    store.session.selectSpace(secondSpaceID)
    engine.reconcile()

    #expect(runtime.closedPopupWindows.isEmpty)
    guard case .popup(let rebound) = engine.extensionPanel else {
      Issue.record("Expected popup to stay open across Spaces sharing the same profile")
      return
    }
    #expect(rebound.id == popup.id)
    #expect(rebound.tabID == tabInSecondSpace)
  }

  @Test func chromeActionsClearListPopoverOnlyAndKeepPopupOpen() throws {
    let (store, engine, runtime, profileID, tabA, _) = try makeFixture()
    defer { engine.suspensionTask?.cancel() }

    // Control: .list popover is dismissed by dismissExtensionList() and chrome actions.
    engine.extensionPanel = .list(profileID: profileID, tabID: tabA)
    engine.dismissExtensionList()
    #expect(engine.extensionPanel == nil)

    engine.extensionPanel = .list(profileID: profileID, tabID: tabA)
    store.showPageFind()
    #expect(engine.extensionPanel == nil)

    // Popup stays open across Find, Reload, Library drawer, Library sheet, Downloads,
    // Recently Closed, History, and Tab actions.
    runtime.closedPopupWindows.removeAll()
    let popup = openPopup(in: engine, profileID: profileID, tabID: tabA)

    store.showPageFind()
    #expect(engine.extensionPanel == .popup(popup))
    store.dismissPageFind()

    _ = store.reloadCurrentPage()
    #expect(engine.extensionPanel == .popup(popup))

    _ = store.showLibraryDrawer(.downloads)
    #expect(engine.extensionPanel == .popup(popup))
    store.closeLibraryDrawer()

    store.showLibrary(.bookmarks)
    #expect(engine.extensionPanel == .popup(popup))
    store.sheet = nil

    store.showDownloads()
    #expect(engine.extensionPanel == .popup(popup))
    store.sheet = nil

    store.showRecentlyClosed()
    #expect(engine.extensionPanel == .popup(popup))
    store.sheet = nil

    store.showHistory()
    #expect(engine.extensionPanel == .popup(popup))
    store.showsHistoryPage = false

    _ = store.selectAdjacentTab(by: 1)
    engine.reconcile()
    if case .popup(let active) = engine.extensionPanel {
      #expect(active.id == popup.id)
    } else {
      Issue.record("Expected popup to remain open after adjacent tab switch")
    }
    #expect(runtime.closedPopupWindows.isEmpty)
  }

  @Test func webKitTabHidesPopupWithoutClosingAndDropsPromptsWhileHidden() throws {
    let (store, engine, runtime, profileID, tabA, tabB) = try makeFixture()
    defer { engine.suspensionTask?.cancel() }
    let popup = openPopup(in: engine, profileID: profileID, tabID: tabA)

    // Simulate tabB running in WebKit while belonging to the same profile.
    engine.liveTabs.remove(tabB)
    let webKitURL = try #require(URL(string: "https://webkit.example"))
    let opened = engine.webKitTabs.open(tabB, profileID: profileID, address: webKitURL)
    #expect(opened)

    store.session.selectTab(tabB, in: store.session.selectedSpaceID)
    engine.reconcile()

    // Popup stays alive (not closed), but is hidden on the WebKit tab.
    #expect(runtime.closedPopupWindows.isEmpty)
    #expect(engine.extensionPanel == .popup(popup))
    #expect(engine.visibleExtensionPopup == nil)
    #expect(engine.isExtensionPopupHidden)

    // While hidden, any extension permission/install prompt is dropped without showing.
    runtime.onInstallRequest?([
      "requestId": "req-hidden-1",
      "windowID": engine.windowID,
      "profileID": profileID.uuidString,
      "tabID": tabA.uuidString,
      "type": "permissions",
      "id": Self.extensionID,
      "name": "Vault",
      "version": "1.0.0",
      "sourceURL": "chrome-extension://\(Self.extensionID)/popup.html",
      "permissions": ["Read your data"],
      "permissionsComplete": true,
    ])
    #expect(store.installationRequests.isEmpty)
    #expect(runtime.droppedInstallIDs == ["req-hidden-1"])

    // Switching back to a Chromium tab of the same profile shows the popup again.
    store.session.selectTab(tabA, in: store.session.selectedSpaceID)
    engine.reconcile()
    #expect(engine.visibleExtensionPopup == popup)
    #expect(!engine.isExtensionPopupHidden)
  }

  @Test func hiddenPopupDoesNotDropSettingsUnpackedSplitViewOrEmptySpaceInstalls() throws {
    let (store, engine, runtime, profileID, tabA, tabB) = try makeFixture()
    defer { engine.suspensionTask?.cancel() }
    _ = openPopup(in: engine, profileID: profileID, tabID: tabA)

    // Hide the popup by selecting a WebKit tab in the same profile.
    engine.liveTabs.remove(tabB)
    let webKitURL = try #require(URL(string: "https://webkit.example"))
    #expect(engine.webKitTabs.open(tabB, profileID: profileID, address: webKitURL))
    store.session.selectTab(tabB, in: store.session.selectedSpaceID)
    engine.reconcile()
    #expect(engine.isExtensionPopupHidden)

    let otherExtension = try #require(
      BrowserExtension(
        id: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", name: "Other", version: "1.0.0"))
    let sameExtension = try #require(
      BrowserExtension(id: Self.extensionID, name: "Vault", version: "1.0.0"))

    // (a) Installing from Settings (Web Store / re-enable of another extension) is NOT dropped.
    let settingsURL = try #require(
      URL(string: "chrome-extension://\(otherExtension.id)/options.html"))
    let settingsInstall = try #require(
      ExtensionInstallRequest(
        id: "req-settings", profileID: profileID, tabID: tabB,
        sourceURL: settingsURL,
        browserExtension: otherExtension, kind: .reenable, permissions: []))
    #expect(!engine.isRequestFromHiddenExtensionPopup(settingsInstall))

    // (b) Local / Load Unpacked install is NOT dropped as a hidden popup request.
    let unpackedURL = try #require(URL(string: "http://127.0.0.1:43129/unpacked"))
    let unpackedInstall = try #require(
      ExtensionInstallRequest(
        id: "req-unpacked", profileID: profileID, tabID: tabB,
        sourceURL: unpackedURL,
        browserExtension: otherExtension, kind: .install, permissions: []))
    #expect(!engine.isRequestFromHiddenExtensionPopup(unpackedInstall))

    // (c) Chrome Web Store beside a WebKit page in split view is NOT dropped.
    let storeURL = try #require(
      URL(
        string:
          "https://chromewebstore.google.com/detail/example/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"))
    let storeInstall = try #require(
      ExtensionInstallRequest(
        id: "req-cws-split", profileID: profileID, tabID: tabB,
        sourceURL: storeURL,
        browserExtension: otherExtension, kind: .install, permissions: []))
    #expect(!engine.isRequestFromHiddenExtensionPopup(storeInstall))

    // Delivering a Web Store install while the popup is hidden is NOT dropped by the hidden gate.
    // Match tabB's session URL so BrowserStore.consentRejection accepts the tab/URL binding.
    let liveSourceURL = try #require(store.session.selectedPage?.tab.url)
    runtime.onInstallRequest?([
      "requestId": "req-cws-live",
      "windowID": engine.windowID,
      "profileID": profileID.uuidString,
      "tabID": tabB.uuidString,
      "type": "install",
      "id": otherExtension.id,
      "name": otherExtension.name,
      "version": otherExtension.version,
      "sourceURL": liveSourceURL.absoluteString,
      "permissions": ["Read your data"],
      "permissionsComplete": true,
    ])
    #expect(!runtime.droppedInstallIDs.contains("req-cws-live"))
    #expect(store.installationRequests.contains { $0.id == "req-cws-live" })

    // Control: request from the hidden popup's own chrome-extension:// origin IS dropped.
    _ = openPopup(in: engine, profileID: profileID, tabID: tabA)
    let popupURL = try #require(URL(string: "chrome-extension://\(Self.extensionID)/popup.html"))
    let hiddenPopupPrompt = try #require(
      ExtensionInstallRequest(
        id: "req-hidden-self", profileID: profileID, tabID: tabA,
        sourceURL: popupURL,
        browserExtension: sameExtension, kind: .permissions, permissions: []))
    #expect(engine.isRequestFromHiddenExtensionPopup(hiddenPopupPrompt))

    // (d) No page selected (empty Space) still allows non-popup installs.
    let addedEmpty = store.session.addSpace(name: "Empty Same Profile", sharingProfile: profileID)
    let emptySpaceID = try #require(addedEmpty)
    store.session.selectSpace(emptySpaceID)
    engine.reconcile()
    #expect(store.session.selectedPage == nil)
    #expect(!engine.isRequestFromHiddenExtensionPopup(settingsInstall))
    #expect(!engine.isRequestFromHiddenExtensionPopup(unpackedInstall))
  }

  @Test func extensionDrawerLayoutAcrossWidthsWithAndWithoutSidebarAndLibrary() throws {
    let sidebar = BrowserChromeLayout.sidebarWidth  // 200
    let minDrawer = BrowserChromeLayout.extensionDrawerMinWidth  // 340
    let minPage = BrowserChromeLayout.extensionDrawerMinPageWidth  // 320

    // Without sidebar (leadingWidth = 0): extension is ALWAYS visible.
    #expect(
      BrowserChromeLayout.extensionDrawerWidth(windowWidth: 560, leadingWidth: 0) == minDrawer)
    #expect(BrowserChromeLayout.extensionDrawerWidth(windowWidth: 780, leadingWidth: 0) == 380)
    #expect(BrowserChromeLayout.extensionDrawerWidth(windowWidth: 855, leadingWidth: 0) == 380)
    #expect(BrowserChromeLayout.extensionDrawerWidth(windowWidth: 1048, leadingWidth: 0) == 380)
    #expect(BrowserChromeLayout.extensionDrawerWidth(windowWidth: 1280, leadingWidth: 0) == 380)

    // With sidebar (leadingWidth = 200): extension is ALWAYS visible, incl. half-screen 855pt.
    #expect(
      BrowserChromeLayout.extensionDrawerWidth(windowWidth: 560, leadingWidth: sidebar) == minDrawer
    )
    #expect(
      BrowserChromeLayout.extensionDrawerWidth(windowWidth: 780, leadingWidth: sidebar) == minDrawer
    )
    #expect(
      BrowserChromeLayout.extensionDrawerWidth(windowWidth: 855, leadingWidth: sidebar) == minDrawer
    )
    #expect(
      BrowserChromeLayout.extensionDrawerWidth(windowWidth: 1048, leadingWidth: sidebar) == 380)
    #expect(
      BrowserChromeLayout.extensionDrawerWidth(windowWidth: 1280, leadingWidth: sidebar) == 380)
    // Narrower than sidebar + 340pt: takes all remaining width without going negative.
    #expect(
      BrowserChromeLayout.extensionDrawerWidth(windowWidth: 500, leadingWidth: sidebar) == 300)

    // With Library drawer open: hides (0) when no room for all three, returns when Library closes.
    for narrowWidth: CGFloat in [560, 780, 855] {
      let library = BrowserChromeLayout.libraryWidth(windowWidth: narrowWidth, spaces: false)
      #expect(
        BrowserChromeLayout.extensionDrawerWidth(
          windowWidth: narrowWidth, leadingWidth: library, libraryIsOpen: true) == 0)
      // Once Library closes (back to sidebar), extension immediately reappears at 340pt.
      #expect(
        BrowserChromeLayout.extensionDrawerWidth(
          windowWidth: narrowWidth, leadingWidth: sidebar, libraryIsOpen: false) == minDrawer)
    }

    // At 1048pt and 1280pt, Library + page (>= 320) + extension (>= 340) all fit side-by-side.
    let libraryAt1048 = BrowserChromeLayout.libraryWidth(windowWidth: 1048, spaces: false)
    let drawerAt1048 = BrowserChromeLayout.extensionDrawerWidth(
      windowWidth: 1048, leadingWidth: libraryAt1048, libraryIsOpen: true)
    #expect(drawerAt1048 == minDrawer)
    #expect(1048 - libraryAt1048 - drawerAt1048 >= minPage)

    let libraryAt1280 = BrowserChromeLayout.libraryWidth(windowWidth: 1280, spaces: false)
    let drawerAt1280 = BrowserChromeLayout.extensionDrawerWidth(
      windowWidth: 1280, leadingWidth: libraryAt1280, libraryIsOpen: true)
    #expect(drawerAt1280 == 380)
    #expect(1280 - libraryAt1280 - drawerAt1280 >= minPage)

    // Spaces overview leaves only the page sliver -> extension hides while Spaces is open.
    let spaces = BrowserChromeLayout.libraryWidth(windowWidth: 1280, spaces: true)
    #expect(
      BrowserChromeLayout.extensionDrawerWidth(
        windowWidth: 1280, leadingWidth: spaces, libraryIsOpen: true) == 0)

    // Opening an extension popup closes an open Library drawer so the extension is visible.
    let (store, engine, runtime, profileID, tabA, _) = try makeFixture()
    defer { engine.suspensionTask?.cancel() }
    #expect(store.showLibraryDrawer(.downloads))
    #expect(store.libraryDrawerSection == .downloads)
    runtime.onExtensionPopup?([
      "id": "popup-closes-library",
      "windowID": engine.windowID,
      "profileID": profileID.uuidString,
      "tabID": tabA.uuidString,
      "extensionID": Self.extensionID,
    ])
    #expect(store.libraryDrawerSection == nil)
    if case .popup(let opened) = engine.extensionPanel {
      #expect(opened.id == "popup-closes-library")
    } else {
      Issue.record("Expected extension popup to open and close Library drawer")
    }
  }

  @Test func popupClosesOnDifferentProfileSpacePrivateWindowAndExplicitClose() throws {
    let (store, engine, runtime, profileID, tabA, _) = try makeFixture()
    defer { engine.suspensionTask?.cancel() }

    // Switching to a Space of a different profile closes the popup.
    let firstSpaceID = store.session.selectedSpaceID
    let addedOther = store.session.addSpace(name: "Other Profile")
    let otherSpaceID = try #require(addedOther)
    _ = openPopup(in: engine, profileID: profileID, tabID: tabA)
    store.session.selectSpace(otherSpaceID)
    engine.reconcile()
    #expect(engine.extensionPanel == nil)
    #expect(runtime.closedPopupWindows == [engine.windowID])

    // Explicit close (close button / extension window.close()) closes the popup.
    store.session.selectSpace(firstSpaceID)
    store.session.selectTab(tabA, in: firstSpaceID)
    engine.reconcile()
    runtime.closedPopupWindows.removeAll()
    _ = openPopup(in: engine, profileID: profileID, tabID: tabA, id: "popup-2")
    engine.extensionPanel = nil
    #expect(runtime.closedPopupWindows == [engine.windowID])

    // Opening another extension closes the previous popup.
    runtime.closedPopupWindows.removeAll()
    _ = openPopup(in: engine, profileID: profileID, tabID: tabA, id: "popup-3")
    engine.executeExtension("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
    #expect(engine.extensionPanel == nil)
    #expect(runtime.closedPopupWindows == [engine.windowID])

    // Private window never shows a popup and closes it on reconcile.
    let (privateStore, privateEngine, privateRuntime, privateProfile, privateTabA, privateTabB) =
      try makeFixture(isPrivate: true)
    defer { privateEngine.suspensionTask?.cancel() }
    _ = openPopup(in: privateEngine, profileID: privateProfile, tabID: privateTabA)
    #expect(privateEngine.visibleExtensionPopup == nil)
    privateStore.session.selectTab(privateTabB, in: privateStore.session.selectedSpaceID)
    privateEngine.reconcile()
    #expect(privateEngine.extensionPanel == nil)
    #expect(privateRuntime.closedPopupWindows == [privateEngine.windowID])
  }
}

private final class PopupTrackingRuntime: ARCChromiumRuntime, @unchecked Sendable {
  var closedPopupWindows: [String] = []
  var droppedInstallIDs: [String] = []

  override func isWindowOpenID(_ windowID: String) -> Bool { true }

  override func windowID(forTabID tabID: String) -> String? { "popup-persistence-window" }

  override func closeExtensionPopup(forWindowID windowID: String) {
    closedPopupWindows.append(windowID)
  }

  override func executeExtensionID(_ extensionID: String, tabID: String) throws {}

  override func stopFinding(inTabID tabID: String) {}

  override func refreshDownloads(forProfileID profileID: String) {}

  override func resolveInstallRequestID(_ requestID: String, accepted: Bool) {
    if !accepted { droppedInstallIDs.append(requestID) }
  }

  override func bookmarks(
    forProfileID profileID: String,
    completion: @escaping @MainActor ([AnyHashable: Any]?, (any Error)?) -> Void
  ) {
    MainActor.assumeIsolated { completion(nil, nil) }
  }

  override func history(
    forProfileID profileID: String, limit: Int,
    completion: @escaping @MainActor ([[AnyHashable: Any]]?, (any Error)?) -> Void
  ) {
    MainActor.assumeIsolated { completion([], nil) }
  }
}
