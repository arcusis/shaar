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

  @Test func compositeDrawsTheSheetAtItsOffset() throws {
    func solid(_ width: Int, _ height: Int, _ red: CGFloat) throws -> CGImage {
      let context = try #require(
        CGContext(
          data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      context.setFillColor(CGColor(red: red, green: 0, blue: 1 - red, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: width, height: height))
      return try #require(context.makeImage())
    }
    // A 2x backing: 100x50 points over a 200x100 pixel image, sheet at (10, 5) points.
    let image = try #require(
      OffscreenWindowCapture.composite(
        try solid(200, 100, 0), size: NSSize(width: 100, height: 50),
        layers: [(NSRect(x: 10, y: 5, width: 20, height: 10), try solid(40, 20, 1))]))
    let bitmap = NSBitmapImageRep(cgImage: image)
    #expect(image.width == 200 && image.height == 100)
    // Bitmap rows count from the top: the sheet covers x 20..<60, y 70..<90 there.
    #expect(try #require(bitmap.colorAt(x: 30, y: 80)).redComponent > 0.9)
    #expect(try #require(bitmap.colorAt(x: 5, y: 80)).blueComponent > 0.9)
    #expect(try #require(bitmap.colorAt(x: 30, y: 50)).blueComponent > 0.9)
  }
}
