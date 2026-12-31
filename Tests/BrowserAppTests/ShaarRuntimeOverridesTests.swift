// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridge
import ObjectiveC
import ShaarEngineC
import XCTest

@testable import ArcusisBrowser

final class ShaarRuntimeOverridesTests: XCTestCase {
  func testExplicitShaarSelectionDoesNotFallBackWhenABIMissing() {
    XCTAssertThrowsError(
      try ARCShaarRuntime(frameworkURL: URL(fileURLWithPath: "/nonexistent-shaar-framework")))
  }

  func testShaarOverridesProfileLoading() {
    assertShaarOverrides("loadProfileID:completion:")
  }

  func testSynchronousProfileOpenFailureDoesNotStoreHandle() {
    let runtime = ARCShaarRuntime()
    let profileID = UUID().uuidString
    let waiters = NSMutableDictionary()
    waiters[profileID] = NSMutableArray()
    runtime.setValue(waiters, forKey: "_shaarProfileWaiters")

    runtime.perform(
      NSSelectorFromString("finishProfileLoadID:error:"),
      with: profileID, with: NSError(domain: "test", code: 1))
    runtime.perform(
      NSSelectorFromString("storeProfileValue:forID:"),
      with: NSValue(pointer: UnsafeMutableRawPointer(bitPattern: 1)), with: profileID)

    let profiles = runtime.value(forKey: "_shaarProfiles") as? NSDictionary
    XCTAssertNil(profiles?[profileID])
  }

  func testTeardownClearsProfileHandleAndTabMaps() {
    let runtime = ARCShaarRuntime()
    let profileID = UUID().uuidString
    let tabID = UUID().uuidString
    var callbackCount = 0
    let waiter: @convention(block) (NSError?) -> Void = { error in
      callbackCount += 1
      XCTAssertNotNil(error)
    }
    let profiles = NSMutableDictionary()
    profiles[profileID] = NSValue(pointer: UnsafeMutableRawPointer(bitPattern: 1))
    let waiters = NSMutableDictionary()
    waiters[profileID] = NSMutableArray(object: waiter)
    let tabProfiles = NSMutableDictionary()
    tabProfiles[tabID] = profileID
    runtime.setValue(profiles, forKey: "_shaarProfiles")
    runtime.setValue(waiters, forKey: "_shaarProfileWaiters")
    runtime.setValue(tabProfiles, forKey: "_shaarTabProfiles")

    runtime.perform(NSSelectorFromString("clearProfileHandlesForTeardown"))

    XCTAssertEqual(profiles.count, 0)
    XCTAssertEqual(waiters.count, 0)
    XCTAssertEqual(tabProfiles.count, 0)
    XCTAssertEqual(callbackCount, 1)
  }

  func testShaarOverridesWindowAndTabHosting() {
    for selector in [
      "createWindowID:error:", "closeWindowID:",
      "openTabID:profileID:windowID:url:error:",
      "openFileTabID:profileID:windowID:url:error:", "supportsOpenFileTab",
      "closeTabID:",
      "hostViewForWindowID:", "viewForTabID:", "activateTabID:",
    ] {
      assertShaarOverrides(selector)
    }
  }

