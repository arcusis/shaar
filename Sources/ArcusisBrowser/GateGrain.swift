// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreGraphics
import SwiftUI

/// The paper grain of the brand pictures, for the parts that are drawn. One dot is one pixel.
struct GateGrain {
  static let side = 220
  static let tile = makeTile()

  let pixelsPerPoint: Double

  func draw(on path: Path, strength: Double, in context: GraphicsContext) {
    guard let tile = Self.tile else { return }
    var paper = context
    paper.blendMode = .overlay
    paper.opacity = strength
    let image = Image(decorative: tile, scale: pixelsPerPoint)
    paper.fill(path, with: .tiledImage(image), style: FillStyle(eoFill: true))
  }

  private static func makeTile() -> CGImage? {
    var seed = 11
    var bytes: [UInt8] = []
    bytes.reserveCapacity(side * side * 4)
    for _ in 0..<side * side {
      seed = seed * 16_807 % 2_147_483_647
      let strength = UInt8((seed >> 9) % 64)
      // The color is stored multiplied by its opacity.
      let white: UInt8 = seed % 2 == 1 ? strength : 0
      bytes += [white, white, white, strength]
    }
    guard let provider = CGDataProvider(data: Data(bytes) as CFData),
      let space = CGColorSpace(name: CGColorSpace.sRGB)
    else { return nil }
    return CGImage(
      width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
      space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
  }
}
