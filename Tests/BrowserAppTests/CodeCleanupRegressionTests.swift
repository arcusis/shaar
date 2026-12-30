// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import Foundation
import InspectorScripts
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct CodeCleanupRegressionTests {
  @Test func backendSimulationFailureShowsOnlyLocalizedCopy() async throws {
    let runtime = FailingSimulationRuntime(message: "The engine refused the override.")
    let store = BrowserStore()
    store.perform(.open(try #require(URL(string: "https://simulation.example"))))
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let profile = try #require(store.session.profileID(forTabID: tab.id))
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "failure-window", store: store)
    let model = DeveloperPageModel(
      target: SiteControlTarget(tabID: tab.id, profileID: profile, url: tab.url),
      engine: engine, mediaCheckInterval: .seconds(3600))
    defer {
      model.close()
      engine.suspensionTask?.cancel()
    }

    model.set(DeveloperSimulation(darkMode: true))
    #expect(await eventually { !model.applying })
    #expect(
      model.failure == InspectorToolsL10n.string("Could not apply developer settings. Try again."))
  }

  @Test(arguments: [AccountProvider.google, .microsoft, .apple])
  func readScriptEmbedsSelectorsAsJavaScriptLiterals(_ provider: AccountProvider) {
    let script = SessionAccountPage.readScript(for: provider)
    #expect(script.hasPrefix("(() => {"))
    #expect(!script.contains("\\(encoded"))
    if provider == .google {
      #expect(script.contains("selector === \"\""))
    }
  }

  @Test func stringLiteralRoundTripsHostileText() throws {
    let samples = ["", "plain", "quo\"te", "back\\slash", "line\nbreak", "</script>", "שלום 🌍"]
    for sample in samples {
      let literal = JavaScriptLiteral.string(sample)
      let decoded =
        try JSONSerialization.jsonObject(
          with: Data("[\(literal)]".utf8)) as? [String]
      #expect(decoded == [sample])
    }
  }

  @Test func disposeScriptComparesAgainstAnEscapedOwner() {
    let owner = "owner\"; alert(1); \""
    let script = InspectorDiagnosticsScript.dispose(owner: owner)
    #expect(script.contains("api?.owner===\(JavaScriptLiteral.string(owner))"))
    #expect(!script.contains("owner\"; alert"))
  }
}

@MainActor
private final class FailingSimulationRuntime: ARCChromiumRuntime {
  private struct BackendFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
  }

  private let message: String

  init(message: String) {
    self.message = message
    super.init()
  }

  override func windowID(forTabID tabID: String) -> String? { "failure-window" }

  override func beginDeveloperSession(
    forTabID tabID: String, profileID: String, windowID: String
  ) -> Bool { true }

  override func endDeveloperSession(forTabID tabID: String, profileID: String, windowID: String) {}

  override func developerCall(
    _ method: String, params: [AnyHashable: Any], tabID: String, profileID: String,
    windowID: String,
    completion: @escaping @MainActor @Sendable ([String: Any]?, (any Error)?) -> Void
  ) {
    if method == "Runtime.evaluate" {
      completion(["result": ["value": "fixture-agent"]], nil)
    } else {
      completion(nil, BackendFailure(message: message))
    }
  }
}