  func testOpenFileTabValidationAndCapabilityGuards() {
    let base = ARCChromiumRuntime()
    XCTAssertFalse(base.supportsOpenFileTab)
    XCTAssertThrowsError(
      try base.openFileTabID(
        UUID().uuidString, profileID: UUID().uuidString, windowID: "w",
        url: "file:///tmp/page.html"))

    let hebrewWithMarks = "\u{05E9}\u{05C1}\u{05B8}\u{05DC}\u{05D5}\u{05B9}\u{05DD}"
    let hebrewNFC = hebrewWithMarks.precomposedStringWithCanonicalMapping
    let hebrewNFD = hebrewWithMarks.decomposedStringWithCanonicalMapping
    let mixedUnicode = "שלום-caf\u{00E9}"
    let mixedNFC = mixedUnicode.precomposedStringWithCanonicalMapping
    let mixedNFD = mixedUnicode.decomposedStringWithCanonicalMapping
    XCTAssertNotEqual(Array(mixedNFC.utf8), Array(mixedNFD.utf8))
    let allowedFileNames = [
      "report%2Epdf",
      "a%2Fb.html",
      "100%report.html",
      "note#1.html",
      "question?.html",
      "a+b.html",
      "quote\"and'page.html",
      "doc-\u{1F4C4}-\u{1F600}.html",
      "\(hebrewNFC).html",
      "\(hebrewNFD).html",
      "\(mixedNFC).html",
      "\(mixedNFD).html",
    ]
    for allowed in [
      "file:///tmp/page.html",
      "FILE:///tmp/report.pdf",
      "file://localhost/tmp/page.html",
      "file://LOCALHOST/tmp/.hidden.html",
      "file:///tmp/my%20page.html",
      "file:///tmp/%D7%A9%D7%9C%D7%95%D7%9D%20page.html",
      "file:///tmp/report%252Epdf",
      "file:///tmp/a%252Fb.html",
      "file:///tmp/100%25report.html",
      "file:///tmp/note%231.html",
      "file:///tmp/question%3F.html",
      "file:///tmp/a+b.html",
      "file:///tmp/quote%22and'page.html",
    ] + allowedFileNames.map({ URL(fileURLWithPath: "/tmp/\($0)").absoluteString }) {
      XCTAssertTrue(ARCIsAllowedLocalFileURL(allowed), allowed)
    }
    for rejected in [
      "",
      "https://example.com/page.html",
      "about:blank",
      "file:/tmp/page.html",
      "file://",
      "file:///",
      "file:///tmp/folder/",
      "file://evil.example/tmp/page.html",
      "file://user@localhost/tmp/page.html",
      "file://localhost:8080/tmp/page.html",
      "file:///tmp/page.html?x=1",
      "file:///tmp/page.html#section",
      "file:///tmp/./page.html",
      "file:///tmp/../etc/passwd",
      "file:///tmp/%2e/page.html",
      "file:///tmp/%2e%2e/etc/passwd",
      "file:///tmp/a%2fb.html",
      "file:///tmp/a%5cb.html",
      "file:///tmp/a%00.html",
      "file:///tmp/a\\b.html",
      "file:///tmp/space name.html",
      "file:///tmp/line\nbreak.html",
    ] {
      XCTAssertFalse(ARCIsAllowedLocalFileURL(rejected), rejected)
    }

    let shaar = OpenFileCapabilityTestRuntime()
    XCTAssertFalse(shaar.supportsOpenFileTab)
    let tabID = UUID().uuidString
    let profileID = UUID().uuidString
    let windowID = "regular-window"
    shaar.openWindowIDs = [windowID]
    let windows = NSMutableDictionary()
    windows[windowID] = NSValue(pointer: UnsafeMutableRawPointer(bitPattern: 1))
    let profiles = NSMutableDictionary()
    profiles[profileID] = NSValue(pointer: UnsafeMutableRawPointer(bitPattern: 2))
    let tabs = NSMutableDictionary()
    shaar.setValue(windows, forKey: "_shaarWindows")
    shaar.setValue(profiles, forKey: "_shaarProfiles")
    shaar.setValue(tabs, forKey: "_shaarTabs")

    do {
      try shaar.openFileTabID(
        tabID, profileID: profileID, windowID: windowID, url: "https://example.com/")
      XCTFail("Non-file URL must be rejected")
    } catch let error as NSError {
      XCTAssertEqual(error.code, Int(SHAAR_POLICY_BLOCKED.rawValue))
    }

    do {
      try shaar.openFileTabID(
        tabID, profileID: profileID, windowID: "missing-window", url: "file:///tmp/page.html")
      XCTFail("Missing window must be rejected")
    } catch let error as NSError {
      XCTAssertEqual(error.code, Int(SHAAR_NOT_FOUND.rawValue))
    }

    do {
      try shaar.openFileTabID(
        tabID, profileID: UUID().uuidString, windowID: windowID, url: "file:///tmp/page.html")
      XCTFail("Missing profile must be rejected")
    } catch {
      XCTAssertNotNil(error)
    }

    do {
      try shaar.openFileTabID(
        tabID, profileID: profileID, windowID: windowID, url: "file:///tmp/page.html")
      XCTFail("Missing ABI 26 symbol must fail without falling back")
    } catch let error as NSError {
      XCTAssertEqual(error.code, Int(SHAAR_UNSUPPORTED_CAPABILITY.rawValue))
    }
    XCTAssertEqual(tabs.count, 0)

    tabs[tabID] = NSValue(pointer: UnsafeMutableRawPointer(bitPattern: 3))
    XCTAssertThrowsError(
      try shaar.openFileTabID(
        tabID, profileID: profileID, windowID: windowID, url: "file:///tmp/page.html"))
  }

  func testShaarOverridesNavigation() {
    for selector in [
      "navigateTabID:profileID:windowID:url:",
      "goBackInTabID:", "goForwardInTabID:",
      "reloadTabID:profileID:mode:",
    ] {
      assertShaarOverrides(selector)
    }
  }

