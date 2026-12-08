// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Testing

@testable import ArcusisBrowser

struct SymbolCatalogTests {
  @MainActor @Test func symbolSectionsAreVoiceOverHeadings() {
    #expect(SymbolPicker.sectionHeaderTraits == .isHeader)
  }

  @Test func catalogHasUniqueResolvableSymbols() {
    let symbols = SymbolCatalog.all.flatMap(\.symbols)
    #expect(symbols.count >= 350)
    #expect(Set(symbols).count == symbols.count)
    for symbol in symbols {
      #expect(SymbolCatalog.isAvailable(symbol), "Missing symbol: \(symbol)")
    }
  }

  @Test func keywordSearchFindsExpectedSections() {
    #expect(
      SymbolCatalog.sections(matching: "money").contains {
        $0.name == "Money" && $0.symbols.contains("dollarsign.circle")
      })
    #expect(
      SymbolCatalog.sections(matching: "plane").contains {
        $0.name == "Travel" && $0.symbols.contains("airplane")
      })
    #expect(
      SymbolCatalog.sections(matching: "code").contains {
        $0.name == "Devices" && $0.symbols.contains("terminal")
      })
  }

  @Test func symbolAccessibilityLabelsUseReadableWords() {
    #expect(SymbolCatalog.accessibilityLabel(for: "star.fill") == "Star Fill")
    #expect(SymbolCatalog.accessibilityLabel(for: "arrow.up.right") == "Arrow Up Right")
    #expect(SymbolCatalog.accessibilityLabel(for: "✡️") == "Star of David")
    #expect(SymbolCatalog.accessibilityLabel(for: "🇮🇱") == "Flag of Israel")
  }

  @Test func faithAndFlagsSearchReturnsRequestedIcons() {
    #expect(
      SymbolCatalog.sections(matching: "david").contains {
        $0.name == "Faith" && $0.symbols.contains("✡️")
      })
    #expect(
      SymbolCatalog.sections(matching: "synagogue").contains {
        $0.name == "Faith" && $0.symbols.contains("🕍")
      })
    #expect(
      SymbolCatalog.sections(matching: "church").contains {
        $0.name == "Faith" && $0.symbols.contains("⛪")
      })
    #expect(
      SymbolCatalog.sections(matching: "cross").contains {
        $0.name == "Faith" && $0.symbols.contains("✝️")
      })
    #expect(
      SymbolCatalog.sections(matching: "israel").contains {
        $0.name == "Flags" && $0.symbols.contains("🇮🇱")
      })
  }
}
