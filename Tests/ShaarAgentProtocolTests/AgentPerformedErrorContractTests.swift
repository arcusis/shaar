// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol
import Testing

private let expectedDoNotRepeatHint = "Do not repeat this action without taking a new snapshot."

@Test func sanitizedForWirePreservesPerformedAndCurrentState() {
  let cases: [(String, String?)] = [
    ("no", nil),
    ("partial", "text_inserted"),
    ("yes", "submitted"),
  ]
  for (performed, currentState) in cases {
    var details: [String: JSONValue] = ["performed": .string(performed)]
    if let currentState {
      details["currentState"] = .string(currentState)
    }
    let error = AgentRPCError(
      code: .engineError,
      message: "Action failed.",
      hint: performed == "no" ? nil : expectedDoNotRepeatHint,
      details: details
    )
    let sanitized = error.sanitizedForWire()
    #expect(sanitized.details?["performed"] == .string(performed))
    if let currentState {
      #expect(sanitized.details?["currentState"] == .string(currentState))
    } else {
      #expect(sanitized.details?["currentState"] == nil)
    }
  }

  let disabled = AgentRPCError(
    code: .profileDisabled,
    message: "Disabled profile.",
    details: ["performed": .string("partial"), "currentState": .string("text_inserted")]
  ).sanitizedForWire()
  #expect(disabled.code == .profileNotFound)
  #expect(disabled.details == nil)
}
