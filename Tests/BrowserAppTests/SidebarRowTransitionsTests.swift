// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite struct SidebarRowPhaseTests {
  @Test func aNewRowComesInAndAClosedOneFadesOut() {
    #expect(!SidebarRowPhase(.willAppear, isKept: false).isShown)
    #expect(SidebarRowPhase(.identity, isKept: false).isShown)
    #expect(!SidebarRowPhase(.didDisappear, isKept: false).isShown)
    #expect(!SidebarRowPhase(.didDisappear, isKept: false).isHandedOver)
  }

  @Test(arguments: [false, true]) func aScreenReaderFindsOnlyRowsThatStay(isKept: Bool) {
    #expect(!SidebarRowPhase(.willAppear, isKept: isKept).isLeaving)
    #expect(!SidebarRowPhase(.identity, isKept: isKept).isLeaving)
    #expect(SidebarRowPhase(.didDisappear, isKept: isKept).isLeaving)
  }

  /// Otherwise it would go out here and come in there, like two rows.
  @Test func aMovedRowIsHandedOver() {
    for phase in [TransitionPhase.willAppear, .didDisappear] {
      #expect(SidebarRowPhase(phase, isKept: true).isShown)
      #expect(SidebarRowPhase(phase, isKept: true).isHandedOver)
    }
    #expect(!SidebarRowPhase(.identity, isKept: true).isHandedOver)
  }

  /// To know whether a row is kept takes a look at all rows, and scrolling builds many.
  @Test func aRowThatStaysIsNotLookedUp() {
    func fail() -> Bool {
      Issue.record("The row was looked up")
      return false
    }
    #expect(SidebarRowPhase(.identity, isKept: fail()).isShown)
  }
}

/// A block of 100 pt: one group of 40 pt, and one of 52 pt that begins 44 pt below its top.
@Suite struct SidebarCurtainTests {
  private let first = SidebarRowChanges.Block(offset: 0, height: 100)
  private let second = SidebarRowChanges.Block(offset: 44, height: 100)

  private func lowerEdge(_ block: SidebarRowChanges.Block, openness: CGFloat) -> CGFloat {
    let place = CGRect(x: 0, y: 0, width: 180, height: 40)
    return SidebarCurtain(block: block, openness: openness).path(in: place).boundingRect.maxY
  }

  @Test func aClosedBlockShowsNothing() {
    #expect(lowerEdge(first, openness: 0) == 0)
    #expect(lowerEdge(second, openness: 0) == 0)
  }

  /// The next row has moved by half of the height, and the gap above it stays free.
  @Test func theEdgeStaysAboveTheRowThatMoves() {
    #expect(lowerEdge(first, openness: 0.5) == 50 - SidebarRowGroup.rowSpacing)
    #expect(lowerEdge(second, openness: 0.5) == 50 - SidebarRowGroup.rowSpacing - 44)
    #expect(lowerEdge(second, openness: 0.4) == 0)
  }

  /// Marks that reach over the edge of a row, such as the offer to make a folder, are not cut.
  @Test func anOpenBlockIsNotCutAtAll() {
    let place = CGRect(x: 0, y: 0, width: 180, height: 40)
    let path = SidebarCurtain(block: first, openness: 1).path(in: place)
    #expect(path.boundingRect.contains(place.insetBy(dx: -100, dy: -100)))
  }

  @Test func onlyTheLowerEdgeCuts() {
    let place = CGRect(x: 0, y: 0, width: 180, height: 40)
    let path = SidebarCurtain(block: first, openness: 0.5).path(in: place)
    #expect(path.contains(CGPoint(x: -50, y: -50)))
    #expect(path.contains(CGPoint(x: 230, y: 10)))
    #expect(!path.contains(CGPoint(x: 90, y: 47)))
  }
}
