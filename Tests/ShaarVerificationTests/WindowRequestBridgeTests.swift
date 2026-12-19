// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridgeVerification
import Foundation
import Testing

@Suite struct WindowRequestBridgeTests {
  @Test func sizedRequestsReachTheAppWithTheirBounds() throws {
    let bounds = try #require(
      ARCProbeWindowRequestBounds(NSRect(x: 40, y: 60, width: 360, height: 600), true, true))
    #expect(bounds.contentSize == NSSize(width: 360, height: 600))
    #expect(bounds.hasOrigin && bounds.origin == NSPoint(x: 40, y: 60))
    let unplaced = try #require(
      ARCProbeWindowRequestBounds(NSRect(x: 0, y: 0, width: 360, height: 600), true, false))
    #expect(!unplaced.hasOrigin)
  }

  @Test func requestsWithoutAUsableSizeHaveNoBounds() {
    let sized = NSRect(x: 40, y: 60, width: 360, height: 600)
    #expect(ARCProbeWindowRequestBounds(sized, false, true) == nil)
    #expect(
      ARCProbeWindowRequestBounds(NSRect(x: 0, y: 0, width: 360, height: 0), true, true) == nil)
    #expect(
      ARCProbeWindowRequestBounds(NSRect(x: 0, y: 0, width: -5, height: 600), true, true) == nil)
  }

  @Test func backToTabRequestsNameTheTabAndReason() {
    let payload: [String: Any] = ["schemaVersion": 1, "reason": "pictureInPicture"]
    #expect(
      ARCProbeTabActivationRequestDispatch(payload, true) as? [String: String]
        == ["tabID": "OWNED-TAB", "reason": "pictureInPicture"])
    #expect(ARCProbeTabActivationRequestDispatch(payload, false).isEmpty)
    #expect(ARCProbeTabActivationRequestDispatch(["schemaVersion": 1], true).isEmpty)
    #expect(
      ARCProbeTabActivationRequestDispatch(["schemaVersion": 2, "reason": "x"], true).isEmpty)
  }
}
