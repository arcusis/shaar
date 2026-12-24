// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// The colours of the History page, made from the tint of the Space.
struct HistoryColors: Equatable {
  let tint: Color
  /// The tint, darker or lighter until it can be read on the page.
  let accent: Color
  let card: Color
  let isDark: Bool

  init(space: BrowserSpace, scheme: ColorScheme) {
    isDark = scheme == .dark
    let rgb = SpaceChromeTint(space: space).rgb
    tint = Color(
      .sRGB, red: Double(rgb.red) / 255, green: Double(rgb.green) / 255,
      blue: Double(rgb.blue) / 255)
    let page = isDark ? 0x1E / 255.0 : 1
    card = Color(.sRGB, white: page)
    accent = Color(nsColor: Self.readable(rgb, on: page))
  }

  private var ink: Color { isDark ? .white : .black }
  var text: Color { ink.opacity(isDark ? 0.9 : 0.87) }
  var secondary: Color { ink.opacity(isDark ? 0.62 : 0.63) }
  var tertiary: Color { ink.opacity(isDark ? 0.55 : 0.57) }
  var line: Color { ink.opacity(isDark ? 0.09 : 0.08) }
  var control: Color { ink.opacity(isDark ? 0.06 : 0.045) }
  var dimmedBar: Color { ink.opacity(0.12) }
  var bar: Color { tint.opacity(isDark ? 0.72 : 0.62) }
  var selection: Color { tint.opacity(isDark ? 0.32 : 0.24) }
  var mark: Color { tint.opacity(isDark ? 0.5 : 0.36) }

  static let contrast = 5.0

  static func readable(_ rgb: SpaceRGBColor, on page: Double) -> NSColor {
    let color = NSColor(
      srgbRed: Double(rgb.red) / 255, green: Double(rgb.green) / 255, blue: Double(rgb.blue) / 255,
      alpha: 1)
    let isDark = page < 0.5
    var brightness = min(1, color.brightnessComponent * (isDark ? 1.21 : 0.71))
    var saturation = min(1, color.saturationComponent * (isDark ? 0.83 : 1.52))
    var result = color
    for _ in 0..<40 {
      result = NSColor(
        colorSpace: .sRGB, hue: color.hueComponent, saturation: saturation,
        brightness: brightness, alpha: 1)
      if contrast(result, NSColor(srgbRed: page, green: page, blue: page, alpha: 1)) >= contrast {
        break
      }
      brightness = isDark ? min(1, brightness + 0.04) : brightness * 0.95
      if isDark { saturation *= 0.94 }
    }
    return result
  }

  static func contrast(_ one: NSColor, _ other: NSColor) -> Double {
    let (light, dark) = (
      max(luminance(one), luminance(other)), min(luminance(one), luminance(other))
    )
    return (light + 0.05) / (dark + 0.05)
  }

  private static func luminance(_ color: NSColor) -> Double {
    func linear(_ value: Double) -> Double {
      value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent)
      + 0.0722 * linear(color.blueComponent)
  }
}
