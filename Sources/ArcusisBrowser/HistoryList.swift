// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// The pages, day by day. Older ones load when the list comes near its end.
struct HistoryList: View {
  let model: HistoryPageModel
  let layout: HistoryPageLayout
  let text: HistoryDateText
  let colors: HistoryColors
  let icon: (HistoryDayPage) -> NSImage?
  let spaceName: (UUID) -> String?
  let actions: HistoryRowActions

  var body: some View {
    ScrollViewReader { scroll in
      ScrollView {
        LazyVStack(spacing: 0) {
          if let time = model.typedTime { typedTime(time) }
          ForEach(model.days) { day in
            if day.id != model.days.first?.id || model.isSearching { header(day) }
            ForEach(day.pages) { page in
              row(page).id(page.id)
            }
          }
          if model.hasOlderPages {
            ProgressView().controlSize(.small)
              .accessibilityLabel(PanelsL10n.string("Loading older pages…"))
              .frame(height: 60)
              .task(id: model.pages.count) { model.loadOlder() }
          }
        }
        .scrollTargetLayout()
        .padding(.trailing, layout.listInset)
        .padding(.bottom, 70)
      }
      // The bars above show the place in the whole history. A scroll bar would only know the days
      // that are loaded, and one that always shows would move the rows.
      .scrollIndicators(.never)
      .onScrollTargetVisibilityChange(idType: HistoryDayPage.ID.self, threshold: 0.5) { visible in
        if let day = visible.map(\.day).max() { model.topDay = day }
      }
      .onChange(of: model.selection) { _, selection in
        if let selection { scroll.scrollTo(selection) }
      }
      .onChange(of: model.listNumber) {
        if let first = model.pages.first { scroll.scrollTo(first.id, anchor: .top) }
      }
    }
    .accessibilityLabel(PanelsL10n.string("History pages"))
    .accessibilityIdentifier("history.list")
  }

  private func row(_ page: HistoryDayPage) -> some View {
    HistoryRow(
      page: page, icon: icon(page),
      spaceName: page.closedTab.flatMap { spaceName($0.closed.spaceID) },
      search: model.filter.search, isSelected: model.selection == page.id,
      isCompact: layout.isNarrowest, text: text, colors: colors, actions: actions)
  }

  private func header(_ day: HistoryDay) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text(text.title(day.id)).font(.system(size: 15, weight: .semibold))
        .foregroundStyle(colors.text)
      Text(text.date(day.id)).font(.system(size: 13)).foregroundStyle(colors.secondary)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 12)
    .padding(.top, day.id == model.days.first?.id ? 7 : 27)
    .padding(.bottom, 8)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(text.spokenDay(day.id, pages: day.pages.count))
    .accessibilityAddTraits(.isHeader)
  }

  private func typedTime(_ time: HistoryTypedTime) -> some View {
    Button {
      model.show(time)
    } label: {
      HStack(spacing: 10) {
        Image(systemName: "calendar").font(.system(size: 13)).frame(width: 18)
        Text(PanelsL10n.format("Go to %@", .string(text.name(time))))
          .font(.system(size: 13, weight: .medium))
        Spacer(minLength: 0)
        Image(systemName: "return").font(.system(size: 11)).foregroundStyle(colors.secondary)
      }
      .foregroundStyle(colors.accent)
      .padding(.horizontal, 12)
      .frame(height: HistoryRow.height)
      .background(
        model.selection == nil ? colors.selection : .clear,
        in: RoundedRectangle(cornerRadius: 9, style: .continuous)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .padding(.bottom, 8)
    .accessibilityLabel(PanelsL10n.format("Go to %@", .string(text.name(time))))
    .accessibilityIdentifier("history.typed-time")
  }
}
