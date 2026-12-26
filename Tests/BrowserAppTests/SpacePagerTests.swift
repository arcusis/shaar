// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreGraphics
import Testing

@testable import ArcusisBrowser

@Suite
struct SpacePagerTests {
  @Test func snapUsesDistanceVelocityAndBounds() {
    #expect(
      SpacePagerDecision.targetIndex(index: 1, count: 3, offset: -60, velocity: 0, width: 100) == 2)
    #expect(
      SpacePagerDecision.targetIndex(index: 1, count: 3, offset: -20, velocity: -300, width: 100)
        == 2)
    #expect(
      SpacePagerDecision.targetIndex(index: 1, count: 3, offset: 20, velocity: 0, width: 100) == 1)
    #expect(
      SpacePagerDecision.targetIndex(index: 0, count: 3, offset: 100, velocity: 500, width: 100)
        == 0)
    #expect(
      SpacePagerDecision.targetIndex(index: 2, count: 3, offset: -200, velocity: -500, width: 100)
        == 2)
  }

  @Test func extremeDragVelocityClampsBeforeIntegerConversion() {
    #expect(
      SpacePagerDecision.targetIndex(
        index: 1, count: 3, offset: 0, velocity: .greatestFiniteMagnitude, width: 100) == 0)
    #expect(
      SpacePagerDecision.targetIndex(
        index: 1, count: 3, offset: 0, velocity: -.greatestFiniteMagnitude, width: 100) == 2)
  }

  /// A row that is 40 pt on its way to the next Space has 60 pt left, against the reading direction.
  @Test func theRowGoesOnWithTheSpeedOfTheFingers() {
    #expect(SpacePagerDecision.settlingStart(velocity: -600, distance: -60) == 10)
    #expect(SpacePagerDecision.settlingStart(velocity: 0, distance: -60) == 0)
    #expect(
      SpacePagerDecision.settlingStart(velocity: 300, distance: -60) == -5,
      "The fingers went back at the end")
  }

  @Test func aHardSwipeDoesNotShootPastTheSpace() {
    for velocity in [-50_000, -CGFloat.greatestFiniteMagnitude] {
      #expect(SpacePagerDecision.settlingStart(velocity: velocity, distance: -60) == 18)
    }
    #expect(SpacePagerDecision.settlingStart(velocity: -.infinity, distance: -60) == 0)
    #expect(SpacePagerDecision.settlingStart(velocity: -600, distance: 0) == 0)
  }

  @Test func rubberBandResistsBeyondEdges() {
    #expect(SpacePagerDecision.rubberBand(50, index: 1, count: 3, width: 100) == 50)
    let first = SpacePagerDecision.rubberBand(100, index: 0, count: 3, width: 100)
    let last = SpacePagerDecision.rubberBand(-100, index: 2, count: 3, width: 100)
    #expect(first > 0 && first < 100)
    #expect(last == -first)
  }
}
