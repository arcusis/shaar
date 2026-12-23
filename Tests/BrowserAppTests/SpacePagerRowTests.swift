// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import ArcusisBrowser

@Suite
struct SpacePagerRowTests {
  private let ids = (0..<30).map { _ in UUID() }

  /// The numbers of the Spaces that are built, by their place seen from the one in front.
  private func shown(_ row: SpacePagerRow) -> [Int: Int] {
    Dictionary(
      uniqueKeysWithValues: row.pages.map {
        ($0.place - row.frontPlace, ids.firstIndex(of: $0.id)!)
      })
  }

  private func row(at index: Int) -> SpacePagerRow {
    var row = SpacePagerRow()
    row.update(ids: ids, front: ids[index], passed: 0)
    return row
  }

  @Test func theFrontAndItsNeighboursAreBuilt() {
    #expect(shown(row(at: 0)) == [0: 0, 1: 1])
    #expect(shown(row(at: 9)) == [-1: 8, 0: 9, 1: 10])
    #expect(shown(row(at: 29)) == [-1: 28, 0: 29])
  }

  @Test(arguments: [(3, 20), (20, 3), (4, 6), (6, 4)])
  func aFarSpaceComesInRightBesideTheFront(from: Int, to: Int) {
    var row = row(at: from)
    let start = row.frontPlace
    row.update(ids: ids, front: ids[to], passed: 0)
    let step = (to - from).signum()
    #expect(row.frontPlace == start + step)
    #expect(shown(row) == [-step: from, 0: to, step: to + step])
    // The next swipe finds the real neighbours.
    row.beginSwipe()
    row.update(ids: ids, front: ids[to], passed: 0)
    #expect(shown(row) == [-1: to - 1, 0: to, 1: to + 1])
  }

  @Test func aNeighbourKeepsItsPlace() {
    var row = row(at: 9)
    let place = row.pages.first { $0.id == ids[10] }?.place
    row.update(ids: ids, front: ids[10], passed: 0)
    #expect(row.frontPlace == place)
    #expect(shown(row) == [-1: 9, 0: 10, 1: 11])
  }

  @Test func aLongSwipeBuildsWhatItPasses() {
    var row = row(at: 9)
    row.beginSwipe()
    row.update(ids: ids, front: ids[9], passed: 2)
    #expect(shown(row) == [0: 9, 1: 10, 2: 11, 3: 12])
    let place = row.pages.first { $0.id == ids[12] }?.place
    row.endSwipe(switches: true)
    // They stay while the row comes to rest, also when something else is drawn.
    for _ in 1...2 {
      row.update(ids: ids, front: ids[12], passed: 0)
      #expect(row.frontPlace == place)
      #expect(shown(row) == [-3: 9, -2: 10, -1: 11, 0: 12, 1: 13])
    }
  }

  /// The row slides back from Space 11, in view when the fingers left it.
  @Test(arguments: [9, 10])
  func aSwipeThatGoesBackKeepsWhatIsInView(end: Int) {
    var row = row(at: 9)
    row.beginSwipe()
    row.update(ids: ids, front: ids[9], passed: 2)
    row.endSwipe(switches: end != 9)
    for _ in 1...2 {
      row.update(ids: ids, front: ids[end], passed: 0)
      #expect(Set(shown(row).values).isSuperset(of: [9, 10, 11, 12]))
    }
    row.beginSwipe()
    row.update(ids: ids, front: ids[end], passed: 0)
    #expect(row.pages.count == 3)
  }

  @Test func aClosedSpaceLeavesNoPage() {
    var row = row(at: 9)
    var left = ids
    left.remove(at: 9)
    row.update(ids: left, front: left[9], passed: 0)
    #expect(row.pages.map(\.id) == Array(left[8...10]))
  }

  @Test @MainActor func aSwipeThatIsGivenUpLeavesAFarSwitchOneStepLong() {
    let store = BrowserStore(session: .fresh())
    let pager = SpacePagerState()
    let front = store.session.selectedSpaceID
    let ids = [front] + ids
    _ = pager.pages(among: ids, front: front)
    pager.begin()
    pager.finish(store: store, cancelled: true)
    let row = pager.pages(among: ids, front: ids[20])
    #expect(row.frontPlace == 1)
    #expect(Set(row.pages.map(\.id)) == [front, ids[20], ids[21]])
  }
}
