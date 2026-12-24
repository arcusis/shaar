// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI
import Testing

@testable import ArcusisBrowser
@testable import BrowserCore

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

  @Test func iconsOfImportedSpacesAreInThePicker() {
    let symbols = Set(SymbolCatalog.all.flatMap(\.symbols))
    for (name, symbol) in ArcSpaceLook.symbols {
      #expect(symbols.contains(symbol), "No icon in the picker for: \(name)")
    }
  }

  /// The menu of the Space header lost the name of a Space whose icon is an emoji.
  @MainActor @Test(arguments: ["🌱", "house", CustomSymbolIcon.allCases[0].rawValue])
  func theSpaceHeaderShowsIconAndName(_ symbol: String) throws {
    let label = Label {
      Text("Garden")
    } icon: {
      SymbolImage.forMenu(symbol)
    }
    let menu = Menu {
      Button("Rename") {}
    } label: {
      label
    }
    .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 180, height: 34)
    let host = NSHostingView(rootView: menu)
    host.frame = NSRect(x: 0, y: 0, width: 180, height: 34)
    host.layoutSubtreeIfNeeded()
    let button = try #require(Self.buttons(in: host).first)
    #expect(button.title == "Garden" || button.attributedTitle.string == "Garden")
    #expect((button.image?.size.width ?? 0) > 0)
  }

  @MainActor private static func buttons(in view: NSView) -> [NSButton] {
    [view as? NSButton].compactMap(\.self) + view.subviews.flatMap(buttons)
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
    #expect(
      SymbolCatalog.accessibilityLabel(for: CustomSymbolIcon.starOfDavid.rawValue)
        == "Star of David")
    #expect(
      SymbolCatalog.accessibilityLabel(for: CustomSymbolIcon.israelFlag.rawValue) == "Israeli Flag")
  }

  @Test func faithAndFlagsSearchReturnsVectorIcons() {
    #expect(
      SymbolCatalog.sections(matching: "david").contains {
        $0.name == "Faith" && $0.symbols.contains(CustomSymbolIcon.starOfDavid.rawValue)
      })
    #expect(
      SymbolCatalog.sections(matching: "synagogue").contains {
        $0.name == "Faith" && $0.symbols.contains(CustomSymbolIcon.synagogue.rawValue)
      })
    #expect(
      SymbolCatalog.sections(matching: "church").contains {
        $0.name == "Faith" && $0.symbols.contains(CustomSymbolIcon.church.rawValue)
      })
    #expect(
      SymbolCatalog.sections(matching: "cross").contains {
        $0.name == "Faith" && $0.symbols.contains(CustomSymbolIcon.cross.rawValue)
      })
    #expect(
      SymbolCatalog.sections(matching: "israel").contains {
        $0.name == "Flags" && $0.symbols.contains(CustomSymbolIcon.israelFlag.rawValue)
      })
    for icon in CustomSymbolIcon.allCases {
      let rendered = icon.templateNSImage(pointSize: 16)
      #expect(rendered.isTemplate)
      #expect(rendered.size == NSSize(width: 16, height: 16))
      let rect = CGRect(x: 0, y: 0, width: 24, height: 24)
      #expect(!icon.path(in: rect).isEmpty)
      #expect(icon.fillPath(in: rect) == nil)
      #expect(icon.strokeWidth(for: rect) > 0)
      #expect(!icon.accessibilityLabel.isEmpty)
      #expect(!icon.searchKeywords.isEmpty)
    }
  }

  @MainActor @Test func customSymbolViewsRenderAllIcons() {
    for icon in CustomSymbolIcon.allCases {
      let host = NSHostingView(
        rootView: SymbolImage(symbol: icon.rawValue).frame(width: 24, height: 24))
      host.layoutSubtreeIfNeeded()
      #expect(host.fittingSize.width >= 24)
    }
    let fallbackHost = NSHostingView(
      rootView: SymbolImage(symbol: "★").frame(width: 24, height: 24))
    fallbackHost.layoutSubtreeIfNeeded()
    #expect(fallbackHost.fittingSize.width >= 24)
  }
}
