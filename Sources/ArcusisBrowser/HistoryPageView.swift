// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

struct HistoryPageActions {
  let clearHistory: () -> Void
  let showSettings: () -> Void
  let importHistory: () -> Void
  let askToDeleteWebsite: (String) -> Void
}

/// The history of a profile: the last year as bars, a calendar, and the pages day by day.
struct HistoryPageView: View {
  let store: BrowserStore
  let model: HistoryPageModel
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @FocusState private var isSearchFocused: Bool
  @FocusState private var isListFocused: Bool
  @State private var websiteToDelete: String?
  @State private var showsCalendar = false

  private var colors: HistoryColors {
    HistoryColors(space: store.session.selectedSpace, scheme: colorScheme)
  }
  private var text: HistoryDateText {
    HistoryDateText(calendar: model.calendar, today: model.today)
  }

  var body: some View {
    GeometryReader { geometry in
      let layout = HistoryPageLayout(width: geometry.size.width)
      page(layout)
        .frame(width: layout.width)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: layout.barDays, initial: true) { countBars(layout) }
        .onChange(of: model.shownDay) { countBars(layout) }
    }
    .background(colors.card)
    .overlay(alignment: .bottom) { undoNote }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: model.undoable)
    .focusable()
    .focusEffectDisabled()
    .focused($isListFocused)
    .onKeyPress(phases: [.down, .repeat], action: press)
    .background { commandReturn }
    .onAppear { isListFocused = true }
    .onChange(of: model.searchRequest) { isSearchFocused = true }
    .confirmationDialog(
      PanelsL10n.format("Delete all history from %@?", .string(websiteToDelete ?? "")),
      isPresented: Binding(
        get: { websiteToDelete != nil }, set: { if !$0 { websiteToDelete = nil } }),
      titleVisibility: .visible, presenting: websiteToDelete
    ) { website in
      Button(PanelsL10n.string("Delete All"), role: .destructive) {
        model.deleteForGood(.website(website))
      }
    } message: { _ in
      Text(PanelsL10n.string("Its visited pages and closed tabs are deleted from every day."))
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(PanelsL10n.string("History"))
    .accessibilityIdentifier("history.page")
  }

  @ViewBuilder private func page(_ layout: HistoryPageLayout) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HistoryTopRow(
        model: model, layout: layout, profiles: store.session.profiles,
        spaces: store.session.spaces, colors: colors, isSearchFocused: $isSearchFocused,
        actions: pageActions
      )
      .accessibilityElement(children: .contain)
      .accessibilitySortPriority(3)
      .padding(.top, 20)
      .padding(.horizontal, layout.inset)
      bars(layout)
        .accessibilitySortPriority(2)
        .padding(.top, layout.isNarrowest ? 30 : 32)
        .padding(.horizontal, layout.inset)
        // The name of a day hangs over the row above.
        .zIndex(1)
      if model.isEmpty && model.failure == nil {
        emptyPage.padding(.top, layout.isWide ? 142 : 60)
      } else if layout.isWide {
        HStack(alignment: .top, spacing: 0) {
          dayColumn.padding(.top, 26).frame(width: 240, alignment: .leading)
            .padding(.leading, layout.inset)
          list(layout).padding(.top, 22).padding(.leading, 48)
        }
      } else {
        dayLine.padding(.horizontal, layout.inset).padding(.top, 14)
        list(layout).padding(.top, 14).padding(.leading, layout.listInset)
      }
    }
  }

  // MARK: The day

  private func bars(_ layout: HistoryPageLayout) -> some View {
    HistoryBars(
      days: barDays(layout), pitch: layout.barPitch, found: model.foundDays,
      shownDay: model.shownDay,
      today: model.today, text: text, colors: colors, pagesOfDays: model.pagesOfDays,
      onSelect: model.show(day:), onStep: model.showDay)
  }

  private func barDays(_ layout: HistoryPageLayout) -> HistoryBarDays {
    HistoryBarDays(
      count: layout.barDays, showing: model.shownDay, today: model.today,
      pages: model.pagesOfDays, calendar: model.calendar)
  }

  private func countBars(_ layout: HistoryPageLayout) {
    guard let first = barDays(layout).days.first else { return }
    model.countBars(since: first)
  }

  /// The list always has whole days.
  private var pagesOfShownDay: Int {
    model.days.first { $0.id == model.shownDay }?.pages.count ?? 0
  }

  private var bigNumber: String {
    guard model.isSearching else { return text.number(model.shownDay) }
    return model.found.map { $0.pages.formatted() } ?? "–"
  }

  private var headline: String {
    guard model.isSearching else { return text.title(model.shownDay) }
    return PanelsL10n.string(model.found?.pages == 1 ? "page" : "pages")
  }

  private var subtitle: String {
    guard model.isSearching else { return text.summary(model.shownDay, pages: pagesOfShownDay) }
    guard let found = model.found else { return PanelsL10n.string("Searching…") }
    return PanelsL10n.plural("on %d days", count: found.days) + ", "
      + PanelsL10n.format("since %@", .string(text.dayAndMonth(found.since)))
  }

  private var spokenHeading: String {
    if !model.isSearching { return text.spokenDay(model.shownDay, pages: pagesOfShownDay) }
    guard let found = model.found else { return subtitle }
    return PanelsL10n.plural("%d pages", count: found.pages) + ", " + subtitle
  }

  private var deleteDayLabel: String {
    PanelsL10n.string("Delete Day") + ", " + text.spokenDay(model.shownDay)
  }

  private var dayColumn: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(bigNumber)
        .font(.system(size: 64, weight: .medium, design: .rounded))
        .tracking(-2)
        .foregroundStyle(colors.text)
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .fixedSize(horizontal: false, vertical: true)
        .frame(height: 64)
        .padding(.leading, -3)
        .accessibilityLabel(spokenHeading)
        .accessibilityAddTraits(.isHeader)
      Text(headline).font(.system(size: 17, weight: .semibold)).foregroundStyle(colors.text)
        .padding(.top, 9).accessibilityHidden(true)
      Text(subtitle).font(.system(size: 13)).foregroundStyle(colors.secondary).padding(.top, 4)
        .accessibilityHidden(true)
      calendar.padding(.top, 30)
      if !model.isSearching {
        Button(action: deleteShownDay) {
          HStack(spacing: 8) {
            Image(systemName: "trash").font(.system(size: 11.5))
            Text(PanelsL10n.string("Delete Day")).font(.system(size: 12.5, weight: .medium))
          }
          .foregroundStyle(colors.secondary)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(pagesOfShownDay == 0)
        .accessibilityLabel(deleteDayLabel)
        .accessibilityIdentifier("history.delete-day")
        .padding(.top, 22)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilitySortPriority(1)
  }

  private var dayLine: some View {
    HStack(spacing: 12) {
      Text(bigNumber)
        .font(.system(size: 44, weight: .medium, design: .rounded))
        .tracking(-1.5)
        .accessibilityLabel(spokenHeading)
        .accessibilityAddTraits(.isHeader)
        .foregroundStyle(colors.text)
      VStack(alignment: .leading, spacing: 0) {
        Text(headline).font(.system(size: 15, weight: .semibold)).foregroundStyle(colors.text)
        Text(subtitle).font(.system(size: 12.5)).foregroundStyle(colors.secondary)
      }
      .accessibilityHidden(true)
      Spacer(minLength: 0)
      roundButton("calendar", PanelsL10n.string("Calendar")) { showsCalendar = true }
        .popover(isPresented: $showsCalendar, arrowEdge: .bottom) {
          calendar.padding(16).shellLocalization()
        }
      if !model.isSearching {
        roundButton("trash", PanelsL10n.string("Delete Day"), action: deleteShownDay)
          .accessibilityLabel(deleteDayLabel)
          .disabled(pagesOfShownDay == 0)
          .accessibilityIdentifier("history.delete-day")
      }
    }
    .frame(height: 46)
    .accessibilityElement(children: .contain)
    .accessibilitySortPriority(1)
  }

  private var calendar: some View {
    HistoryCalendar(
      shownDay: model.shownDay, today: model.today, pagesOfDays: model.pagesOfDays,
      found: model.foundDays,
      text: text, colors: colors, onShowMonth: model.countBars(since:)
    ) { day in
      showsCalendar = false
      model.show(day: day)
    }
  }

  private func roundButton(
    _ symbol: String, _ label: String, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 12.5)).foregroundStyle(colors.text)
        .frame(width: 30, height: 30)
        .background(colors.control, in: Circle())
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .help(label)
    .accessibilityLabel(label)
  }

  // MARK: The list

  @ViewBuilder private func list(_ layout: HistoryPageLayout) -> some View {
    if model.failure == .loading, model.days.isEmpty {
      failed
    } else {
      VStack(spacing: 0) {
        if model.failure != nil { failed.frame(height: 60) }
        HistoryList(
          model: model, layout: layout, text: text, colors: colors,
          icon: { store.historyIcon(for: $0, profileID: model.filter.profileID) },
          spaceName: { id in store.session.spaces.first { $0.id == id }?.name },
          actions: rowActions)
      }
    }
  }

  private var failed: some View {
    HStack(spacing: 12) {
      Text(
        PanelsL10n.string(
          model.failure == .deleting
            ? "Could not delete from History." : "Could not load History.")
      )
      .foregroundStyle(colors.secondary)
      if model.failure == .loading {
        Button(PanelsL10n.string("Try Again")) { model.open() }
      }
    }
    .font(.system(size: 13))
    .frame(maxWidth: .infinity)
    .padding(.top, 12)
  }

  private var emptyPage: some View {
    HistoryEmptyPage(
      reason: model.emptyReason, keepTime: store.preferences.historyKeepTime,
      colors: colors, actions: pageActions, onShowEverything: model.showEverything
    )
    .frame(maxWidth: .infinity)
  }

  @ViewBuilder private var undoNote: some View {
    if let deletion = model.undoable {
      HistoryUndoNote(deletion: deletion, colors: colors, onUndo: model.undoDeletion)
        .padding(.bottom, 22)
        .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .bottom)))
    }
  }

  // MARK: Actions

  private func deleteShownDay() { model.deleteDay(model.shownDay) }

  private var pageActions: HistoryPageActions {
    HistoryPageActions(
      clearHistory: { store.historyCommands?.clear() },
      showSettings: { store.historyCommands?.showSettings() },
      importHistory: { store.showLibrary(.bookmarks) },
      askToDeleteWebsite: { websiteToDelete = $0 })
  }

  private var rowActions: HistoryRowActions {
    HistoryRowActions(
      open: { store.openHistoryPage($0, inBackground: false) },
      openInBackground: { store.openHistoryPage($0, inBackground: true) },
      reopen: { store.reopenClosedTab($0) },
      delete: { model.deletePage($0) },
      deleteWebsite: { websiteToDelete = $0 },
      showWebsite: { model.show(website: $0) },
      copyLink: { store.copyHistoryLink($0) })
  }

  // MARK: Keys

  private func press(_ key: KeyPress) -> KeyPress.Result {
    // A focused calendar button owns its arrows and Return, even with a row selected.
    guard isListFocused || isSearchFocused || key.key == .escape else { return .ignored }
    let isDay = key.modifiers.contains(.option)
    switch key.key {
    case .downArrow:
      if isDay { model.showDay(.older) } else { select(by: 1) }
    case .upArrow:
      if isDay { model.showDay(.newer) } else { select(by: -1) }
    case .return: return openSelected(inBackground: false) ? .handled : .ignored
    case .escape: return escape() ? .handled : .ignored
    case .delete, .deleteForward:
      guard !isSearchFocused, let page = model.selectedPage else { return .ignored }
      model.deletePage(page)
    default: return .ignored
    }
    return .handled
  }

  private func select(by rows: Int) {
    if isSearchFocused { isListFocused = true }
    model.select(by: rows)
  }

  private func openSelected(inBackground: Bool) -> Bool {
    if let page = model.selectedPage {
      if let tab = page.closedTab, !inBackground {
        store.reopenClosedTab(tab)
      } else {
        store.openHistoryPage(page, inBackground: inBackground)
      }
    } else if let time = model.typedTime {
      model.show(time)
    } else {
      return false
    }
    return true
  }

  private func escape() -> Bool {
    if isSearchFocused, model.filter.search.isEmpty {
      isListFocused = true
      return true
    }
    return model.clearSearchOrFilters()
  }

  /// Command-Return never arrives as a pressed key.
  private var commandReturn: some View {
    Button("") { _ = openSelected(inBackground: true) }
      .keyboardShortcut(.return, modifiers: .command)
      .opacity(0)
      .accessibilityHidden(true)
  }
}
