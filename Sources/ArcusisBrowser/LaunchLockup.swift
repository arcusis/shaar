// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

/// Seconds after the start of the launch animation. The words have left before the browser appears.
struct LaunchTimeline {
  let wordsLeave: Double
  let wordsLeaveDuration: Double
  let browserAppears: Double

  static let normal = LaunchTimeline(
    wordsLeave: 7.95, wordsLeaveDuration: 0.5, browserAppears: 8.6)
  static let reducedMotion = LaunchTimeline(
    wordsLeave: 1.7, wordsLeaveDuration: 0.3, browserAppears: 2.0)

  static func current(reduceMotion: Bool) -> LaunchTimeline {
    reduceMotion ? reducedMotion : normal
  }
}

/// The icon, the name and the line below it, drawn for one moment of the launch animation.
struct LaunchLockup: View {
  let elapsed: Double
  let displaySize: CGSize
  let language: BrowserLanguage
  let reduceMotion: Bool

  private static let icon: NSImage = {
    let bundled = Bundle.main.url(forResource: "Shaar", withExtension: "icns")
    let preview = URL(filePath: "Resources/Branding/Shaar.icns")
    return NSImage(contentsOf: bundled ?? preview) ?? NSImage()
  }()

  /// Sizes are drawn for a display of 1440 by 810 points and grow with it.
  static func scale(for display: CGSize) -> CGFloat {
    min(1.7, max(0.8, min(display.width / 1440, display.height / 810)))
  }

  var body: some View {
    let scale = Self.scale(for: displaySize)
    VStack(spacing: 14 * scale) {
      HStack(spacing: 20 * scale) {
        Image(nsImage: Self.icon)
          .resizable()
          .interpolation(.high)
          .frame(width: 128 * scale, height: 128 * scale)
          .opacity(entrance(at: 4.0))
          .accessibilityHidden(true)
        name(size: 132 * scale)
          .padding(.horizontal, 6 * scale)
          .mask { opening }
      }
      line(size: 27 * scale)
        .opacity(entrance(at: 5.0))
    }
    .foregroundStyle(.white)
    .opacity(1 - leaving)
    .environment(\.layoutDirection, language.isRightToLeft ? .rightToLeft : .leftToRight)
  }

  private func name(size: CGFloat) -> some View {
    Text(verbatim: "שער")
      .font(BrandFont.font(size: size, weight: 620))
      .tracking(-0.012 * size)
      .fixedSize()
      .frame(height: 1.08 * size)
  }

  private func line(size: CGFloat) -> some View {
    Text(
      verbatim: BrowserLocalization.string(
        "A gateway to your web.", table: "Settings", language: language)
    )
    .font(BrandFont.font(size: size, weight: 400))
    .fixedSize()
    .frame(height: 1.6 * size)
  }

  /// A soft edge that moves away from the icon and uncovers the name in reading direction.
  /// SwiftUI mirrors the gradient in Hebrew.
  private var opening: some View {
    let progress = reduceMotion ? 1 : LaunchEasing.easeInOutCubic((elapsed - 4.2) / 1.1)
    let edge = progress * 1.3
    return LinearGradient(
      colors: [.black, .clear],
      startPoint: UnitPoint(x: edge - 0.3, y: 0.5),
      endPoint: UnitPoint(x: edge, y: 0.5))
  }

  private func entrance(at start: Double) -> Double {
    reduceMotion ? 1 : LaunchEasing.easeOutCubic((elapsed - start) / 0.8)
  }

  private var leaving: Double {
    let timeline = LaunchTimeline.current(reduceMotion: reduceMotion)
    return LaunchEasing.easeInOutCubic(
      (elapsed - timeline.wordsLeave) / timeline.wordsLeaveDuration)
  }
}