  func testShaarOverridesPrivateBrowsingAndPrivacy() {
    for selector in [
      "privatePrivacyAvailable", "privateContextEnabled", "isPrivateIdentity:",
      "privateIdentityOccupied:",
      "createPrivateContextID:sourceProfileID:completion:",
      "createPrivateWindowID:contextID:tabID:url:error:",
      "openPrivateTabID:windowID:contextID:url:error:",
      "selectPrivateTabID:windowID:contextID:",
      "focusPrivateTabID:windowID:contextID:",
      "closePrivateTabID:windowID:contextID:completion:",
      "navigatePrivateTabID:windowID:contextID:url:",
      "reloadPrivateTabID:windowID:contextID:",
      "reloadPrivateTabID:windowID:contextID:mode:",
      "goBackPrivateTabID:windowID:contextID:",
      "goForwardPrivateTabID:windowID:contextID:",
      "probePrivateTabLifecycleForTabID:windowID:contextID:completion:",
      "sleepPrivateTabID:windowID:contextID:reason:completion:",
      "wakePrivateTabID:windowID:contextID:completion:",
      "evaluateInPrivateTabID:windowID:contextID:script:completion:",
      "windowForPrivateWindowID:contextID:",
      "hostViewForPrivateWindowID:contextID:",
      "viewForPrivateTabID:windowID:contextID:",
      "closePrivateWindowID:contextID:completion:",
      "releasePrivateContextID:",
      "privatePrivacyStatusForContextID:completion:",
      "setPrivateCookieSettingForContextID:origin:value:completion:",
      "setPrivateTrackerAllowanceForContextID:origin:allow:completion:",
      "privateCookiesForTabID:windowID:contextID:origin:completion:",
      "setPrivateCookiesAllowed:tabID:windowID:contextID:origin:completion:",
    ] {
      assertShaarOverrides(selector)
    }
  }

  func testShaarOverridesExtensionOperations() {
    for selector in [
      "extensionsForProfileID:", "extensionActionTitleForID:tabID:",
      "showPopupForExtension:tabID:error:",
      "executeExtensionID:tabID:error:",
      "manageExtensionsForProfileID:operation:extensionID:enabled:completion:",
      "extensionsDirectoryForProfileID:", "viewForExtensionPopupID:",
      "closeExtensionPopup", "closeExtensionPopupForWindowID:",
    ] {
      assertShaarOverrides(selector)
    }
  }

  func testShaarOverridesRemainingCoreRoutes() {
    for selector in [
      "faviconForTabID:profileID:windowID:",
      "chromeWindowIDForProfileID:windowID:",
      "findInTabID:profileID:requestID:text:forward:",
      "stopFindingInTabID:",
      "evaluateInTabID:script:completion:",
      "probeTabLifecycleForTabID:completion:",
      "sleepTabID:reason:completion:",
      "wakeTabID:completion:",
      "freezeTabID:completion:",
      "bookmarksForProfileID:completion:",
      "applyBookmarkOperation:profileID:completion:",
      "historyForProfileID:limit:completion:",
      "historyForProfileID:matching:limit:completion:",
      "deleteHistoryURL:profileID:completion:",
      "clearHistoryForProfileID:completion:",
      "importHistoryRows:source:profileID:completion:",
      "nativeTabIDForID:",
      "resolveExternalAppRequestID:accepted:",
      "resolveWebsitePermissionRequestID:decision:audioDeviceID:videoDeviceID:",
      "resolveDesktopCaptureRequestID:sourceID:",
      "resolveDesktopCaptureRequestID:sourceID:sharesSound:",
      "resolveWebShareRequestID:outcome:",
    ] {
      assertShaarOverrides(selector)
    }
  }

  /// Without an engine, an address that gets past the bridge fails as an unavailable operation.
  @MainActor func testDeletingFromHistoryPassesEveryAddressToTheEngine() {
    let runtime = ARCShaarRuntime()
    var answers: [String?] = []
    for address in ["https://example.com/", "file:///tmp/page.html", "data:text/html,page", ""] {
      runtime.deleteHistoryURL(address, profileID: UUID().uuidString) {
        answers.append($0?.localizedDescription)
      }
    }
    let passedOn = "Shaar profile operation is unavailable."
    XCTAssertEqual(answers, [passedOn, passedOn, passedOn, "Invalid Shaar history address."])
  }

  func testShaarOverridesDevToolsAndInspector() {
    for selector in [
      "devToolsViewForTabID:", "showDevToolsForTabID:", "closeDevToolsForTabID:",
      "toggleDevToolsForTabID:completion:",
      "toggleDevToolsForPrivateTabID:windowID:contextID:completion:",
      "beginInspectorForPrivateTabID:windowID:contextID:",
      "privateInspectorCall:params:tabID:windowID:contextID:completion:",
      "beginInspectorForTabID:profileID:windowID:", "endInspectorForTabID:",
      "inspectorCall:params:tabID:profileID:windowID:completion:",
      "beginDeveloperSessionForTabID:profileID:windowID:",
      "endDeveloperSessionForTabID:profileID:windowID:",
      "developerCall:params:tabID:profileID:windowID:completion:",
      "privateDeveloperCall:params:tabID:windowID:contextID:completion:",
    ] {
      assertShaarOverrides(selector)
    }
    for field in [
      "_shaarEngine", "_nextRequestID", "_shaarProfiles", "_shaarWindows",
      "_shaarTabs", "_shaarTabProfiles", "_shaarTabWindows",
    ] {
      XCTAssertNotNil(class_getInstanceVariable(ARCShaarRuntime.self, field), field)
    }
  }

