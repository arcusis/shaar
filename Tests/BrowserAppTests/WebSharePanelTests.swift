// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct WebSharePanelTests {
  private func openedStore() -> BrowserStore {
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://example.test/article")!))
    return store
  }

  private func makeRequest(
    _ store: BrowserStore, title: String = "Article Title",
    text: String = "Worth reading",
    url: String? = "https://example.test/article?utm_source=newsletter&id=42"
  ) throws -> WebShareRequest {
    let tab = try #require(store.session.selectedSpace.selectedTab)
    var payload: [String: Any] = [
      "id": UUID().uuidString,
      "profileID": store.session.selectedSpace.profileID.uuidString,
      "tabID": tab.id.uuidString,
      "pageURL": tab.url.absoluteString,
      "origin": "https://example.test",
      "frameID": "frame-share-1",
      "userActivated": true,
      "title": title,
      "text": text,
    ]
    if let url { payload["url"] = url }
    let share = try #require(WebShareRequest(payload: payload))
    store.rememberPermissionFrame(
      share.tabID, frameID: share.frameID, origin: share.requestingOrigin)
    return share
  }

  @Test func webShareModelCleansTrackingURLAndBuildsShareItems() throws {
    let store = openedStore()
    let request = try makeRequest(store)
    let model = SharePanelModel(webShare: request, favicon: nil)

    #expect(model.hasSharedURL)
    #expect(model.wasCleaned)
    #expect(model.cleanedURL.absoluteString == "https://example.test/article?id=42")
    #expect(model.displayURL == "example.test/article?id=42")
    #expect(model.title == "Article Title")
    #expect(model.previewText == "Worth reading")
    #expect(model.copyActionTitle == "Copy Link")
    #expect(model.copyShortcut == nil)
    #expect(model.showsCloseButton)
    #expect((model.sharingItems[0] as? URL)?.absoluteString == "https://example.test/article?id=42")
    #expect(model.sharingItems[1] as? String == "Article Title")
    #expect(model.sharingItems[2] as? String == "Worth reading")
  }

  @Test func textOnlyWebShareModelUsesOriginAndCopyAction() throws {
    let store = openedStore()
    let request = try makeRequest(store, title: "Note", text: "Hello from web share", url: nil)
    let model = SharePanelModel(webShare: request, favicon: nil)

    #expect(!model.hasSharedURL)
    #expect(!model.wasCleaned)
    #expect(model.displayURL == "example.test")
    #expect(model.copyActionTitle == "Copy")
    #expect(model.copyText == "Hello from web share")
    #expect(model.sharingItems.count == 2)
    #expect(model.sharingItems[0] as? String == "Note")
    #expect(model.sharingItems[1] as? String == "Hello from web share")
  }

  @Test func webShareSheetUsesSharePanelAndResolvesCopyAndClose() throws {
    let store = openedStore()
    let request = try makeRequest(store)
    var outcomes: [WebShareOutcome] = []
    store.onWebShareDecision = { _, outcome in outcomes.append(outcome) }
    #expect(store.requestWebShare(request))

    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }

    let page = UnseenPage(
      WebShareSheet(request: request, store: store, pasteboard: pasteboard),
      size: NSSize(width: SharePanel.width, height: 360))
    defer { page.close() }

    #expect(page.element("share-panel") != nil)
    let copyButton = try #require(page.element("share-panel-copy-link"))
    #expect(copyButton.text.contains(ShellL10n.string("Clean")))
    page.press(copyButton)

    #expect(pasteboard.string(forType: .string) == "https://example.test/article?id=42")
    #expect(outcomes == [.shared])
    #expect(store.sheet == nil)

    let cancelRequest = try makeRequest(store)
    #expect(store.requestWebShare(cancelRequest))
    let cancelPage = UnseenPage(
      WebShareSheet(request: cancelRequest, store: store, pasteboard: pasteboard),
      size: NSSize(width: SharePanel.width, height: 360))
    defer { cancelPage.close() }

    let closeButton = try #require(cancelPage.element("share-panel-close"))
    cancelPage.press(closeButton)

    #expect(outcomes == [.shared, .cancelled])
    #expect(store.sheet == nil)
  }

  @Test func webShareQuickTargetTracksServiceCompletionAndCancellation() throws {
    let store = openedStore()
    var outcomes: [WebShareOutcome] = []
    store.onWebShareDecision = { _, outcome in outcomes.append(outcome) }

    // 1. Service succeeds -> .shared and cleans up anchor
    let okRequest = try makeRequest(store)
    #expect(store.requestWebShare(okRequest))
    let okModel = SharePanelModel(webShare: okRequest, favicon: nil)
    let okAnchor = WebShareAnchor()
    let service = NSSharingService(
      title: "Mail", image: NSImage(size: NSSize(width: 16, height: 16)),
      alternateImage: nil, handler: {})
    WebShareSheet.performTarget(
      .mail, request: okRequest, model: okModel, store: store, anchor: okAnchor,
      resolver: { _, _ in service })
    #expect(outcomes == [.shared])
    #expect(okAnchor.serviceRunner == nil)
    #expect(!okAnchor.presentationGate.isActive)

    // 2. Service delegate failure, cloud completion, and anchor cancellation
    var runnerResults: [Bool] = []
    let failRunner = WebShareServiceRunner(service: service, subject: "Subj")
    failRunner.outcome.onFinish = { runnerResults.append($0) }
    failRunner.sharingService(
      service, didFailToShareItems: okModel.sharingItems,
      error: NSError(domain: "WebSharePanelTests", code: 1))
    #expect(runnerResults == [false])

    let cloudOK = WebShareServiceRunner(service: service)
    cloudOK.outcome.onFinish = { runnerResults.append($0) }
    cloudOK.sharingService(service, didCompleteForItems: okModel.sharingItems, error: nil)
    #expect(runnerResults == [false, true])

    let cancelAnchor = WebShareAnchor()
    let pendingRunner = WebShareServiceRunner(service: service)
    pendingRunner.outcome.onFinish = { runnerResults.append($0) }
    cancelAnchor.serviceRunner = pendingRunner
    #expect(cancelAnchor.presentationGate.begin())
    cancelAnchor.cancel()
    #expect(runnerResults == [false, true, false])
    #expect(cancelAnchor.serviceRunner == nil)
    #expect(!cancelAnchor.presentationGate.isActive)

    // 3. Unavailable service -> .cancelled immediately
    let missingRequest = try makeRequest(store)
    #expect(store.requestWebShare(missingRequest))
    let missingModel = SharePanelModel(webShare: missingRequest, favicon: nil)
    WebShareSheet.performTarget(
      .mail, request: missingRequest, model: missingModel, store: store, anchor: WebShareAnchor(),
      resolver: { _, _ in nil })
    #expect(outcomes == [.shared, .cancelled])
  }

  @Test func requestingOriginRemainsVisibleWhenSharedURLIsAnotherSite() throws {
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://a.example/share-page")!))
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let payload: [String: Any] = [
      "id": UUID().uuidString,
      "profileID": store.session.selectedSpace.profileID.uuidString,
      "tabID": tab.id.uuidString,
      "pageURL": tab.url.absoluteString,
      "origin": "https://a.example",
      "frameID": "frame-spoof-check",
      "userActivated": true,
      "title": "Totally B",
      "text": "Check this out",
      "url": "https://b.example/article",
    ]
    let share = try #require(WebShareRequest(payload: payload))
    store.rememberPermissionFrame(
      share.tabID, frameID: share.frameID, origin: share.requestingOrigin)
    #expect(store.requestWebShare(share))

    let page = UnseenPage(
      WebShareSheet(request: share, store: store),
      size: NSSize(width: SharePanel.width, height: 380))
    defer { page.close() }

    let origin = try #require(page.element("share-panel-origin"))
    #expect(origin.text.contains("https://a.example"))
    let url = try #require(page.element("share-panel-url"))
    #expect(url.text.contains("b.example/article"))
  }

  @Test func pressingReturnDoesNotShareOrDismissWebShareSheet() throws {
    let store = openedStore()
    let request = try makeRequest(store)
    var outcomes: [WebShareOutcome] = []
    store.onWebShareDecision = { _, outcome in outcomes.append(outcome) }
    #expect(store.requestWebShare(request))

    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }

    let page = UnseenPage(
      WebShareSheet(request: request, store: store, pasteboard: pasteboard),
      size: NSSize(width: SharePanel.width, height: 380))
    defer { page.close() }

    let returnEvent = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: page.host.window?.windowNumber ?? 0, context: nil,
        characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    #expect(!page.host.performKeyEquivalent(with: returnEvent))
    page.host.keyDown(with: returnEvent)
    page.settle()

    #expect(outcomes.isEmpty)
    #expect(store.sheet?.id == request.sheetID)
    #expect(pasteboard.string(forType: .string) == nil)
  }
}
