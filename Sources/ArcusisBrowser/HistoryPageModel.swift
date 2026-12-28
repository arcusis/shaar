// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Observation

/// What the History page of one window shows, and what it does with it.
@MainActor @Observable
final class HistoryPageModel {
  private(set) var filter: HistoryFilter
  private(set) var days: [HistoryDay] = []
  /// How many pages each day of the bars and the calendar has, by its first moment.
  private(set) var pagesOfDays: [Date: Int] = [:]
  /// The same for the current search. Nil without a search, and until they are counted.
  private(set) var foundOnDays: [Date: Int]?
  /// The websites of the loaded pages, the most visited first.
  private(set) var websites: [String] = []
  private(set) var oldest: Date?
  /// False until the first answer, which may be an empty history.
  private(set) var hasAnswer = false
  private(set) var failure: Failure?
  /// Nothing newer than this is listed. Nil for the newest page.
  private(set) var before: Date?
  /// What the note offers to bring back.
  private(set) var undoable: HistoryDeletion?
  var selection: HistoryDayPage.ID?
  /// The day at the top of the list.
  var topDay: Date?

  /// Goes up when the list begins anew, and then it is shown from its top.
  private(set) var listNumber = 0
  /// Goes up when somebody wants to search.
  private(set) var searchRequest = 0

  enum Failure { case loading, deleting }
  enum EmptyReason { case noHistory, noResults, nothingOlder }

  @ObservationIgnored private let source: any HistorySource
  let calendar: Calendar
  @ObservationIgnored private let now: () -> Date
  @ObservationIgnored private let delays: Delays
  @ObservationIgnored private let id = UUID().uuidString
  @ObservationIgnored private var visits: [HistoryVisit] = []
  /// What the listed pages were found for. The next answer changes it.
  private var listedSearch = ""
  @ObservationIgnored private var closedTabs: [ArchivedTab] = []
  /// What the list waits for.
  @ObservationIgnored private var loading: Loading?
  @ObservationIgnored private var needsRefresh = false
  /// Older pages than this are not loaded. Nil if everything is.
  @ObservationIgnored private var olderBefore: Date?
  @ObservationIgnored private var listTask: Task<Void, Never>?
  @ObservationIgnored private var barsTask: Task<Void, Never>?
  @ObservationIgnored private var undoTask: Task<Void, Never>?
  /// Taken from the list, but the engine has not confirmed it yet.
  @ObservationIgnored private var deleting: [HistoryDeletion] = []

  struct Delays {
    var typing = Duration.milliseconds(150)
    /// The count goes through the whole history, and a list that is asked for meanwhile waits.
    var counting = Duration.milliseconds(400)
    var undo = Duration.seconds(6)
    var changes = Duration.seconds(1)
  }

  init(
    source: any HistorySource, profileID: UUID, calendar: Calendar = .current,
    delays: Delays = Delays(), now: @escaping () -> Date = Date.init
  ) {
    self.source = source
    self.calendar = calendar
    self.delays = delays
    self.now = now
    filter = HistoryFilter(profileID: profileID)
  }

  @ObservationIgnored private var closed = false

  isolated deinit {
    cancelTasks()
  }

  func close() {
    guard !closed else { return }
    closed = true
    cancelTasks()
    // A confirmed deletion must reach the engine even when its window goes away.
    deleteNow()
  }

  private func cancelTasks() {
    listTask?.cancel()
    barsTask?.cancel()
    undoTask?.cancel()
    listTask = nil
    barsTask = nil
    undoTask = nil
  }

  // MARK: What is shown

