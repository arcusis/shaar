// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// What a row that comes or goes does in one phase of its transition.
struct SidebarRowPhase: Equatable {
  let isShown: Bool
  /// The row goes on in another place. The picture that comes there takes over from the one that
  /// goes here.
  let isHandedOver: Bool
  /// The row is only a picture by now. A screen reader must not find it any more.
  let isLeaving: Bool

  /// Only a row that comes or goes needs to know whether it is kept. The answer takes a look at all
  /// rows of the list.
  init(_ phase: TransitionPhase, isKept: @autoclosure () -> Bool) {
    isHandedOver = !phase.isIdentity && isKept()
    isShown = phase.isIdentity || isHandedOver
    isLeaving = phase == .didDisappear
  }
}

/// The row of a tab, or the field for the name of a new folder, which is no row of the list yet.
struct SidebarRowTransition: Transition {
  var rowID: UUID?
  let changes: SidebarRowChanges

  func body(content: Content, phase: TransitionPhase) -> some View {
    let row = SidebarRowPhase(phase, isKept: rowID.map(changes.keeps) ?? false)
    content
      .modifier(SidebarRowReveal(progress: row.isShown ? 1 : 0))
      .sidebarHandover(row.isHandedOver)
      .accessibilityHidden(row.isLeaving)
  }
}

/// A folder, a split or a run of tabs.
struct SidebarGroupTransition: Transition {
  let id: String
  let changes: SidebarRowChanges

  func body(content: Content, phase: TransitionPhase) -> some View {
    let group = SidebarRowPhase(phase, isKept: changes.keepsRows(of: id))
    let block = changes.block(of: id)
    let progress: CGFloat = group.isShown ? 1 : 0
    content
      .modifier(SidebarRowReveal(progress: block.isSingleRow ? progress : 1))
      .modifier(SidebarBlockReveal(block: block, openness: block.isSingleRow ? 1 : progress))
      .sidebarHandover(group.isHandedOver)
      .accessibilityHidden(group.isLeaving)
  }
}

extension View {
  /// Fades one picture of a row into the other. That is over long before the row has arrived, so it
  /// is not seen twice on the way. When its new place is out of view, it fades and does not vanish.
  fileprivate func sidebarHandover(_ isHandedOver: Bool) -> some View {
    transaction {
      if $0.animation != nil { $0.animation = SidebarMotion.highlight(reduceMotion: false) }
    } body: {
      $0.opacity(isHandedOver ? 0 : 1)
    }
  }
}

/// A single row is only seen while there is room for it between its neighbors.
private struct SidebarRowReveal: ViewModifier, Animatable {
  var progress: CGFloat

  nonisolated var animatableData: CGFloat {
    get { progress }
    set { progress = newValue }
  }

  func body(content: Content) -> some View {
    content
      .opacity(min(1, max(0, (progress - 0.35) / 0.65)))
      .scaleEffect(0.94 + 0.06 * progress)
  }
}

/// Several rows are uncovered from the top by the rows below them, or covered again.
private struct SidebarBlockReveal: ViewModifier {
  let block: SidebarRowChanges.Block
  let openness: CGFloat

  func body(content: Content) -> some View {
    content.clipShape(SidebarCurtain(block: block, openness: openness)).opacity(openness)
  }
}

/// Hides what the rows below a block still cover, or cover already. It moves by the same spring as
/// they do, so its edge stays right above the first of them.
struct SidebarCurtain: Shape {
  let block: SidebarRowChanges.Block
  var openness: CGFloat

  /// Only the lower edge cuts. A focus ring or a row on its way from another place is seen in full.
  private static let far: CGFloat = 10_000

  var animatableData: CGFloat {
    get { openness }
    set { openness = newValue }
  }

  func path(in rect: CGRect) -> Path {
    let uncovered = openness * block.height - SidebarRowGroup.rowSpacing - block.offset
    let bottom = openness < 1 ? rect.minY + max(0, uncovered) : rect.maxY + Self.far
    return Path(
      CGRect(
        x: rect.minX - Self.far, y: rect.minY - Self.far, width: rect.width + 2 * Self.far,
        height: bottom - rect.minY + Self.far))
  }
}
