// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import ShaarVerification

@Suite @MainActor
struct FullscreenProbeTests {
  @Test func candidateRequiresVerificationIdentityFullscreenEngineAndExactBinary() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let pin = root.appending(path: "Resources/ChromiumEngine/pin.json")
    let binary = root.appending(path: "Frameworks/Chromium Framework.framework/Chromium Framework")
    try FileManager.default.createDirectory(
      at: pin.deletingLastPathComponent(), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(
      at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("abc".utf8).write(to: binary)
    let environment = [
      "SHAAR_ENGINE_TESTING": "1",
      "SHAAR_FULLSCREEN_FRAMEWORK_SHA256":
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
    ]
    @MainActor func verify(
      _ env: [String: String], bundle: String = "com.arcusis.browser.verification"
    ) throws {
      try FullscreenProbe.verifyCandidate(
        bundleIdentifier: bundle, environment: env, resources: root.appending(path: "Resources"),
        frameworks: root.appending(path: "Frameworks"))
    }
    for tag in ["engine-157.0.8103.51-shaar.57", "engine-157.0.8103.51-mas.60", "shaar.67", ""] {
      try Data(#"{"releaseTag":"\#(tag)"}"#.utf8).write(to: pin)
      #expect(throws: (any Error).self) { try verify(environment) }
    }
    for tag in ["engine-157.0.8103.51-shaar.58", "engine-158.0.1.2-shaar.100"] {
      try Data(#"{"releaseTag":"\#(tag)"}"#.utf8).write(to: pin)
      try verify(environment)
    }
    #expect(throws: (any Error).self) { try verify(environment, bundle: "com.arcusis.browser") }
    for key in environment.keys {
      var missing = environment
      missing[key] = nil
      #expect(throws: (any Error).self) { try verify(missing) }
      missing[key] = "0"
      #expect(throws: (any Error).self) { try verify(missing) }
    }
    try Data("abcd".utf8).write(to: binary)
    #expect(throws: (any Error).self) { try verify(environment) }
  }

  @Test func rendererExceptionOverridesPlausibleResult() throws {
    let result = ["value": "video/3"]
    #expect(try FullscreenProbe.evaluationValue(["result": result]) == "video/3")
    for reply: [String: Any] in [
      [:], ["result": ["value": 3]], ["result": result, "exceptionDetails": ["text": "error"]],
    ] {
      #expect(throws: (any Error).self) { try FullscreenProbe.evaluationValue(reply) }
    }
  }

  @Test func hostExitUnwindsBothStackedElementsAfterTwoSiteExits() async throws {
    var events: [String] = []
    try await FullscreenProbe.exerciseTransitions(
      submitClick: {
        events.append("click")
        return true
      },
      evaluate: { script in
        events.append(script)
        return script == "window.leaveFullscreen()" ? "exiting" : "stacked"
      },
      waitForState: { events.append("\($0)/\($1)") },
      exitFullscreen: { events.append("host exit") })
    #expect(
      events == [
        "/0", "click", "player/1", "window.leaveFullscreen()", "/2",
        "click", "video/3", "window.leaveFullscreen()", "/4",
        "click", "player/5", "click", "video/6", "window.blockPageExit()", "host exit", "/7",
      ])
  }

  @Test func rejectedClickOrMissingSiteEvidenceStopsBeforeHostExit() async {
    for failure in ["click", "window.leaveFullscreen()", "window.blockPageExit()"] {
      var actions: [String] = []
      do {
        try await FullscreenProbe.exerciseTransitions(
          submitClick: {
            actions.append("click")
            return failure != "click"
          },
          evaluate: { script in
            actions.append(script)
            if script == failure { return "failed" }
            return "exiting"
          },
          waitForState: { actions.append("\($0)/\($1)") },
          exitFullscreen: { actions.append("host exit") })
        Issue.record("Accepted missing fullscreen evidence at \(failure)")
      } catch {
        #expect(actions.last == failure)
        #expect(!actions.contains("host exit"))
      }
    }
  }
}
