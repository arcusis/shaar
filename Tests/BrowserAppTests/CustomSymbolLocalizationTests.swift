// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import XCTest

@testable import ArcusisBrowser

final class CustomSymbolLocalizationTests: XCTestCase {
  func testEverySymbolHasASpokenNameAndIsSearchableInBothLanguages() {
    let labels: [CustomSymbolIcon: (english: String, hebrew: String)] = [
      .starOfDavid: ("Star of David", "מגן דוד"),
      .synagogue: ("Synagogue", "בית כנסת"),
      .menorah: ("Menorah", "מנורה"),
      .torah: ("Torah Scroll", "ספר תורה"),
      .church: ("Church", "כנסייה"),
      .cross: ("Cross", "צלב"),
      .orthodoxCross: ("Orthodox Cross", "צלב אורתודוקסי"),
      .mosque: ("Mosque", "מסגד"),
      .crescent: ("Star and Crescent", "כוכב וסהר"),
      .dove: ("Peace Dove", "יונת שלום"),
      .israelFlag: ("Israeli Flag", "דגל ישראל"),
    ]
    XCTAssertEqual(Set(labels.keys), Set(CustomSymbolIcon.allCases))
    for (icon, names) in labels {
      XCTAssertEqual(
        BrowserLocalization.string(names.english, table: "Settings", language: .hebrew),
        names.hebrew)
      let expected =
        BrowserLanguage.currentLaunchLanguage.isRightToLeft ? names.hebrew : names.english
      XCTAssertEqual(icon.accessibilityLabel, expected)
      XCTAssertEqual(SymbolCatalog.accessibilityLabel(for: icon.rawValue), expected)
      for query in [names.english, names.hebrew] {
        let matches = SymbolCatalog.sections(matching: query).flatMap(\.symbols)
        XCTAssertTrue(matches.contains(icon.rawValue), "\(query) should find \(icon.rawValue)")
      }
    }
  }

  func testHebrewKeywordsFindRelatedSymbols() {
    let cases: [(String, CustomSymbolIcon)] = [
      ("חנוכה", .menorah), ("קתדרלה", .church), ("אסלאם", .mosque),
      ("ירח", .crescent), ("ציפור", .dove), ("ירושלים", .israelFlag),
    ]
    for (keyword, icon) in cases {
      let matches = SymbolCatalog.sections(matching: keyword).flatMap(\.symbols)
      XCTAssertTrue(matches.contains(icon.rawValue), keyword)
    }
  }
}