  func testShaarOverridesSiteControls() {
    for selector in [
      "clearProfileSiteDataForProfileID:completion:",
      "sitePermissionOriginsForProfileID:completion:",
      "resetSitePermissionsForOrigin:profileID:completion:",
      "thirdPartyCookiesBlockedForProfileID:",
      "setThirdPartyCookiesBlocked:profileID:completion:",
      "deleteEngineProfileID:completion:",
      "securityInfoForTabID:profileID:",
      "siteSettingsForOrigin:profileID:completion:",
      "setSiteSetting:value:origin:profileID:completion:",
      "clearSiteDataForOrigin:profileID:completion:",
      "clearCacheForProfileID:completion:",
      "clearCookiesForTabID:profileID:completion:",
    ] { assertShaarOverrides(selector) }
  }

  func testShaarOverridesMediaAndPictureInPicture() {
    for selector in [
      "mediaSessionStateForTabID:", "sendMediaSessionAction:seconds:tabID:",
      "setMuted:tabID:", "setMediaVolume:tabID:", "setMediaDuckingMultiplier:tabID:",
      "enterPictureInPictureInTabID:completion:", "exitPictureInPictureInTabID:",
      "engineHandlesAutoPictureInPictureForTabID:",
      "setAutoPictureInPictureAllowed:tabID:",
      "pictureInPictureVideoWindowForTabID:",
      "sendPictureInPictureCommand:seconds:tabID:",
    ] { assertShaarOverrides(selector) }
  }

  func testShaarOverridesDownloadServices() {
    for selector in [
      "downloadCommand:downloadID:profileID:completion:",
      "refreshDownloadsForProfileID:",
      "downloadsDirectoryForProfileID:",
    ] { assertShaarOverrides(selector) }
  }

  @MainActor func testShaarFeatureCallsRejectWithoutEngineHandles() {
    let runtime = ARCShaarRuntime()
    let profile = UUID().uuidString
    let tab = UUID().uuidString
    XCTAssertNil(runtime.mediaSessionState(forTabID: tab))
    XCTAssertFalse(runtime.setMuted(true, tabID: tab))
    XCTAssertNil(runtime.securityInfo(forTabID: tab, profileID: profile))
    let site = expectation(description: "site operation rejects absent profile")
    runtime.clearCache(forProfileID: profile) { error in
      XCTAssertNotNil(error)
      site.fulfill()
    }
    let picture = expectation(description: "picture in picture rejects absent tab")
    runtime.enterPictureInPicture(inTabID: tab) { requested in
      XCTAssertFalse(requested)
      picture.fulfill()
    }
    wait(for: [site, picture], timeout: 30)
  }

  func testSleepingTabOperationsOverrideTheBaseRuntime() {
    let names = [
      "probeTabLifecycleForTabID:completion:",
      "sleepTabID:reason:completion:",
      "wakeTabID:completion:",
      "freezeTabID:completion:",
      "probePrivateTabLifecycleForTabID:windowID:contextID:completion:",
      "sleepPrivateTabID:windowID:contextID:reason:completion:",
      "wakePrivateTabID:windowID:contextID:completion:",
      "evaluateInPrivateTabID:windowID:contextID:script:completion:",
    ]
    for name in names {
      let selector = NSSelectorFromString(name)
      let shaar = class_getInstanceMethod(ARCShaarRuntime.self, selector)
      let base = class_getInstanceMethod(ARCChromiumRuntime.self, selector)
      XCTAssertNotNil(shaar, name)
      XCTAssertNotNil(base, name)
      guard let shaar, let base else { continue }
      XCTAssertNotEqual(method_getImplementation(shaar), method_getImplementation(base), name)
    }
  }

  private func assertShaarOverrides(_ name: String) {
    let selector = NSSelectorFromString(name)
    let shaar = class_getInstanceMethod(ARCShaarRuntime.self, selector)
    XCTAssertNotNil(shaar)
    XCTAssertTrue(ARCShaarRuntime.instancesRespond(to: selector), "Shaar must implement \(name)")
  }
}

private final class OpenFileCapabilityTestRuntime: ARCShaarRuntime {
  var openWindowIDs: Set<String> = []

  override func isWindowOpenID(_ windowID: String) -> Bool {
    openWindowIDs.contains(windowID)
  }
}
