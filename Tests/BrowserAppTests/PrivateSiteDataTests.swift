// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import SwiftUI
import Testing

@testable import ArcusisBrowser

@MainActor
private final class SiteDataRuntime: ARCChromiumRuntime {
  var status: [AnyHashable: Any] = [:]
  var requested: [Bool] = []
  override var isQuitting: Bool { false }

  /// Refuses the context, so that no window opens.
  override func createPrivateContextID(
    _ contextID: String, sourceProfileID: String,
    completion: @escaping @MainActor @Sendable (Bool, Error?) -> Void
  ) {
    requested.append(keepsPrivateSiteData)
    completion(false, nil)
  }

  override func privatePrivacyStatus(
    forContextID contextID: String,
    completion: @escaping @MainActor @Sendable ([AnyHashable: Any]) -> Void
  ) { completion(status) }
}

/// Websites may save in private windows until the last one closes, if the user and the engine allow it.
@Suite(.serialized) @MainActor
struct PrivateSiteDataTests {
  /// What an engine reports whose websites may save.
  private static let keeping: [String: Any] = [
    "offTheRecord": true, "globalCookies": "allow", "thirdPartyCookiesBlocked": true,
    "httpsOnly": true, "referrersEnabled": false,
    "webRTCIPHandlingPolicy": "disable_non_proxied_udp", "webRTCPolicyExceptionCount": 0,
    "localIPExceptionCount": 0, "extensionsDisabled": true, "trackerProtectionEnabled": true,
    "trackerDomainCount": 5, "trackerRulesRevision": "1",
  ]
  /// What an engine reports that blocks everything. An older one says nothing of other companies.
  private static let blocking: [String: Any] = {
    var status = keeping
    status["globalCookies"] = "block"
    status["thirdPartyCookiesBlocked"] = nil
    return status
  }()

  @Test func websitesMaySaveUntilTheUserBlocksIt() throws {
    let name = "PrivateSiteDataTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(PrivateWindowPreferences.keepsSiteData(defaults: defaults))
    defaults.set(false, forKey: PrivateWindowPreferences.keepsSiteDataKey)
    #expect(!PrivateWindowPreferences.keepsSiteData(defaults: defaults))
  }

  @Test func eachNewPrivateSessionAsksForTheChoiceOfThatMoment() throws {
    let runtime = SiteDataRuntime()
    var choice = false
    let host = PrivateBrowserHost(
      runtime: runtime, presentsWindows: false, reportError: { _ in },
      keepsSiteData: { choice }, sourceProfileID: { UUID().uuidString })
    try host.openWindow()
    choice = true
    try host.openWindow()
    #expect(runtime.requested == [false, true])
  }

  @Test func aSessionCountsOnlyWithTheRuleThatItWasGiven() {
    #expect(ARCPrivateProtectionsAreActive(Self.keeping, true))
    #expect(ARCPrivateProtectionsAreActive(Self.blocking, false))
    #expect(!ARCPrivateProtectionsAreActive(Self.keeping, false))
    #expect(!ARCPrivateProtectionsAreActive(Self.blocking, true))
    #expect(!ARCPrivateProtectionsAreActive(["error": "Unavailable"], true))
    for key in Self.keeping.keys {
      var incomplete = Self.keeping
      incomplete[key] = nil
      #expect(!ARCPrivateProtectionsAreActive(incomplete, true), "without \(key)")
    }
    var open = Self.keeping
    open["thirdPartyCookiesBlocked"] = false
    #expect(!ARCPrivateProtectionsAreActive(open, true))
  }

  @Test func theStartPageSaysWhatTheEngineReports() {
    let keeping = PrivateProtectionStatus(Self.keeping)
    #expect(keeping.keepsSiteData && keeping.allEnabled)
    // The engine did not take the choice of the user, or is an older one.
    let blocking = PrivateProtectionStatus(Self.blocking)
    #expect(!blocking.keepsSiteData && blocking.allEnabled)
    var open = Self.keeping
    open["thirdPartyCookiesBlocked"] = nil
    #expect(!PrivateProtectionStatus(open).cookiesAndStorage)
  }

  @Test(arguments: [true, false])
  func theStartPageShowsOneRule(keeps: Bool) throws {
    let store = BrowserStore(
      privateSession: try BrowserSession.privateWindow(
        sourceProfileID: UUID(), firstTabID: UUID()))
    let status = PrivateProtectionStatus(keeps ? Self.keeping : Self.blocking)
    let page = UnseenPage(
      PrivateStartPage(store: store, status: status), size: NSSize(width: 700, height: 900))
    defer { page.close() }
    let texts = page.texts.joined(separator: "\n")
    #expect(texts.contains("Websites can save cookies and data") == keeps)
    #expect(texts.contains("Cookies of other companies blocked") == keeps)
    #expect(texts.contains("Cookies and site storage blocked by default") == !keeps)
  }

  @Test func siteControlsFollowTheEngine() async throws {
    let runtime = SiteDataRuntime()
    let model = try #require(
      PrivateSiteControlsModel(
        tabID: UUID().uuidString, windowID: UUID().uuidString, contextID: UUID().uuidString,
        url: URL(string: "https://site.example")!, runtime: runtime))
    #expect(!model.keepsSiteData)
    runtime.status = Self.keeping
    await model.loadRule()
    #expect(model.keepsSiteData)
    runtime.status = Self.blocking
    await model.loadRule()
    #expect(!model.keepsSiteData)
  }

  @Test(arguments: [true, false])
  func settingsOfferTheChoiceOnlyWhenTheEngineHasIt(available: Bool) {
    let page = UnseenPage(
      Form { PrivateWindowsSettingsSection(canKeepSiteData: available) }.formStyle(.grouped),
      size: NSSize(width: 620, height: 520))
    defer { page.close() }
    #expect(page.has("Private Windows"))
    #expect((page.element("settings.privateSiteData") != nil) == available)
    let note =
      "Some sites do not work when it is blocked. A change applies after the last private window has closed."
    #expect(page.has(note) == available)
    #expect(!ARCPrivateSiteDataAvailable(), "No engine is loaded here")
  }
}