  var today: Date { calendar.startOfDay(for: now()) }
  var shownDay: Date {
    guard let topDay else { return days.first?.id ?? today }
    // All pages of that day can be deleted by now. Then the next older day stands at the top.
    return (days.first { $0.id <= topDay } ?? days.last)?.id ?? today
  }
  var isSearching: Bool { !trimmedSearch.isEmpty }
  var isEmpty: Bool { hasAnswer && days.isEmpty }
  var hasOlderPages: Bool { olderBefore != nil }
  var pages: [HistoryDayPage] { days.flatMap(\.pages) }
  var selectedPage: HistoryDayPage? {
    selection.flatMap { id in days.first { $0.id == id.day }?.pages.first { $0.id == id } }
  }
  private var trimmedSearch: String {
    filter.search.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// "13 pages on 5 days": from the list if it has everything, or else from the engine.
  var found: (pages: Int, days: Int, since: Date)? {
    guard isSearching, !listedSearch.isEmpty else { return nil }
    let counted =
      hasOlderPages
      ? foundOnDays : Dictionary(uniqueKeysWithValues: days.map { ($0.id, $0.pages.count) })
    guard let counted, let since = counted.keys.min() else { return nil }
    return (counted.values.reduce(0, +), counted.count, since)
  }

  /// The days with results. Nil without a search, and empty until the first answer.
  var foundDays: Set<Date>? {
    guard isSearching else { return nil }
    guard !listedSearch.isEmpty else { return [] }
    return Set(foundOnDays.map { Array($0.keys) } ?? days.map(\.id))
  }

  /// A time that was typed instead of words, such as "last spring".
  var typedTime: HistoryTypedTime? {
    HistoryTypedTime(filter.search, now: now(), calendar: calendar)
  }

  var emptyReason: EmptyReason {
    if isSearching || filter.website != nil || filter.spaceID != nil { return .noResults }
    return before == nil ? .noHistory : .nothingOlder
  }

  // MARK: The chosen page

  /// The page so many rows further, across days.
  func select(by rows: Int) {
    let pages = pages
    guard !pages.isEmpty else { return }
    let chosen = selection.flatMap { id in pages.firstIndex { $0.id == id } }
    let next = chosen.map { $0 + rows } ?? pages.firstIndex { $0.id.day == shownDay } ?? 0
    selection = pages[min(max(next, 0), pages.count - 1)].id
  }

  // MARK: Filters

  func open() { load() }
  func startSearch() { searchRequest += 1 }

  func showEverything() {
    filter = HistoryFilter(profileID: filter.profileID)
    before = nil
    forgetBars()
    load()
  }

  /// First the search, then the filters. False if there was neither.
  func clearSearchOrFilters() -> Bool {
    if !filter.search.isEmpty {
      search("")
    } else if filter.website != nil || filter.spaceID != nil || before != nil {
      showEverything()
    } else {
      return false
    }
    return true
  }

  func search(_ text: String) {
    guard text != filter.search else { return }
    let words = trimmedSearch
    filter.search = text
    guard trimmedSearch != words else { return }
    before = nil
    load(after: delays.typing)
  }

  func show(spaceID: UUID?) {
    filter.spaceID = spaceID
    list()
  }

  func show(website: String?) {
    guard website != filter.website else { return }
    filter.website = website
    forgetBars()
    load()
  }

  func show(profileID: UUID) {
    guard profileID != filter.profileID else { return }
    deleteNow()
    filter = HistoryFilter(profileID: profileID, search: filter.search)
    before = nil
    websites = []
    forgetBars()
    load()
  }

  /// Begins the list with this day, or with the next older one that has pages.
  func show(day: Date) {
    let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: day)) ?? day
    before = end > today ? nil : end
    filter.search = ""
    load()
  }

  func show(_ time: HistoryTypedTime) {
    before = time.times.upperBound > today ? nil : time.times.upperBound
    filter.search = ""
    load()
  }

  /// The nearest newer or older day with pages, for the keyboard.
  func showDay(_ direction: Direction) {
    let days = pagesOfDays.filter { $0.value > 0 }.keys
    let next =
      direction == .older
      ? days.filter { $0 < shownDay }.max() : days.filter { $0 > shownDay }.min()
    if let next { show(day: next) }
  }

  enum Direction { case newer, older }

  // MARK: Loading

  private enum Loading { case list, older, refresh }

  /// The old list stays until the new one is here, so nothing flashes while somebody types.
  private func load(after delay: Duration = .zero) {
    foundOnDays = nil
    selection = nil
    needsRefresh = false
    ask(.list, question(before: before), after: delay) { [weak self] answer in
      guard let self else { return }
      topDay = nil
      failure = nil
      take(answer, visits: answer.visits)
      listNumber += 1
      if isSearching, typedTime == nil { selection = pages.first?.id }
    }
  }

  func loadOlder() {
    guard let olderBefore, loading == nil || loading == .refresh else { return }
    needsRefresh = loading == .refresh
    ask(.older, question(before: olderBefore)) { [weak self] answer in
      guard let self else { return }
      take(answer, visits: visits + answer.visits)
    }
  }

  /// Reads the loaded days again after a visit or a deletion. What is loading now comes first,
  /// because it changes which days these are.
  func refresh(after delay: Duration = .zero) {
    guard loading == nil || loading == .refresh else {
      needsRefresh = true
      return
    }
    guard hasAnswer else { return load() }
    var question = question(before: before)
    question.after = olderBefore
    question.enoughVisits = 5000
    let olderBefore = olderBefore
    ask(.refresh, question, after: delay) { [weak self] answer in
      guard let self else { return }
      var answer = answer
      answer.olderBefore = answer.olderBefore ?? olderBefore
      take(answer, visits: answer.visits)
    }
  }

  private func ask(
    _ kind: Loading, _ question: HistoryQuestion, after delay: Duration = .zero,
    show: @escaping (HistoryAnswer) -> Void
  ) {
    guard !closed else { return }
    listTask?.cancel()
    loading = kind
    listTask = Task { [weak self, source, delays] in
      do {
        if delay > .zero { try await Task.sleep(for: delay) }
        try Task.checkCancellation()
        let answer = try await source.answer(question)
        try Task.checkCancellation()
        let tabs = try await source.closedTabs()
        try Task.checkCancellation()
        self?.closedTabs = tabs
        self?.loading = nil
        show(answer)
        if self?.needsRefresh == true {
          self?.needsRefresh = false
          self?.refresh()
        } else if let count = self?.searchCountQuestion(again: kind == .refresh) {
          // Counting is optional. A failed count still leaves the results and bars visible.
          try await Task.sleep(for: delays.counting)
          let found = try? await source.pagesOfDays(count)
          try Task.checkCancellation()
          if let found { self?.foundOnDays = found }
        }
        self?.countBars()
      } catch {
        self?.fail(error)
      }
    }
  }

  /// After a visit or a closed tab. Many come together, so the page waits a moment.
  func historyChanged() {
    refresh(after: delays.changes)
    countChangedDays()
  }

  /// Any day can lose pages now. The engine tells later when they are gone.
  func historyClearing() { anyDayMayHaveChanged = true }

  private func question(before: Date?) -> HistoryQuestion {
    HistoryQuestion(filter: filter, before: before, asker: id)
  }

  private func take(_ answer: HistoryAnswer, visits: [HistoryVisit]) {
    self.visits = visits
    listedSearch = trimmedSearch
    olderBefore = answer.olderBefore
    oldest = answer.oldest
    hasAnswer = true
    // That a deletion failed stays to be read until another list comes.
    if failure == .loading { failure = nil }
    list()
  }

  /// A newer question ended this one. That is no failure, and the list stays.
  private func fail(_ error: Error) {
    guard !Task.isCancelled else { return }
    loading = nil
    guard !(error is CancellationError) else { return }
    failure = .loading
    hasAnswer = true
  }

  private func list() {
    let hidden = deleting + (undoable.map { [$0] } ?? [])
    days = HistoryDays.list(
      visits: visits, closedTabs: closedTabs, openTabIDs: source.openTabIDs, filter: filter,
      times: (olderBefore ?? .distantPast)..<(before ?? .distantFuture), calendar: calendar
    ).compactMap { day in
      guard !hidden.isEmpty else { return day }
      return day.keeping { page in !hidden.contains { $0.includes(page) } }
    }
    guard filter.website == nil, !isSearching else { return }
    websites = Dictionary(grouping: pages.compactMap(\.website), by: \.self)
      .sorted { ($1.value.count, $0.key) < ($0.value.count, $1.key) }.map(\.key)
  }

  // MARK: Counting

  /// Comes after the list, when nobody types any more. It has the same asker as the list, so a
  /// new list never waits for it.
  private func searchCountQuestion(again: Bool) -> HistoryQuestion? {
    guard isSearching, hasOlderPages, again || foundOnDays == nil else { return nil }
    return question(before: nil)
  }

  /// The days that are counted already.
  @ObservationIgnored private var counted: Range<Date>?

  private func forgetBars() {
    barsTask?.cancel()
    barsTask = nil
    counted = nil
    pagesOfDays = [:]
  }

  /// Counts back to this day in parts of three months, so that a list comes in between.
  func countBars(since first: Date) {
    firstCounted = min(firstCounted ?? first, first)
    countBars()
  }
  @ObservationIgnored private var firstCounted: Date?

  private func countBars(again times: Range<Date>? = nil) {
    guard !closed, hasAnswer, firstCounted != nil, times != nil || barsTask == nil else { return }
    barsTask?.cancel()
    barsTask = Task { [weak self, source] in
      defer { if !Task.isCancelled { self?.barsTask = nil } }
      var recount = times
      do {
        while !Task.isCancelled, let part = recount ?? self?.nextPart(),
          let question = self?.barsQuestion(part)
        {
          let found = try await source.pagesOfDays(question)
          try Task.checkCancellation()
          self?.applyBars(found, in: part, extendsRange: recount == nil)
          recount = nil
        }
      } catch {}  // The page works without the bars.
    }
  }

  /// A visit changes only today. The old bars stay until the new ones are here.
  private func countChangedDays() {
    guard anyDayMayHaveChanged else { return countBars(again: today..<Date.distantFuture) }
    anyDayMayHaveChanged = false
    counted = nil
    barsTask?.cancel()
    barsTask = nil
    countBars()
  }
  @ObservationIgnored private var anyDayMayHaveChanged = false

  private func nextPart() -> Range<Date>? {
    guard let first = firstCounted else { return nil }
    let end = counted?.lowerBound ?? .distantFuture
    guard end > first else { return nil }
    let newest = min(end, calendar.date(byAdding: .day, value: 1, to: today) ?? today)
    let start = calendar.date(byAdding: .month, value: -3, to: newest) ?? first
    return max(start, first)..<end
  }

  private func barsQuestion(_ times: Range<Date>) -> HistoryQuestion {
    var filter = filter
    filter.search = ""
    return HistoryQuestion(
      filter: filter, after: times.lowerBound,
      before: times.upperBound == .distantFuture ? nil : times.upperBound,
      asker: "\(id)-bars")
  }

  private func applyBars(_ found: [Date: Int], in times: Range<Date>, extendsRange: Bool) {
    pagesOfDays = pagesOfDays.filter { !times.contains($0.key) }
      .merging(found) { _, new in new }
    if extendsRange { counted = times.lowerBound..<(counted?.upperBound ?? .distantFuture) }
  }

  // MARK: Deleting

  /// Takes it from the list at once. The engine deletes it when the note goes away.
  func delete(_ deletion: HistoryDeletion) {
    deleteNow()
    undoable = deletion
    list()
    undoTask = Task { [weak self, delays] in
      do { try await Task.sleep(for: delays.undo) } catch { return }
      self?.deleteNow()
    }
  }

  /// The next row is chosen, so that the key can be pressed again.
  func deletePage(_ page: HistoryDayPage) {
    let rows = pages
    let wasSelected = selection == page.id
    delete(.page(page.id.address))
    guard wasSelected, let index = rows.firstIndex(of: page) else { return }
    let left = Set(pages.map(\.id))
    selection = (rows[index...] + rows[..<index].reversed()).first { left.contains($0.id) }?.id
  }

  func deleteDay(_ day: Date) {
    guard let times = calendar.dateInterval(of: .day, for: day) else { return }
    delete(.day(times.start..<times.end))
  }

  func undoDeletion() {
    undoTask?.cancel()
    undoable = nil
    list()
  }

  /// Also when the page closes or the app is about to quit, so that nothing stays by accident.
  func deleteNow() {
    undoTask?.cancel()
    guard let deletion = undoable else { return }
    undoable = nil
    deleteForGood(deletion)
  }

  /// Without Undo, for what was asked before.
  func deleteForGood(_ deletion: HistoryDeletion) {
    deleting.append(deletion)
    if failure == .deleting { failure = nil }
    list()
    let profileID = filter.profileID
    // Begins at once, because the window or the app may be closing.
    Task.immediate { [weak self, source] in
      do {
        try await source.delete(deletion, ofProfile: profileID)
        guard let self, !closed else { return }
        finish(deletion)
        guard profileID == filter.profileID else { return }
        visits.removeAll(where: deletion.includes)
        closedTabs.removeAll(where: deletion.includes)
        refresh()
        anyDayMayHaveChanged = true
        countChangedDays()
      } catch {
        guard let self, !closed else { return }
        finish(deletion)
        failure = .deleting
        list()
        // A part of it can be gone, for example the closed tabs.
        refresh()
      }
    }
  }

  private func finish(_ deletion: HistoryDeletion) {
    if let index = deleting.firstIndex(of: deletion) { deleting.remove(at: index) }
  }
}

extension HistoryDay {
  /// Nil if no page is left.
  fileprivate func keeping(_ isKept: (HistoryDayPage) -> Bool) -> HistoryDay? {
    let kept = pages.filter(isKept)
    return kept.isEmpty ? nil : HistoryDay(id: id, pages: kept)
  }
}
