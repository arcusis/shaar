// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import XCTest

@testable import ArcusisBrowser

@MainActor
final class ExternalAppConsentLayoutTests: XCTestCase {
  func testNormalConsentFitsNativeSheetBounds() throws {
    let (store, request) = try fixture(name: "Calendar", host: "example.com")
    let host = layout(
      ExternalAppConsent(store: store, request: request), size: NSSize(width: 440, height: 520))
    XCTAssertLessThanOrEqual(host.fittingSize.width, 440)
    XCTAssertGreaterThan(host.fittingSize.height, 0)
    XCTAssertLessThanOrEqual(host.fittingSize.height, 520)
    XCTAssertNotNil(scrollView(in: host))
  }

  func testLongAppNameAndOriginRemainInsideScrollableSheetBounds() throws {
    let longName = String(repeating: "Installed Application ", count: 10).prefix(250).description
    let longHost = String(repeating: "readable-origin-", count: 12) + "example.com"
    let (store, request) = try fixture(name: longName, host: longHost)
    let host = layout(
      ExternalAppConsent(store: store, request: request), size: NSSize(width: 440, height: 320))
    XCTAssertLessThanOrEqual(host.fittingSize.width, 440)
    XCTAssertGreaterThan(host.fittingSize.height, 0)
    XCTAssertLessThanOrEqual(host.fittingSize.height, 620)
    let scrollView = try XCTUnwrap(scrollView(in: host))
    scrollView.layoutSubtreeIfNeeded()
    XCTAssertGreaterThan(scrollView.contentView.bounds.height, 0)
    XCTAssertLessThanOrEqual(scrollView.frame.height, 320)
    XCTAssertTrue(scrollView.hasVerticalScroller)
  }

  func testActionsStayBelowTheScrollViewAtCompactHeights() throws {
    let (store, request) = try fixture(
      name: String(repeating: "Calendar ", count: 24), host: "embedded.example")
    let page = UnseenPage(
      ExternalAppConsent(store: store, request: request), size: NSSize(width: 440, height: 240))
    defer { page.close() }
    let scroll = try XCTUnwrap(scrollView(in: page.host))
    let viewport = scroll.convert(scroll.bounds, to: nil)
    for title in ["Cancel", "Open Once"] {
      let button = try XCTUnwrap(page.button(PanelsL10n.string(title)))
      XCTAssertTrue(page.host.bounds.contains(button.frame))
      XCTAssertLessThanOrEqual(button.frame.maxY, viewport.minY)
    }
  }

  func testReturnDoesNotLaunchAndEscapeDismissesWithOrWithoutAHandler() throws {
    for name: String? in ["Calendar", nil] {
      let (store, request) = try fixture(name: name, host: "example.com")
      store.now = { ContinuousClock.now + .seconds(1) }
      XCTAssertTrue(store.consentTakesYes)
      var decisions: [Bool] = []
      store.onExternalAppDecision = { _, accepted in decisions.append(accepted) }
      let page = UnseenPage(
        ExternalAppConsent(store: store, request: request), size: NSSize(width: 440, height: 520))
      defer { page.close() }
      let window = try XCTUnwrap(page.host.window)
      func key(_ characters: String, code: UInt16) throws {
        let event = try XCTUnwrap(
          NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        _ = window.performKeyEquivalent(with: event)
        page.settle()
      }
      try key("\r", code: 36)
      XCTAssertTrue(decisions.isEmpty)
      try key("\u{1B}", code: 53)
      XCTAssertEqual(decisions, [false])
      XCTAssertNil(store.sheet)
    }
  }

  func testPrivateWindowNoticeAndAccessibleHandlerName() throws {
    let notice = PanelsL10n.string("This link will open outside your private window.")
    for isPrivate in [false, true] {
      let (store, request) = try fixture(
        name: "Calendar", host: "example.com", isPrivate: isPrivate)
      let page = UnseenPage(
        ExternalAppConsent(store: store, request: request), size: NSSize(width: 440, height: 520))
      defer { page.close() }
      XCTAssertTrue(page.has(PanelsL10n.format("Opens in %@", .string("Calendar"))))
      XCTAssertEqual(page.has(notice), isPrivate)
    }
  }

  func testUnavailableHandlerInRightToLeftLayoutShowsPageAndCloseOnly() throws {
    let (store, request) = try fixture(name: nil, host: nil, isPrivate: true)
    let page = UnseenPage(
      ExternalAppConsent(store: store, request: request)
        .environment(\.layoutDirection, .rightToLeft),
      size: NSSize(width: 440, height: 520))
    defer { page.close() }
    let texts = page.elements.map(\.text)
    XCTAssertTrue(texts.contains(PanelsL10n.string("No app available")))
    XCTAssertFalse(texts.contains(PanelsL10n.string("Open in another app?")))
    XCTAssertTrue(texts.contains(PanelsL10n.string("Unknown website")))
    XCTAssertTrue(texts.contains("https://example.com"))
    XCTAssertFalse(texts.contains { $0.contains("token=hidden") })
    XCTAssertFalse(page.has(PanelsL10n.string("This link will open outside your private window.")))
    XCTAssertNotNil(page.button(PanelsL10n.string("Close")))
    XCTAssertNil(page.button(PanelsL10n.string("Open Once")))
  }

  private func fixture(name: String?, host: String?, isPrivate: Bool = false) throws
    -> (BrowserStore, ExternalAppRequest)
  {
    let store = isPrivate ? BrowserStore(privateSession: .fresh()) : BrowserStore()
    store.perform(.open(URL(string: "https://example.com/private/path?token=hidden")!))
    let tab = try XCTUnwrap(store.session.selectedSpace.selectedTab)
    let origin = try host.map { try XCTUnwrap(URL(string: "https://\($0)")) }
    let request = try XCTUnwrap(
      ExternalAppRequest(
        id: "x1", profileID: store.session.selectedSpace.profileID, tabID: tab.id,
        pageURL: tab.url, scheme: "sample", requestingOrigin: origin,
        applicationName: name, windowID: "window"))
    XCTAssertTrue(store.requestExternalApp(request))
    return (store, request)
  }

  private func layout<V: View>(_ view: V, size: NSSize) -> NSHostingView<V> {
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    return host
  }

  private func scrollView(in view: NSView) -> NSScrollView? {
    if let scrollView = view as? NSScrollView { return scrollView }
    for child in view.subviews {
      if let scrollView = scrollView(in: child) { return scrollView }
    }
    return nil
  }
}
