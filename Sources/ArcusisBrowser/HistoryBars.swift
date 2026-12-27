// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// What the bars show: the days that fit, and how high each one is.
struct HistoryBarDays: Equatable {
  /// The oldest first.
  let days: [Date]
  /// From 0 to 1 for each day.
  let shares: [Double]

  /// The days end with today, or with an earlier whole page of days if the shown one is older.
  init(count: Int, showing day: Date, today: Date, pages: [Date: Int], calendar: Calendar) {
    let age = max(0, calendar.dateComponents([.day], from: day, to: today).day ?? 0)
    let newest = age / max(1, count) * count
    days = (0..<count).reversed().compactMap {
      calendar.date(byAdding: .day, value: -($0 + newest), to: today)
    }
    let most = Self.usualMost(pages.values)
    shares = days.map { min(1, Double(pages[$0] ?? 0) / most) }
  }

  /// A few days with very many pages must not flatten all others.
  static func usualMost(_ counts: some Collection<Int>) -> Double {
    let sorted = counts.sorted()
    guard !sorted.isEmpty else { return 1 }
    return Double(max(1, sorted[(sorted.count - 1) * 98 / 100]))
  }

  func index(ofDay day: Date) -> Int? { days.firstIndex(of: day) }
}

struct HistoryBars: View {
  let days: HistoryBarDays
  let pitch: CGFloat
  /// The days with results of a search. Nil without a search.
  let found: Set<Date>?
  let shownDay: Date
  let today: Date
  let text: HistoryDateText
  let colors: HistoryColors
  let pagesOfDays: [Date: Int]
  let onSelect: (Date) -> Void
  let onStep: (HistoryPageModel.Direction) -> Void
  @Environment(\.layoutDirection) private var direction
  @State private var hovered: Int?

  static let height: CGFloat = 84

  private var width: CGFloat { CGFloat(days.days.count) * pitch }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Canvas { context, _ in draw(in: context) }
        .frame(width: width, height: Self.height)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
          hovered = if case .active(let point) = phase { index(at: point.x) } else { nil }
        }
        .onTapGesture { point in index(at: point.x).map { onSelect(days.days[$0]) } }
        .overlay(alignment: .topLeading) { pin }
      Rectangle().fill(colors.line).frame(width: width, height: 1)
      months
    }
    // The bars place the days themselves, so that a click and a day always agree.
    .environment(\.layoutDirection, .leftToRight)
    .accessibilityElement()
    .accessibilityLabel(PanelsL10n.string("Days"))
    .accessibilityValue(
      text.spokenDay(
        shownDay, pages: pagesOfDays[shownDay],
        isMatch: found?.contains(shownDay) == true)
    )
    .accessibilityAdjustableAction { onStep($0 == .increment ? .newer : .older) }
    .accessibilityIdentifier("history.bars")
  }

  private func name(_ day: Date) -> String {
    "\(text.dayAndMonth(day)), \(PanelsL10n.plural("%d pages", count: pagesOfDays[day] ?? 0))"
  }

  private func x(_ index: Int) -> CGFloat {
    CGFloat(direction == .rightToLeft ? days.days.count - 1 - index : index) * pitch
  }

  private func index(at x: CGFloat) -> Int? {
    let place = Int(x / pitch)
    guard days.days.indices.contains(place) else { return nil }
    return direction == .rightToLeft ? days.days.count - 1 - place : place
  }

  private func draw(in context: GraphicsContext) {
    for (index, day) in days.days.enumerated() {
      let isFound = found?.contains(day) == true
      let share = isFound ? max(days.shares[index], 0.34) : days.shares[index]
      let height = max(2, (share * (Self.height - 8)).rounded())
      let bar = CGRect(
        x: x(index), y: Self.height - height, width: pitch * 2 / 3, height: height)
      context.fill(
        Path(roundedRect: bar, cornerRadius: pitch / 3),
        with: .color(color(day, isFound: isFound, isHovered: index == hovered)))
    }
  }

  private func color(_ day: Date, isFound: Bool, isHovered: Bool) -> Color {
    if isFound || isHovered || (found == nil && day == shownDay) { return colors.accent }
    return found == nil ? colors.bar : colors.dimmedBar
  }

  /// Today needs no pin: it is the last bar.
  private var pinned: Int? {
    hovered ?? (found == nil && shownDay != today ? days.index(ofDay: shownDay) : nil)
  }

  @ViewBuilder private var pin: some View {
    if let pinned {
      let middle = x(pinned) + pitch / 3
      let availableWidth = width
      ZStack(alignment: .topLeading) {
        Rectangle().fill(colors.accent)
          .frame(width: 1.5, height: Self.height + 4)
          .offset(x: middle - 0.75, y: -4)
        Text(hovered == nil ? text.dayAndMonth(days.days[pinned]) : name(days.days[pinned]))
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(colors.card)
          .fixedSize()
          .padding(.horizontal, 9)
          .frame(height: 20)
          .background(colors.accent, in: Capsule())
          .alignmentGuide(.leading) {
            -Self.start(of: $0.width, around: middle, within: availableWidth)
          }
          .offset(y: -24)
      }
      .allowsHitTesting(false)
    }
  }

  /// Where a name starts that stands over its bar, but not beyond the first and the last one.
  nonisolated static func start(of name: CGFloat, around middle: CGFloat, within width: CGFloat)
    -> CGFloat
  {
    max(0, min(middle - name / 2, width - name))
  }

  private var months: some View {
    ZStack(alignment: .topLeading) {
      ForEach(firstDays, id: \.self) { index in
        Text(text.shortMonth(days.days[index]))
          .font(.system(size: 11))
          .foregroundStyle(colors.tertiary)
          .fixedSize()
          .frame(width: 60, alignment: direction == .rightToLeft ? .trailing : .leading)
          .offset(x: direction == .rightToLeft ? x(index) + pitch - 60 : x(index), y: 6)
      }
    }
    .frame(width: width, height: 23, alignment: .topLeading)
  }

  /// The first day of each month whose name fits.
  private var firstDays: [Int] {
    days.days.indices.filter {
      text.calendar.component(.day, from: days.days[$0]) == 1
        && CGFloat(days.days.count - $0) * pitch >= 28
    }
  }
}
