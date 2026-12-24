// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Foundation
import Testing

/// macOS writes the names below the icons of the disk image itself, in black or in white.
struct InstallerBackgroundTests {
  @Test(arguments: [172, 490])
  func bothNamesCanBeReadInBlackAndInWhite(iconCenter: Int) throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let file = root.appending(path: "Resources/Installer/background.png")
    let picture = try #require(NSBitmapImageRep(data: Data(contentsOf: file)))
    // "Applications" is 75 points wide in the size that the window uses.
    for x in stride(from: iconCenter - 45, through: iconCenter + 45, by: 5) {
      for y in stride(from: 244, through: 260, by: 4) {
        let brightness = Self.luminance(try #require(picture.colorAt(x: x, y: y)))
        #expect((brightness + 0.05) / 0.05 >= 4.5, "black at \(x), \(y)")
        #expect(1.05 / (brightness + 0.05) >= 4.5, "white at \(x), \(y)")
      }
    }
  }

  /// The file is in sRGB. AppKit gives its numbers as they are, but names another color space.
  private static func luminance(_ color: NSColor) -> Double {
    let parts = [color.redComponent, color.greenComponent, color.blueComponent].map {
      $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]
  }
}
