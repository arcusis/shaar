// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Testing

@testable import ShaarVerification

@Suite struct ProbeStabilityTests {
  @Test func transientReadinessResetsTheConsecutiveSampleCount() {
    var count = 0
    count = ProbeStability.nextSampleCount(count, matches: true)
    count = ProbeStability.nextSampleCount(count, matches: true)
    #expect(count == 2)
    count = ProbeStability.nextSampleCount(count, matches: false)
    #expect(count == 0)
    count = ProbeStability.nextSampleCount(count, matches: true)
    #expect(count == 1)
  }
}
