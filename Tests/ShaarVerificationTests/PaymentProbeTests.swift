// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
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
    #expect(cases.first?.captureAfterSeconds == nil)
  }

  @Test func captureCasesDecodeTheirDelay() throws {
    let json = """
      [{"name":"gpay","url":"https://gpay-live-demo.web.app/basic.html","script":"true",
        "click":true,"synthetic":true,"renderSurface":true,"captureAfterSeconds":2.5,
        "settleSeconds":3,"waitSeconds":4}]
      """
    let cases = try JSONDecoder().decode([PaymentProbeCase].self, from: Data(json.utf8))
    #expect(cases.first?.captureAfterSeconds == 2.5)
  }

  @Test func offscreenOriginClearsEveryDisplay() {
    let frame = NSRect(x: 100, y: 100, width: 1200, height: 800)
    let origin = OffscreenWindowCapture.farOrigin(for: frame)
    let moved = NSRect(origin: origin, size: frame.size).insetBy(dx: -3000, dy: -3000)
    #expect(NSScreen.screens.allSatisfy { !$0.frame.intersects(moved) })
  }

  @Test func globalRectFlipsToTheTopLeftOrigin() {
    let height = NSScreen.screens.first?.frame.maxY ?? 0
    let rect = OffscreenWindowCapture.globalRect(
      NSRect(x: -5000, y: -4000, width: 300, height: 200))
    #expect(rect == CGRect(x: -5000, y: height + 3800, width: 300, height: 200))
  }
}
