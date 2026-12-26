// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridge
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
}
