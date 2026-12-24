// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import CoreText
import Testing

@testable import ArcusisBrowser

@Suite @MainActor struct BrandFontTests {
  @Test func usesArcusisSansWithTheWantedWeight() throws {
    let font = BrandFont.nsFont(size: 40, weight: 570)
    #expect(font.familyName == "Arcusis Sans")
    #expect(font.pointSize == 40)
    let variation = try #require(CTFontCopyVariation(font as CTFont) as? [Int: Double])
    #expect(variation == [0x7767_6874: 570])
  }

  @Test(arguments: ["A gateway to your web.", "שער לאינטרנט שלכם."])
  func drawsEnglishAndHebrewWithoutAnotherFont(text: String) {
    let font = BrandFont.nsFont(size: 40, weight: 620)
    let characters = Array(text.utf16)
    var glyphs = [CGGlyph](repeating: 0, count: characters.count)
    #expect(CTFontGetGlyphsForCharacters(font as CTFont, characters, &glyphs, characters.count))
  }

  @Test func fallsBackToTheSystemFontWhenTheFileIsMissing() {
    let missing = BrandFont.descriptor(in: URL(filePath: "/nowhere/ArcusisSans.ttf"))
    #expect(missing == nil)
    let font = BrandFont.nsFont(size: 40, weight: 570, descriptor: missing)
    #expect(font == .systemFont(ofSize: 40, weight: .semibold))
  }
}
