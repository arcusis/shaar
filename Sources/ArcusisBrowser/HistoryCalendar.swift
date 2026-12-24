// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// One month. The days with more pages are darker.
struct HistoryCalendar: View {
  let shownDay: Date
  let today: Date
  let pagesOfDays: [Date: Int]
  let found: Set<Date>?
  let text: HistoryDateText
  let colors: HistoryColors
  let onSelect: (Date) -> Void
  /// Nil while the month follows the shown day.
  @State private var chosenMonth: Date?

  private var calendar: Calendar { text.calendar }
  private var month: DateInterval {
    let date = chosenMonth ?? shownDay
    return calendar.dateInterval(of: .month, for: date) ?? DateInterval(start: date, duration: 0)
  }

  private var days: [Date] {
    let count = calendar.range(of: .day, in: .month, for: month.start)?.count ?? 0
    return (0..<count).compactMap { calendar.date(byAdding: .day, value: $0, to: month.start) }
  }

  private var emptyCells: Int {
    (calendar.component(.weekday, from: month.start) - calendar.firstWeekday + 7) % 7
  }

  private var weekdays: [String] {
    let names = calendar.veryShortStandaloneWeekdaySymbols
    let first = calendar.firstWeekday - 1
    return Array(names[first...] + names[..<first])
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 0) {
        Text(text.month(month.start))
          .font(.system(size: 12.5, weight: .semibold))
          .foregroundStyle(colors.text)
          .accessibilityAddTraits(.isHeader)
        Spacer(minLength: 0)
        monthButton("chevron.backward", PanelsL10n.string("Previous month"), by: -1)
        monthButton("chevron.forward", PanelsL10n.string("Next month"), by: 1)
          .disabled(month.end > today)
      }
      .frame(width: 240)
      grid
    }
    .onChange(of: shownDay) { chosenMonth = nil }
  }

  private var grid: some View {
    let columns = Array(repeating: GridItem(.fixed(30), spacing: 5), count: 7)
    let most = HistoryBarDays.usualMost(pagesOfDays.values)
    return LazyVGrid(columns: columns, spacing: 4) {
      ForEach(Array(weekdays.enumerated()), id: \.offset) { _, name in
        Text(name).font(.system(size: 10.5)).foregroundStyle(colors.tertiary).frame(height: 18)
          .accessibilityHidden(true)
      }
      ForEach(0..<emptyCells, id: \.self) { _ in Color.clear.frame(height: 30) }
      ForEach(days, id: \.self) { day in
        HistoryCalendarDay(
          number: text.number(day), state: state(day),
          shade: found == nil ? min(1, Double(pagesOfDays[day] ?? 0) / most) * 0.62 : 0,
          colors: colors, onSelect: { onSelect(day) }
        )
        .accessibilityLabel(
          "\(text.dayAndMonth(day)), \(PanelsL10n.plural("%d pages", count: pagesOfDays[day] ?? 0))"
        )
      }
    }
    .frame(width: 240)
  }

  private func state(_ day: Date) -> HistoryCalendarDay.State {
    if day > today { return .future }
    if let found { return found.contains(day) ? .found : .plain }
    return day == shownDay ? .shown : .plain
  }

  private func monthButton(_ symbol: String, _ label: String, by months: Int) -> some View {
    Button {
      chosenMonth = calendar.date(byAdding: .month, value: months, to: month.start)
    } label: {
      Image(systemName: symbol)
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(colors.secondary)
        .frame(width: 26, height: 20)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(label)
    .accessibilityLabel(label)
  }
}

private struct HistoryCalendarDay: View {
  enum State { case plain, shown, found, future }

  let number: String
  let state: State
  let shade: Double
  let colors: HistoryColors
  let onSelect: () -> Void

  var body: some View {
    Button(action: onSelect) {
      Text(number)
        .font(.system(size: 12, weight: state == .shown || state == .found ? .semibold : .regular))
        .monospacedDigit()
        .foregroundStyle(ink)
        .frame(width: 30, height: 30)
        .background(state == .shown ? colors.accent : colors.tint.opacity(shade), in: Circle())
        .overlay {
          if state == .found { Circle().strokeBorder(colors.accent, lineWidth: 1.5) }
        }
        .contentShape(Circle())
    }
    // A disabled button would be dimmed once more.
    .buttonStyle(HistoryDayButtonStyle())
    .disabled(state == .future)
    .accessibilityAddTraits(state == .shown ? .isSelected : [])
  }

  private var ink: Color {
    switch state {
    case .shown: colors.card
    case .future: colors.tertiary.opacity(0.6)
    case .plain, .found: colors.text
    }
  }
}

private struct HistoryDayButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View { configuration.label }
}
