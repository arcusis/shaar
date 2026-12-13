// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI
import Testing

@testable import ArcusisBrowser

@MainActor
struct SymbolPickerTests {
  @Test func popoverFittingSizeSupportsSixColumnGrid() {
    let host = NSHostingView(rootView: SymbolPicker(symbol: .constant("house")))
    host.layoutSubtreeIfNeeded()

    let size = host.fittingSize
    #expect(size.width == SymbolPicker.popoverSize.width)
    #expect(size.height == SymbolPicker.popoverSize.height)

    // The trailing inset clears overlay scrollbars. A persistent scrollbar also
    // consumes space inside the scroll view before the grid chooses its columns.
    let gutter = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
    let availableGridWidth = size.width - 28 - 12 - gutter
    let sixColumnsWidth: CGFloat = 6 * 36 + 5 * 6
    #expect(availableGridWidth >= sixColumnsWidth)
  }

  @Test func inlinePickerPreservesFlexibleContainerSizing() {
    var selected = "person.fill"
    let binding = Binding(get: { selected }, set: { selected = $0 })
    let host = NSHostingView(rootView: SymbolPicker(symbol: binding, inline: true))
    host.frame = NSRect(x: 0, y: 0, width: 420, height: 260)
    host.layoutSubtreeIfNeeded()

    #expect(host.fittingSize.width < SymbolPicker.popoverSize.width)
    #expect(host.fittingSize.height >= 220)
    #expect(host.bounds.size == CGSize(width: 420, height: 260))
  }
}
