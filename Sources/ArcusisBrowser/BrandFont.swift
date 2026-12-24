// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import CoreText
import SwiftUI

/// Arcusis Sans, read from the app bundle without registering it for the whole process.
/// Text falls back to the system font when the file cannot be read.
@MainActor
enum BrandFont {
  static let bundledFile: URL? = {
    let bundled = Bundle.main.url(
      forResource: "ArcusisSans", withExtension: "ttf", subdirectory: "Fonts")
    return bundled ?? URL(filePath: "Resources/Fonts/ArcusisSans.ttf")
  }()

  private static let weightAxis = 0x7767_6874  // "wght"
  private static let bundledDescriptor = descriptor(in: bundledFile)

  /// `weight` is a value on the font's own scale, 300 to 900.
  static func font(size: CGFloat, weight: CGFloat) -> Font {
    Font(nsFont(size: size, weight: weight))
  }

  static func nsFont(size: CGFloat, weight: CGFloat) -> NSFont {
    nsFont(size: size, weight: weight, descriptor: bundledDescriptor)
  }

  static func nsFont(size: CGFloat, weight: CGFloat, descriptor: CTFontDescriptor?) -> NSFont {
    guard let descriptor else {
      return .systemFont(ofSize: size, weight: weight < 500 ? .regular : .semibold)
    }
    let weighted = CTFontDescriptorCreateCopyWithVariation(
      descriptor, weightAxis as CFNumber, weight)
    return CTFontCreateWithFontDescriptor(weighted, size, nil) as NSFont
  }

  static func descriptor(in file: URL?) -> CTFontDescriptor? {
    guard let file else { return nil }
    let found = CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor]
    return found?.first
  }
}
