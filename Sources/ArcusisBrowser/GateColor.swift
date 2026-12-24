// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// A color of the picture that can be mixed with another one.
struct GateColor: Equatable {
  var channels: SIMD3<Double>

  init(_ hex: UInt32) {
    channels =
      SIMD3(
        Double(hex >> 16 & 0xFF), Double(hex >> 8 & 0xFF), Double(hex & 0xFF)) / 255
  }

  init(channels: SIMD3<Double>) { self.channels = channels }

  func mixed(with other: GateColor, _ part: Double) -> GateColor {
    GateColor(channels: channels + (other.channels - channels) * part)
  }

  func opacity(_ value: Double) -> Color {
    Color(.sRGB, red: channels.x, green: channels.y, blue: channels.z, opacity: value)
  }

  var color: Color { opacity(1) }

  static let night = GateColor(0x123F37)
  static let shade = GateColor(0x0B2B27)
  static let sun = GateColor(0xFFF3CF)
  static let glint = GateColor(0xFFF8DC)
}

/// The colors of the picture by day and by night.
struct GatePalette: Equatable {
  let isNight: Bool

  // From the outside to the light.
  static let faces: [GateColor] = [
    GateColor(0x184742), GateColor(0x2B6240), GateColor(0x419630), GateColor(0x83AD63),
  ]
  static let reveals: [GateColor] = [
    GateColor(0x24564B), GateColor(0x3F7D3E), GateColor(0x6DA04C), GateColor(0xD6DCBE),
  ]
  static let rim = GateColor(0x12382F)
  static let joint = GateColor(0xD6E2B2)
  static let socket = GateColor(0x0F332D)

  /// The day one, or the night one.
  func pick(_ day: UInt32, _ night: UInt32) -> GateColor { GateColor(isNight ? night : day) }

  func pick(_ day: Double, _ night: Double) -> Double { isNight ? night : day }

  var grass: [GateColor] {
    let day: [UInt32] = [0x2F6B45, 0x1F5243, 0xA9C163, 0x6F9A4A]
    let night: [UInt32] = [0x1C4A3F, 0x12352D, 0x2A5F50]
    return (isNight ? night : day).map(GateColor.init)
  }

  var tufts: [GateColor] {
    let day: [UInt32] = [0x6C9548, 0x8BB058, 0x5B8644]
    let night: [UInt32] = [0x1D483D, 0x275A4B, 0x183D34]
    return (isNight ? night : day).map(GateColor.init)
  }
}

/// The same numbers every time, so that no blade of grass moves between two frames.
struct GateNumbers {
  private var seed: Int

  init(seed: Int) { self.seed = seed }

  mutating func next() -> Double {
    seed = seed * 16_807 % 2_147_483_647
    return Double(seed) / 2_147_483_647
  }

  mutating func pick(_ colors: [GateColor]) -> GateColor {
    colors[Int(next() * Double(colors.count))]
  }
}
