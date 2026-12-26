// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI
import Testing

@testable import ArcusisBrowser

/// Where the arrow of a folder points. This is read from its picture, because the code does not show
/// that SwiftUI mirrors a turn in Hebrew.
@Suite @MainActor
struct SidebarDisclosureChevronTests {
  enum Side { case left, right, top, bottom }

  @Test(arguments: [(LayoutDirection.leftToRight, Side.right), (.rightToLeft, .left)])
  func aClosedFolderPointsAlongTheReadingDirection(direction: LayoutDirection, side: Side) throws {
    #expect(try Self.tip(of: SidebarDisclosureChevron(isOpen: false), in: direction) == side)
  }

  @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft])
  func anOpenFolderPointsDown(direction: LayoutDirection) throws {
    #expect(try Self.tip(of: SidebarDisclosureChevron(isOpen: true), in: direction) == .bottom)
  }

  /// The side where the two strokes of an arrow meet. Only there the ink at the edge of the picture
  /// is in the middle.
  static func tip(of arrow: some View, in direction: LayoutDirection) throws -> Side? {
    let renderer = ImageRenderer(
      content: arrow.padding(4).foregroundStyle(.black).environment(\.layoutDirection, direction))
    renderer.scale = 8
    let picture = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
    let ink = (0..<picture.pixelsHigh).flatMap { y in
      (0..<picture.pixelsWide).map { (x: $0, y: y) }
    }.filter { picture.colorAt(x: $0.x, y: $0.y)?.alphaComponent ?? 0 > 0.5 }
    let (columns, rows) = (ink.map(\.x), ink.map(\.y))
    let (left, right) = (try #require(columns.min()), try #require(columns.max()))
    let (top, bottom) = (try #require(rows.min()), try #require(rows.max()))
    func isInTheMiddle(_ edge: [Int], of whole: ClosedRange<Int>) -> Bool {
      let middle = (whole.lowerBound + whole.upperBound) / 2
      return edge.allSatisfy { abs($0 - middle) < whole.count / 4 }
    }
    let edges: [(Side, [Int], ClosedRange<Int>)] = [
      (.left, ink.filter { $0.x == left }.map(\.y), top...bottom),
      (.right, ink.filter { $0.x == right }.map(\.y), top...bottom),
      (.top, ink.filter { $0.y == top }.map(\.x), left...right),
      (.bottom, ink.filter { $0.y == bottom }.map(\.x), left...right),
    ]
    let tips = edges.filter { isInTheMiddle($0.1, of: $0.2) }.map(\.0)
    return tips.count == 1 ? tips[0] : nil
  }
}
