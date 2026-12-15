// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridgeVerification
import Foundation
import Testing

@Suite struct ShaarReplyPayloadTests {
  private func decode(_ text: String) -> [AnyHashable: Any]? {
    ARCProbeShaarPayloadObjectForTesting(Data(text.utf8))
  }

  @Test func objectPayloadDecodes() {
    let reply = decode(#"{"schemaVersion":1,"kind":"find"}"#)
    #expect(reply?["kind"] as? String == "find")
  }

  @Test func emptyObjectIsAReplyButEmptyBytesAreNot() {
    #expect(decode("{}")?.isEmpty == true)
    #expect(decode("") == nil)
  }

  @Test func malformedAndNonObjectPayloadsAreNotSuccess() {
    for text in ["[]", "[1,2]", "null", "true", "\"ok\"", "42", "{", "not json"] {
      #expect(decode(text) == nil, "payload \(text) must fail")
    }
  }
}
