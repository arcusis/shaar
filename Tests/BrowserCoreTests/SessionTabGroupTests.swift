// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

/// Two Spaces of one profile. The first one has six tabs and two folders.
@Suite final class SessionTabGroupTests {
  private var session: BrowserSession
  private let tabs: [UUID]
  private let home: UUID
  private let other: UUID
  private let travel: UUID
  private let work: UUID

  init() throws {
    var session = BrowserSession.fresh()
    home = session.selectedSpaceID
    tabs = (0..<6).compactMap { session.open(URL(string: "https://\($0).example")!) }
    let travel = session.addFolder(name: "Travel", in: home, section: .today)
    let work = session.addFolder(name: "Work", in: home, section: .pinned)
    let other = session.addSpace(name: "Other", sharingProfile: session.selectedSpace.profileID)
    session.selectSpace(home)
    try session.validate()
    (self.travel, self.work) = (try #require(travel), try #require(work))
    self.other = try #require(other)
    self.session = session
  }

  private func tabs(in space: UUID, folder: UUID? = nil, isPinned: Bool = false) -> [UUID] {
    let space = session.spaces.first { $0.id == space }
    return (space?.tabs ?? []).filter { $0.folderID == folder && $0.isPinned == isPinned }.map(\.id)
  }

  private func move(_ indices: [Int], to destination: TabDestination) throws -> Bool {
    let isMoved = moveTabs(indices.map { tabs[$0] }, to: destination)
    try session.validate()
    #expect(Set(session.spaces.flatMap(\.tabs).map(\.id)) == Set(tabs))
    return isMoved
  }

  private func moveTabs(_ ids: [UUID], to destination: TabDestination) -> Bool {
    session.moveTabs(ids, to: destination)
  }

  private func pick(_ indices: Int...) -> [UUID] { indices.map { tabs[$0] } }

  @Test func goIntoAFolderInTheirOrderAndOutAgain() throws {
    #expect(try move([4, 1, 2], to: .init(folder: .inside(travel))))
    #expect(tabs(in: home, folder: travel) == pick(4, 1, 2))
    #expect(try move([1], to: .init(folder: .outside)))
    #expect(tabs(in: home, folder: travel) == pick(4, 2))
    #expect(tabs(in: home) == pick(0, 3, 5, 1))
  }

  @Test func aFolderAmongThePinnedTabsPins() throws {
    #expect(try move([0, 1], to: .init(folder: .inside(work))))
    #expect(tabs(in: home, folder: work, isPinned: true) == pick(0, 1))
    #expect(try move([0], to: .init(isPinned: false)))
    #expect(tabs(in: home) == pick(2, 3, 4, 5, 0))
  }

  @Test func theIndexCountsWhatStays() throws {
    #expect(try move([0, 5, 1], to: .init(index: 1)))
    #expect(tabs(in: home) == pick(2, 0, 5, 1, 3, 4))
    #expect(try move([4], to: .init(index: 99)))
    #expect(tabs(in: home) == pick(2, 0, 5, 1, 3, 4))
    #expect(try move([0, 1, 2, 3], to: .init(folder: .inside(travel))))
    #expect(try move([3], to: .init(index: 0)))
    #expect(tabs(in: home, folder: travel) == pick(3, 0, 1, 2))
  }

  @Test func anotherSpaceTakesThemOutOfTheirFolder() throws {
    #expect(try move([0, 1], to: .init(folder: .inside(travel))))
    #expect(try move([1, 2, 0], to: .init(space: other)))
    #expect(tabs(in: other) == pick(1, 2, 0))
    #expect(session.selectedSpaceID == home)
  }

  @Test func noneMovesIfOneCannot() throws {
    let added = session.addSpace(name: "Stranger")
    let stranger = try #require(added)
    session.selectSpace(home)
    let before = session
    #expect(!moveTabs([tabs[0], UUID()], to: .init(space: other)))
    #expect(!moveTabs([tabs[0], tabs[0]], to: .init(space: other)))
    #expect(!moveTabs([tabs[0]], to: .init(space: other, folder: .inside(travel))))
    #expect(!moveTabs([tabs[0]], to: .init(space: stranger)))
    #expect(session == before)
  }

  @Test func aClosedFolderStaysClosed() throws {
    session.toggleFolder(travel, in: home)
    #expect(try move([0, 1], to: .init(folder: .inside(travel))))
    #expect(session.selectedSpace.folders.first { $0.id == travel }?.isCollapsed == true)
  }

  @Test func aSplitViewStaysTogetherIfAllOfItMoves() throws {
    session.splitTabs(tabs[0], tabs[1], in: home)
    #expect(try move([0, 1, 2], to: .init(folder: .inside(travel))))
    #expect(session.selectedSpace.splits.map(\.tabIDs) == [pick(0, 1)])
    #expect(try move([1], to: .init(space: other)))
    #expect(session.spaces.flatMap(\.splits).isEmpty)
  }

  @Test func hundredsAreSortedAndNoneIsLost() throws {
    let many = (0..<400).compactMap {
      session.open(URL(string: "https://many.example/\($0)")!, foreground: false)
    }
    let odd = many.enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
    let even = many.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)
    #expect(moveTabs(odd, to: .init(space: other)))
    #expect(moveTabs(even, to: .init(isPinned: true)))
    try session.validate()
    #expect(tabs(in: other) == odd)
    #expect(tabs(in: home, isPinned: true) == even)
    #expect(session.spaces.flatMap(\.tabs).count == 406)
  }
}
