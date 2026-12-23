// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridge
import Foundation
import Testing

@Suite struct TestSettingsRemovalTests {
  /// Other tests read settings of this kind, so the ones that were there come back at once.
  @Test func releaseBuildsRemoveTestSettingsAndNothingElse() {
    let kept = ProcessInfo.processInfo.environment.filter { $0.key.hasPrefix("SHAAR_") }
    let removed = ["SHAAR_ENGINE_TESTING", "SHAAR_ENGINE_TEST_SWITCHES", "SHAAR_EMPTY"]
    let others = ["OTHER_SHAAR_SETTING", "SHAARSETTING"]
    for name in removed { setenv(name, name == "SHAAR_EMPTY" ? "" : "1", 1) }
    for name in others { setenv(name, "1", 1) }
    ARCRemoveTestSettings()
    let left = (removed + others).filter { getenv($0) != nil }
    let anyLeft = ProcessInfo.processInfo.environment.keys.filter { $0.hasPrefix("SHAAR_") }
    for (name, value) in kept { setenv(name, value, 1) }
    for name in others { unsetenv(name) }
    #expect(left == others)
    #expect(anyLeft.isEmpty)
  }
}
