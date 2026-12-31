// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import BrowserTestSupport
import Foundation
import Testing

@testable import ArcusisBrowser

@MainActor @Suite struct HistoryPageModelTests {
  private let profile = UUID()
  private let source = HistorySourceFixture()

  private func model(undo: Duration = .seconds(60)) -> HistoryPageModel {
    HistoryPageModel(
      source: source, profileID: profile, calendar: HistorySourceFixture.calendar,
      delays: .init(typing: .zero, counting: .zero, undo: undo, changes: .zero),
      now: { HistorySourceFixture.now })
  }

  private func opened(undo: Duration = .seconds(60)) async throws -> HistoryPageModel {
    let model = model(undo: undo)
    model.open()
    try #require(await eventually { model.hasAnswer })
    return model
  }

  @Test func oneAddressIsListedOnceOnEachVisitedDayAcrossLoads() async throws {
    let address = "https://again.example/"
    source.visit(address, daysAgo: 0, minute: 600)
    source.visit(address, daysAgo: 0, minute: 620)
    source.visit(address, daysAgo: 1)
    source.visitsOfAnAnswer = 1
    let model = try await opened()
    #expect(model.pages.count == 1 && model.hasOlderPages)
    model.loadOlder()
    try #require(await eventually { !model.hasOlderPages })
    #expect(
      model.pages.map(\.id.day) == [
        HistorySourceFixture.day(ago: 0), HistorySourceFixture.day(ago: 1),
      ])
    #expect(model.pages.map(\.id.address) == [address, address])
    model.deleteDay(HistorySourceFixture.day(ago: 1))
    #expect(model.pages.map(\.id.day) == [HistorySourceFixture.day(ago: 0)])
    model.undoDeletion()
    #expect(model.pages.count == 2)
  }

  @Test func pendingListBarsAndUndoDoNotKeepThePageAlive() async throws {
    source.visit("https://a.test/", daysAgo: 0)
    weak var released: HistoryPageModel?
    var page: HistoryPageModel? = try await opened()
    released = page
    source.holdsCounts = true
    source.isWaiting = true
    defer {
      source.holdsCounts = false
      source.isWaiting = false
    }
    page?.countBars(since: HistorySourceFixture.day(ago: 30))
    page?.search("test")
    page?.delete(.page("https://a.test/"))
    try #require(await eventually { source.questions.count == 2 && !source.counts.isEmpty })
    page = nil
    #expect(released == nil)
  }

  @Test func closeCommitsUndoOnceAndIgnoresOutstandingResults() async throws {
    let store = BrowserStore()
    store.historyCommands = HistoryCommands(makeSource: { source }, clear: {}, showSettings: {})
    source.isWaiting = true
    defer { source.isWaiting = false }
    store.showHistory()
    let page = try #require(store.historyPage)
    try #require(await eventually { !source.questions.isEmpty })
    page.delete(.page("https://a.test/"))
    store.closeHistoryPage()
    page.close()
    source.isWaiting = false
    await Task.yield()
    #expect(store.historyPage == nil && !page.hasAnswer)
    #expect(source.deletions == [.page("https://a.test/")])
    #expect(source.questions.count == 1)
  }

  @Test func olderPagesFollowWhenTheListReachesThem() async throws {
    source.visit("https://new.test/", daysAgo: 0)
    source.visit("https://old.test/", daysAgo: 40)
    source.visitsOfAnAnswer = 1
    let model = try await opened()
    #expect(model.pages.map(\.id.address) == ["https://new.test/"] && model.hasOlderPages)

    model.loadOlder()
    try #require(await eventually { !model.hasOlderPages })
    #expect(model.pages.map(\.id.address) == ["https://new.test/", "https://old.test/"])
  }

  @Test func aVisitWhileOlderPagesLoadLosesNeither() async throws {
    source.visit("https://new.test/", daysAgo: 0)
    source.visit("https://old.test/", daysAgo: 40)
    source.visitsOfAnAnswer = 1
    let model = try await opened()
    source.isWaiting = true
    model.loadOlder()
    try #require(await eventually { source.questions.count == 2 })
    source.visitsOfAnAnswer = nil
    source.visit("https://newest.test/", daysAgo: 0, minute: 700)
    model.historyChanged()
    source.isWaiting = false
    try #require(await eventually { model.pages.count == 3 })
    #expect(!model.hasOlderPages)
  }

  @Test func aVisitWhileASearchLoadsLeavesTheWholeSearch() async throws {
    source.visit("https://new.test/", daysAgo: 0)
    source.visit("https://old.test/", daysAgo: 40)
    source.visitsOfAnAnswer = 1
    let model = try await opened()
    source.isWaiting = true
    model.search("old.test")
    try #require(await eventually { source.questions.count == 2 })
    model.historyChanged()
    source.isWaiting = false
    try #require(await eventually { source.questions.count == 3 })
    try #require(await eventually { model.pages.map(\.id.address) == ["https://old.test/"] })
    #expect(source.questions[1].after == nil && !model.hasOlderPages)
  }

  /// The engine ends the older of two searches. The list of before stays until the new one is here.
  @Test func aStoppedSearchIsNoFailureAndClearsNothing() async throws {
    source.visit("https://a.test/", daysAgo: 0)
    let model = try await opened()
    source.failure = CancellationError()
    model.search("a")
    try #require(await eventually { source.questions.count == 2 })
    try await Task.sleep(for: .milliseconds(50))
    #expect(model.failure == nil && model.pages.count == 1)
  }

  @Test func aFailureIsShownAndTheNextAnswerEndsIt() async throws {
    source.failure = LibraryDataError.invalidHistory
    let model = try await opened()
    #expect(model.failure == .loading)
    source.failure = nil
    model.open()
    try #require(await eventually { model.failure == nil })
  }

  @Test func aDeletedPageComesBackWithUndo() async throws {
    source.visit("https://a.test/", daysAgo: 0)
    let model = try await opened()
    model.delete(.page("https://a.test/"))
    #expect(model.isEmpty && model.undoable != nil)
    model.undoDeletion()
    #expect(model.pages.count == 1 && model.undoable == nil && source.deletions.isEmpty)
  }

  @Test func theEngineDeletesWhenTheNoteGoesAway() async throws {
    source.visit("https://a.test/", daysAgo: 0)
    let model = try await opened(undo: .milliseconds(20))
    model.delete(.page("https://a.test/"))
    #expect(source.deletions.isEmpty)
    try #require(await eventually { source.deletions == [.page("https://a.test/")] })
    #expect(model.isEmpty && model.undoable == nil)
  }

  @Test func aSecondDeletionEndsTheUndoOfTheFirst() async throws {
    for name in ["a", "b", "c"] { source.visit("https://\(name).test/", daysAgo: 0) }
    let model = try await opened()
    model.delete(.page("https://a.test/"))
    model.delete(.website("b.test"))
    #expect(model.pages.map(\.id.address) == ["https://c.test/"])
    try #require(await eventually { source.deletions == [.page("https://a.test/")] })
    #expect(model.undoable == .website("b.test"))
  }

  @Test func aDeletionThatFailsBringsThePagesBack() async throws {
    source.visit("https://a.test/", daysAgo: 0)
    source.deletionFailure = LibraryDataError.invalidHistory
    let model = try await opened()
    model.deleteForGood(.website("a.test"))
    try #require(await eventually { model.failure == .deleting })
    #expect(model.pages.count == 1)
  }

  /// The engine can have deleted pages before the rest failed. The list must not show them again.
  @Test func afterAFailureTheListShowsWhatIsReallyLeft() async throws {
    source.visit("https://a.test/", daysAgo: 0)
    source.visit("https://b.test/", daysAgo: 0)
    source.deletionFailure = LibraryDataError.invalidHistory
    let model = try await opened()
    source.visits.removeAll { $0.address == "https://a.test/" }
    model.deleteForGood(.website("a.test"))
    try #require(await eventually { model.pages.map(\.id.address) == ["https://b.test/"] })
    #expect(model.failure == .deleting)

    model.historyChanged()
    let asked = source.questions.count
    try #require(await eventually { source.questions.count > asked })
    #expect(model.failure == .deleting)
    model.show(day: HistorySourceFixture.day(ago: 0))
    try #require(await eventually { model.failure == nil })
  }

  /// Otherwise the pages of the next day stand under the name of the deleted one.
  @Test func afterTheShownDayIsDeletedTheNextOlderOneIsShown() async throws {
    for daysAgo in 0...2 { source.visit("https://a.test/\(daysAgo)", daysAgo: daysAgo) }
    let model = try await opened()
    let days = (0...2).map(HistorySourceFixture.day(ago:))
    model.topDay = days[1]
    model.deleteDay(model.shownDay)
    #expect(model.shownDay == days[2])
    model.undoDeletion()
    #expect(model.shownDay == days[1])

    model.topDay = days[2]
    model.deleteDay(model.shownDay)
    #expect(model.shownDay == days[1])
  }

  @Test func theDeletedDayLosesItsBar() async throws {
    source.visit("https://a.test/", daysAgo: 0)
    source.visit("https://b.test/", daysAgo: 1)
    let model = try await opened(undo: .zero)
    model.countBars(since: HistorySourceFixture.day(ago: 364))
    try #require(await eventually { model.pagesOfDays.count == 2 })
    model.deleteDay(HistorySourceFixture.day(ago: 1))
    try #require(await eventually { model.pagesOfDays == [HistorySourceFixture.day(ago: 0): 1] })
  }

  @Test func clearingTheHistoryCountsEveryDayAgain() async throws {
    source.visit("https://a.test/", daysAgo: 0)
    source.visit("https://b.test/", daysAgo: 200)
    let model = try await opened()
    model.countBars(since: HistorySourceFixture.day(ago: 364))
    try #require(await eventually { model.pagesOfDays.count == 2 })
    model.historyClearing()
    source.visits = []
    model.historyChanged()
    try #require(await eventually { model.pagesOfDays.isEmpty && model.isEmpty })
  }

  /// One count goes through the whole history, and a list that is asked for meanwhile waits.
  @Test func theBarsAreCountedInPartsAndAfterTheList() async throws {
    source.visit("https://a.test/", daysAgo: 300)
    let model = model()
    model.countBars(since: HistorySourceFixture.day(ago: 364))
    #expect(source.counts.isEmpty)
    model.open()
    try #require(await eventually { model.pagesOfDays == [HistorySourceFixture.day(ago: 300): 1] })
    try #require(
      await eventually { source.counts.last?.after == HistorySourceFixture.day(ago: 364) })
    #expect(source.counts.count == 4)
    #expect(zip(source.counts, source.counts.dropFirst()).allSatisfy { $0.after == $1.before })
    #expect(source.counts.allSatisfy { $0.asker != source.questions.first?.asker })
  }

  @Test func theNumberOfResultsComesFromTheEngineOnlyIfThereAreMore() async throws {
    source.visit("https://a.test/1", daysAgo: 0)
    source.visit("https://a.test/2", daysAgo: 9)
    let model = try await opened()
    model.search("a.test")
    try #require(await eventually { model.found != nil })
    #expect(model.found?.pages == 2 && model.found?.days == 2 && source.counts.isEmpty)

    source.visitsOfAnAnswer = 1
    model.search("a.test/")
    try #require(await eventually { model.hasOlderPages && model.found != nil })
    #expect(model.found?.pages == 2 && model.found?.since == HistorySourceFixture.day(ago: 9))
  }

  /// Until the answer is here, the list is still the one of before.
  @Test func aSearchHasNoNumberBeforeItsAnswer() async throws {
    source.visit("https://a.test/", daysAgo: 0)
    source.visit("https://b.test/", daysAgo: 1)
    let model = try await opened()
    model.search("b.test")
    #expect(model.found == nil && model.foundDays == [])
    try #require(await eventually { model.found != nil })
    #expect(model.found?.pages == 1 && model.foundDays == [HistorySourceFixture.day(ago: 1)])
  }

  @Test func aDayOrATypedTimeBeginsTheListThere() async throws {
    source.visit("https://today.test/", daysAgo: 0)
    source.visit("https://spring.test/", daysAgo: 230)
    let model = try await opened()
    model.search("last spring")
    let spring = try #require(model.typedTime)
    model.show(spring)
    try #require(await eventually { model.pages.map(\.id.address) == ["https://spring.test/"] })
    #expect(model.filter.search.isEmpty)

    model.show(day: HistorySourceFixture.day(ago: 0))
    try #require(await eventually { model.pages.count == 2 })
  }

  @Test func theKeysGoFromRowToRowAndDeletingChoosesTheNext() async throws {
    source.visit("https://a.test/", daysAgo: 0, minute: 700)
    source.visit("https://b.test/", daysAgo: 0, minute: 600)
    source.visit("https://c.test/", daysAgo: 3)
    let model = try await opened()
    model.select(by: 1)
    #expect(model.selectedPage?.id.address == "https://a.test/")
    model.select(by: 1)
    model.deletePage(try #require(model.selectedPage))
    #expect(model.selectedPage?.id.address == "https://c.test/")
    model.select(by: 5)
    model.deletePage(try #require(model.selectedPage))
    #expect(model.selectedPage?.id.address == "https://a.test/")
  }

  @Test func escapeClearsTheSearchAndThenTheFilters() async throws {
    source.visit("https://a.test/", daysAgo: 0)
    let model = try await opened()
    model.show(website: "a.test")
    model.search("a")
    try #require(await eventually { model.selectedPage != nil })
    #expect(model.clearSearchOrFilters() && model.filter.website == "a.test")
    #expect(model.filter.search.isEmpty)
    #expect(model.clearSearchOrFilters() && model.filter.website == nil)
    #expect(!model.clearSearchOrFilters())
  }

  @Test func anotherProfileStartsAnew() async throws {
    source.visit("https://a.test/", daysAgo: 0)
    let model = try await opened()
    model.delete(.page("https://a.test/"))
    model.show(spaceID: UUID())
    let other = UUID()
    model.show(profileID: other)
    try #require(await eventually { source.questions.last?.filter.profileID == other })
    #expect(model.filter.spaceID == nil && model.undoable == nil)
    try #require(await eventually { source.deletions.count == 1 })
    #expect(source.deletedFrom == [profile])
  }
}
