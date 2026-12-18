// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import ShaarVerification

@Suite @MainActor struct PaymentProbeTests {
  @Test func acceptsLoopbackPagesAndRemotePagesOnlyWhenAsked() {
    #expect(PaymentProbe.acceptsURL("http://127.0.0.1:8080/checkout", allowRemote: false))
    #expect(!PaymentProbe.acceptsURL("https://applepaydemo.apple.com/", allowRemote: false))
    #expect(PaymentProbe.acceptsURL("https://applepaydemo.apple.com/", allowRemote: true))
    #expect(!PaymentProbe.acceptsURL("http://example.com/", allowRemote: true))
    #expect(!PaymentProbe.acceptsURL("http://localhost:8080/", allowRemote: true))
    #expect(!PaymentProbe.acceptsURL("http://user:pw@127.0.0.1:8080/", allowRemote: true))
    #expect(!PaymentProbe.acceptsURL("not a url", allowRemote: true))
  }

  @Test func casesDecodeWithOptionalFlags() throws {
    let json = """
      [{"name":"shown","url":"http://127.0.0.1:1/checkout","script":"true","click":true,
        "renderSurface":true,"settleSeconds":1,"waitSeconds":5}]
      """
    let cases = try JSONDecoder().decode([PaymentProbeCase].self, from: Data(json.utf8))
    #expect(cases.first?.renderSurface == true)
    #expect(cases.first?.synthetic == nil)
  }
}
