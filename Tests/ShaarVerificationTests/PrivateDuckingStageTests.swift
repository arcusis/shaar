// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import ChromiumBridgeVerification
import Foundation
import Testing

@testable import ShaarVerification

private final class DuckingProbeRuntime: ARCChromiumRuntime {
  var blocker: String?
  var playing: Bool?

  override func evaluatePrivateProbeTabID(
    _ tabID: String, script: String, completion: @escaping (String?) -> Void
  ) {
    let exists = script == "!!document.getElementById('video')"
    let matches = script == blocker
    completion(exists != matches ? "true" : "false")
  }

  override func privateNavigationProbeAudit(forTabID tabID: String) -> [String: Any]? {
    playing.map { ["playingUnmuted": $0] }
  }
}

@Test @MainActor func privateDuckingReportsTheFirstBlockedStage() async {
  let runtime = DuckingProbeRuntime()
  let probe = PrivateWindowProbe(
    runtime: runtime, root: FileManager.default.temporaryDirectory,
    fixture: URL(fileURLWithPath: "/fixture"), phase: "test", sourceA: "a", sourceB: "b",
    normalTab: "regular", runID: "test", normalSession: .fresh())
  let video = "document.getElementById('video')"
  for (script, expected) in [
    ("!!" + video, "missing-video"), (video + ".paused", "paused"),
    (video + ".readyState < 2", "no-decoded-frame"), (video + ".muted", "page-muted"),
    (video + ".volume !== 1", "page-volume"),
  ] {
    runtime.blocker = script
    #expect(await probe.privateDuckingBlocker("tab") == expected)
  }
  runtime.blocker = nil
  #expect(await probe.privateDuckingBlocker("tab") == "no-state-event")
  runtime.playing = false
  #expect(await probe.privateDuckingBlocker("tab") == "state-not-playing-unmuted")
  runtime.playing = true
  #expect(await probe.privateDuckingBlocker("tab") == "lowering-rejected")
}
