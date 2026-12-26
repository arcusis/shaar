// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

struct BrowserEngineSiteControlsTests {
  @Test func developerPageActionFailuresUseHebrewActionAndRecoveryCopy() {
    #expect(
      SiteAction.hardReload.failureNotice(language: .hebrew)
        == "לא ניתן להשלים את הפעולה \u{2068}טעינה מחדש מלאה\u{2069}. כדאי לנסות שוב.")
  }

  @Test func reloadModesMapToTheirChromiumCounterparts() {
    #expect(PageReloadMode.normal.engineMode == .normal)
    #expect(PageReloadMode.bypassingCache.engineMode == .bypassingCache)
    #expect(PageReloadMode.newRenderer.engineMode == .newRenderer)
  }

  @Test func clearSiteDataScriptRunsOnlyForTheTargetOrigin() {
    let script = BrowserEngine.pageStorageScript(origin: "https://example.com")

    #expect(script.hasPrefix("location.origin===\"https://example.com\"&&("))
    #expect(script.contains("localStorage.clear()"))
    #expect(script.contains("indexedDB.deleteDatabase"))
    #expect(script.contains("return ok;"))
  }

  @Test func clearSiteDataScriptEscapesTheOriginLiteral() {
    let script = BrowserEngine.pageStorageScript(origin: "https://a\".test\\")

    #expect(script.hasPrefix("location.origin===\"https://a\\\".test\\\\\"&&("))
  }

  @Test func clearSiteDataFailsWhenTheScriptDidNotClear() {
    #expect(BrowserEngine.pageStorageWasCleared(true))
    #expect(!BrowserEngine.pageStorageWasCleared(false))
    #expect(!BrowserEngine.pageStorageWasCleared(1))
    #expect(!BrowserEngine.pageStorageWasCleared("true"))
    #expect(!BrowserEngine.pageStorageWasCleared("false"))
    #expect(!BrowserEngine.pageStorageWasCleared(nil))
    #expect(!BrowserEngine.pageStorageWasCleared("null"))
    #expect(!BrowserEngine.pageStorageWasCleared("\"true\""))
    #expect(!BrowserEngine.pageStorageWasCleared(""))
  }

  @Test @MainActor func clearSiteDataAwaitsPromiseThroughShaarDeveloperCall() async throws {
    let store = BrowserStore()
    let url = try #require(URL(string: "https://example.com/app"))
    store.perform(.open(url))
    let tabID = try #require(store.session.selectedSpace.selectedTab?.id)
    let profileID = store.session.selectedSpace.profileID
    let runtime = PageStorageShaarRuntime()
    runtime.tabWindows[tabID.uuidString] = "site-controls-window"
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "site-controls-window",
      store: store,
      webKitTabs: WebKitTabs(data: WebKitProfileData(savedStores: { [] })))
    defer { engine.suspensionTask?.cancel() }
    engine.liveTabs.insert(tabID)
    let target = try #require(engine.siteControlTarget)

    try await engine.perform(.clearSiteData, for: target)

    #expect(runtime.fallbackEvaluateCount == 0)
    let call = try #require(runtime.developerCalls.last)
    #expect(call.method == "Runtime.evaluate")
    #expect(call.returnByValue == true)
    #expect(call.awaitPromise == true)
    #expect(call.expression == BrowserEngine.pageStorageScript(origin: "https://example.com"))
    #expect(call.tabID == tabID.uuidString)
    #expect(call.profileID == profileID.uuidString)
    #expect(call.windowID == "site-controls-window")

    for reply: [String: Any] in [
      ["result": ["type": "boolean", "value": false]],
      ["exceptionDetails": ["text": "Uncaught"], "result": ["type": "boolean", "value": true]],
      ["result": ["type": "string", "value": "true"]],
    ] {
      runtime.developerReply = reply
      runtime.developerError = nil
      await #expect(throws: (any Error).self) {
        try await engine.perform(.clearSiteData, for: target)
      }
    }

    runtime.developerReply = nil
    runtime.developerError = CocoaError(.fileReadUnknown)
    await #expect(throws: (any Error).self) {
      try await engine.perform(.clearSiteData, for: target)
    }
  }
}

private final class PageStorageShaarRuntime: ARCShaarRuntime, @unchecked Sendable {
  struct DeveloperCall {
    let method: String
    let expression: String?
    let returnByValue: Bool?
    let awaitPromise: Bool?
    let tabID: String
    let profileID: String
    let windowID: String
  }

  nonisolated(unsafe) var tabWindows: [String: String] = [:]
  nonisolated(unsafe) var developerReply: [String: Any]? = [
    "result": ["type": "boolean", "value": true]
  ]
  nonisolated(unsafe) var developerError: Error?
  nonisolated(unsafe) var developerCalls: [DeveloperCall] = []
  nonisolated(unsafe) var fallbackEvaluateCount = 0

  override func windowID(forTabID tabID: String) -> String? { tabWindows[tabID] }

  override func clearCookies(
    forTabID tabID: String, profileID: String, completion: @escaping @MainActor (Error?) -> Void
  ) {
    MainActor.assumeIsolated { completion(nil) }
  }

  override func developerCall(
    _ method: String, params: [AnyHashable: Any], tabID: String, profileID: String,
    windowID: String,
    completion: @escaping @MainActor @Sendable ([String: Any]?, (any Error)?) -> Void
  ) {
    developerCalls.append(
      DeveloperCall(
        method: method,
        expression: params["expression"] as? String,
        returnByValue: params["returnByValue"] as? Bool,
        awaitPromise: params["awaitPromise"] as? Bool,
        tabID: tabID,
        profileID: profileID,
        windowID: windowID))
    let reply = developerReply
    let error = developerError
    MainActor.assumeIsolated { completion(reply, error) }
  }

  override func evaluate(
    inTabID tabID: String, script: String, completion: @escaping (String?) -> Void
  ) {
    fallbackEvaluateCount += 1
    completion("true")
  }
}
