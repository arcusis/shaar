// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import ShaarVerification

@MainActor @Suite struct PrivateWindowRuntimeAuditTests {
  private func auditSnapshot(
    hasPrimaryOTR: Bool = false,
    profiles: Int = 0,
    browsers: Int = 0,
    tabStripWebContents: Int = 0,
    webContents: Int = 0,
    renderProcessHosts: Int = 0,
    liveRendererProcesses: Int = 0
  ) -> [String: Any] {
    [
      "schemaVersion": 1,
      "hasPrimaryOTR": hasPrimaryOTR,
      "otrProfileCount": profiles,
      "otrBrowserCount": browsers,
      "otrTabStripWebContentsCount": tabStripWebContents,
      "otrWebContentsCount": webContents,
      "otrRenderProcessHostCount": renderProcessHosts,
      "otrLiveRendererProcessCount": liveRendererProcesses,
    ]
  }

  @Test func missingAuditFailsOnABI29AndHigher() async {
    for abiMinor in [UInt32(29), UInt32(30)] {
      let direct = PrivateWindowProbe.privateRuntimeAuditOutcome(abiMinor: abiMinor, audit: nil)
      #expect(!direct.passed)
      #expect(direct.record["available"] as? Bool == false)
      #expect(direct.record["required"] as? Bool == true)
      #expect(direct.record["engineABIMinor"] as? Int == Int(abiMinor))

      let polled = await PrivateWindowProbe.waitForPrivateRuntimeAuditCleared(
        abiMinor: abiMinor, maxAttempts: 2, pollDelay: .zero
      ) { nil }
      #expect(!polled.passed)
      #expect(polled.record["required"] as? Bool == true)
    }
  }

  @Test func missingAuditSkipsCleanlyBelowABI29() async {
    for abiMinor in [UInt32(0), UInt32(27), UInt32(28)] {
      let direct = PrivateWindowProbe.privateRuntimeAuditOutcome(abiMinor: abiMinor, audit: nil)
      #expect(direct.passed)
      #expect(direct.record["available"] as? Bool == false)
      #expect(direct.record["required"] as? Bool == false)
      #expect(direct.record["engineABIMinor"] as? Int == Int(abiMinor))

      let polled = await PrivateWindowProbe.waitForPrivateRuntimeAuditCleared(
        abiMinor: abiMinor, maxAttempts: 2, pollDelay: .zero
      ) { nil }
      #expect(polled.passed)
      #expect(polled.record["required"] as? Bool == false)
    }
  }

  @Test func pollingPassesOnceCountsAndPrimaryOTRClear() async {
    var calls = 0
    let outcome = await PrivateWindowProbe.waitForPrivateRuntimeAuditCleared(
      abiMinor: 29, maxAttempts: 4, pollDelay: .zero
    ) {
      calls += 1
      if calls < 3 {
        return auditSnapshot(renderProcessHosts: 1, liveRendererProcesses: 1)
      }
      return auditSnapshot()
    }
    #expect(outcome.passed)
    #expect(calls == 3)
  }

  @Test func nonZeroCountsOrPrimaryOTRKeepAuditFailing() async {
    let stillActive = await PrivateWindowProbe.waitForPrivateRuntimeAuditCleared(
      abiMinor: 29, maxAttempts: 2, pollDelay: .zero
    ) {
      auditSnapshot(hasPrimaryOTR: true, profiles: 1)
    }
    #expect(!stillActive.passed)

    var calls = 0
    let vanished = await PrivateWindowProbe.waitForPrivateRuntimeAuditCleared(
      abiMinor: 29, maxAttempts: 3, pollDelay: .zero
    ) {
      calls += 1
      return calls == 1 ? auditSnapshot(liveRendererProcesses: 1) : nil
    }
    #expect(!vanished.passed)
    #expect(vanished.record["required"] as? Bool == true)
  }
}
