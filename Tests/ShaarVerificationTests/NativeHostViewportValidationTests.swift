// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Testing

@testable import ShaarVerification

@Suite struct NativeHostViewportValidationTests {
  @Test @MainActor func hiddenViewportSetupLeavesAnAlreadyHiddenPageAlone() async throws {
    let prepared = try await NativeHostViewportValidation.prepareHiddenPage(
      ownsHiddenPage: { true }, pageIsHidden: { true },
      refresh: { Issue.record("Already hidden document should not need an occlusion refresh") })
    #expect(prepared)
  }

  @Test @MainActor func hiddenViewportRequiresRendererConfirmationAfterOneRefresh() async throws {
    var states = ["visible", "visible", "hidden"]
    var refreshes = 0
    let prepared = try await NativeHostViewportValidation.prepareHiddenPage(
      attempts: 3, ownsHiddenPage: { true },
      pageIsHidden: { states.removeFirst() == "hidden" },
      refresh: { refreshes += 1 })
    #expect(prepared)
    #expect(states.isEmpty)
    #expect(refreshes == 1)
  }

  @Test @MainActor func hiddenViewportRefreshCannotSubstituteForHiddenDOM() async throws {
    var refreshes = 0
    let prepared = try await NativeHostViewportValidation.prepareHiddenPage(
      attempts: 2, ownsHiddenPage: { true }, pageIsHidden: { false },
      refresh: { refreshes += 1 })
    #expect(!prepared)
    #expect(refreshes == 1)
  }

  @Test @MainActor func hiddenViewportRejectsAChangedOwnerAcrossRendererReply() async throws {
    for hidden in [true, false] {
      var owned = true
      let prepared = try await NativeHostViewportValidation.prepareHiddenPage(
        ownsHiddenPage: { owned },
        pageIsHidden: {
          owned = false
          return hidden
        },
        refresh: { Issue.record("Never refresh a window that lost the selected tab") })
      #expect(!prepared)
    }
  }

  @Test @MainActor func hiddenViewportRejectsUnownedOrVisibleWindowsBeforeReadingPage() async throws
  {
    let prepared = try await NativeHostViewportValidation.prepareHiddenPage(
      ownsHiddenPage: { false },
      pageIsHidden: {
        Issue.record("Unexpected evaluation outside the hidden host")
        return true
      },
      refresh: { Issue.record("Unexpected occlusion refresh outside the hidden host") })
    #expect(!prepared)
  }

  @Test func cookieAccountParserRequiresExactCookieNameAndValue() {
    #expect(
      NativeHostViewportValidation.accountID(
        fromCookie: "theme=dark; account=alpha; token=a=b") == "alpha")
    #expect(NativeHostViewportValidation.accountID(fromCookie: " account=beta ") == "beta")
    #expect(NativeHostViewportValidation.accountID(fromCookie: "accountant=alpha; token=x") == nil)
    #expect(NativeHostViewportValidation.accountID(fromCookie: "account; token=x") == nil)
    #expect(NativeHostViewportValidation.accountID(fromCookie: "account=; token=x") == nil)
    #expect(
      NativeHostViewportValidation.accountID(fromCookie: "account=alpha; account=beta") == nil)
    #expect(NativeHostViewportValidation.accountID(fromCookie: "theme=dark") == nil)
  }

  @Test func stableViewportAllowsOnePixelRoundingButRejectsRealResize() {
    let baseline = CGSize(width: 1200, height: 780)
    #expect(
      NativeHostViewportValidation.sameCSSSize(
        baseline, CGSize(width: 1201, height: 779)))
    #expect(
      NativeHostViewportValidation.sameCSSSize(
        baseline, CGSize(width: 1199, height: 781)))
    #expect(
      !NativeHostViewportValidation.sameCSSSize(
        baseline, CGSize(width: 1201.01, height: 780)))
    #expect(
      !NativeHostViewportValidation.sameCSSSize(
        baseline, CGSize(width: 1200, height: 781.01)))
  }

  @Test func resizeDeliveryRequiresAnObservedPageEvent() {
    #expect(NativeHostViewportValidation.deliveredResizeEvent(from: 0, to: 1))
    #expect(!NativeHostViewportValidation.deliveredResizeEvent(from: 2, to: 2))
    #expect(!NativeHostViewportValidation.deliveredResizeEvent(from: 3, to: 1))
  }

  @Test func viewportDocumentDecodesFixtureIdentityAndEventMetrics() {
    let fields = NativeHostViewportValidation.documentFields(from: [
      "fixture": "v1", "instance": "document-7",
      "cookie": "theme=dark; account=acct-42; session=active",
      "innerWidth": 1280, "innerHeight": 720, "visibilityState": "hidden",
      "resizeEventCount": 3, "mediaQueryChangeEventCount": 4,
      "pageFocusEventCount": 2, "pageBlurEventCount": 1, "devicePixelRatio": 2.0,
    ])
    #expect(
      fields
        == HostViewportDocumentFields(
          accountID: "acct-42", instance: "document-7", cssWidth: 1280, cssHeight: 720,
          pageVisibilityState: "hidden", resizeEventCount: 3, mediaQueryChangeEventCount: 4,
          pageFocusEventCount: 2, pageBlurEventCount: 1, devicePixelRatio: 2.0))
  }

  @Test func viewportDocumentRejectsWrongFixtureAndMissingAccount() {
    var payload: [String: Any] = [
      "fixture": "v2", "instance": "document-7", "cookie": "account=acct-42",
      "innerWidth": 1280, "innerHeight": 720, "visibilityState": "hidden",
      "resizeEventCount": 3, "mediaQueryChangeEventCount": 4,
      "pageFocusEventCount": 2, "pageBlurEventCount": 1, "devicePixelRatio": 2.0,
    ]
    #expect(NativeHostViewportValidation.documentFields(from: payload) == nil)
    payload["fixture"] = "v1"
    payload["cookie"] = "theme=dark; session=active"
    #expect(NativeHostViewportValidation.documentFields(from: payload) == nil)
  }

  @Test func pageSpanLeavesTheSidebarOnTheLeadingEdge() {
    let visible = CGRect(x: 0, y: 0, width: 1200, height: 800)
    let leftToRight = NativeHostViewportValidation.expectedPageSpan(
      visible: visible, sidebarWidth: 200, inset: 8, rightToLeft: false)
    #expect(leftToRight.minX == 208 && leftToRight.maxX == 1192)
    // Hebrew puts the sidebar on the right: the card starts at the inset and keeps its width.
    let rightToLeft = NativeHostViewportValidation.expectedPageSpan(
      visible: visible, sidebarWidth: 200, inset: 8, rightToLeft: true)
    #expect(rightToLeft.minX == 8 && rightToLeft.maxX == 992)
    let hidden = NativeHostViewportValidation.expectedPageSpan(
      visible: visible, sidebarWidth: 0, inset: 8, rightToLeft: true)
    #expect(hidden.minX == 8 && hidden.maxX == 1192)
  }
}
