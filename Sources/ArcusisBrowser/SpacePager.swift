// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

@MainActor
@Observable
final class SpacePagerState {
  private static let settleFallbackDuration: Duration = .milliseconds(900)
  private static let reducedMotionSettleFallbackDuration: Duration = .milliseconds(50)

  var offset: CGFloat = 0
  private var settleRevision: UInt = 0
  @ObservationIgnored var width: CGFloat = 0
  @ObservationIgnored var reduceMotion = false
  @ObservationIgnored private var row = SpacePagerRow()
  @ObservationIgnored private var rawOffset: CGFloat = 0
  @ObservationIgnored private var velocity: CGFloat = 0
  /// How fast the row itself moves, which is slower than the fingers past the first and last Space.
  @ObservationIgnored private var rowVelocity: CGFloat = 0
  @ObservationIgnored private var lastTimestamp: TimeInterval?
  @ObservationIgnored private var settleGeneration: UInt = 0
  @ObservationIgnored private var settleTask: Task<Void, Never>?

  isolated deinit {
    settleTask?.cancel()
  }

  /// The Spaces that need a list now, and their places.
  func pages(among ids: [UUID], front: UUID) -> SpacePagerRow {
    _ = settleRevision
    let passed = width > 0 ? Int(exactly: (-offset / width).rounded()) ?? 0 : 0
    row.update(ids: ids, front: front, passed: passed)
    return row
  }

  func begin() {
    cancelPendingSettle()
    row.beginSwipe()
    resetGesture()
  }

  func move(delta: CGFloat, timestamp: TimeInterval, index: Int, count: Int) {
    guard count > 1, width.isFinite, width > 0, (rawOffset + delta).isFinite,
      timestamp.isFinite
    else {
      cancel()
      return
    }
    rawOffset += delta
    let target = SpacePagerDecision.rubberBand(rawOffset, index: index, count: count, width: width)
    velocity = 0
    rowVelocity = 0
    if let lastTimestamp, timestamp > lastTimestamp {
      let dt = CGFloat(timestamp - lastTimestamp)
      velocity = delta / dt
      rowVelocity = (target - offset) / dt
    }
    lastTimestamp = timestamp
    if !reduceMotion { offset = target }
  }

  func cancel() {
    cancelPendingSettle()
    if row.hasPassedPages {
      row.clearPassed()
      settleRevision &+= 1
    }
    offset = 0
    resetGesture()
  }

  func finish(store: BrowserStore, cancelled: Bool, timestamp: TimeInterval? = nil) {
    cancelPendingSettle()
    let spaces = store.session.spaces
    guard spaces.count > 1,
      let index = spaces.firstIndex(where: { $0.id == store.session.selectedSpaceID })
    else {
      cancel()
      return
    }
    if let timestamp, let lastTimestamp,
      !(0...SpacePagerDecision.projectionTime).contains(timestamp - lastTimestamp)
    {
      velocity = 0
      rowVelocity = 0
    }
    let target =
      cancelled
      ? index
      : SpacePagerDecision.targetIndex(
        index: index, count: spaces.count, offset: rawOffset, velocity: velocity, width: width)
    let switches = target != index
    let settling: Animation? =
      reduceMotion
      ? nil
      : SpacePagerDecision.settling(
        velocity: rowVelocity, distance: -CGFloat(target - index) * width - offset)
    row.endSwipe(switches: switches)
    settleGeneration &+= 1
    let generation = settleGeneration
    var transaction = Transaction(animation: settling)
    transaction.spaceSettling = settling
    transaction.addAnimationCompletion(criteria: .removed) { [weak self] in
      Task { @MainActor in
        self?.settleSwipe(generation: generation)
      }
    }
    withTransaction(transaction) {
      offset = 0
      if switches { store.cycleSpace(by: target - index) }
    }
    scheduleSettleFallback(generation: generation)
    resetGesture()
  }

  private func scheduleSettleFallback(generation: UInt) {
    let delay =
      reduceMotion ? Self.reducedMotionSettleFallbackDuration : Self.settleFallbackDuration
    settleTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled else { return }
      self?.settleSwipe(generation: generation)
    }
  }

  private func cancelPendingSettle() {
    settleGeneration &+= 1
    settleTask?.cancel()
    settleTask = nil
  }

  private func settleSwipe(generation: UInt) {
    guard settleGeneration == generation else { return }
    settleTask?.cancel()
    settleTask = nil
    guard row.hasPassedPages else { return }
    row.clearPassed()
    settleRevision &+= 1
  }

  private func resetGesture() {
    rawOffset = 0
    velocity = 0
    rowVelocity = 0
    lastTimestamp = nil
  }
}

/// The lists that are built, each at a place in one long row that moves behind the sidebar.
///
/// Those are the list in front and its neighbours. A swipe can pass several Spaces, and they are
/// built as it comes to them. A click on a far Space puts that list right beside the one in front,
/// so the row moves one step however far it is and nothing empty comes into view.
struct SpacePagerRow {
  struct Page: Identifiable, Equatable {
    let id: UUID
    let place: Int
  }

  /// Maximum intermediate Spaces to retain on either side while a swipe settles.
  static let maxPassedSpan = 4

  private(set) var pages: [Page] = []
  private(set) var frontPlace = 0
  private var front: UUID?
  /// The list a far switch came from. It stands where a neighbour of the new one belongs, and
  /// stays until the next swipe or switch.
  private var left: Page?
  /// What was built when a swipe ended. It can be in view while the row comes to rest.
  private var passedIDs: Set<UUID> = []
  private var isEndOfSwipe = false

  var hasPassedPages: Bool { !passedIDs.isEmpty }

  mutating func beginSwipe() {
    left = nil
    passedIDs = []
    isEndOfSwipe = false
  }

  mutating func endSwipe(switches: Bool) {
    passedIDs = Set(pages.map(\.id))
    isEndOfSwipe = switches
  }

  mutating func clearPassed() {
    passedIDs = []
    isEndOfSwipe = false
  }

  mutating func update(ids: [UUID], front: UUID, passed: Int) {
    guard let index = ids.firstIndex(of: front) else {
      pages = []
      return
    }
    let shown = (index + passed - 1)...(index + passed + 1)
    if let old = self.front, old != front {
      left = nil
      if !isEndOfSwipe { passedIDs = [] }
      let steps = index - (ids.firstIndex(of: old) ?? index)
      if abs(steps) > 1, !isEndOfSwipe {
        left = Page(id: old, place: frontPlace)
        frontPlace += steps.signum()
      } else {
        frontPlace += steps
        if isEndOfSwipe {
          let clampedSteps = min(max(steps, -Self.maxPassedSpan), Self.maxPassedSpan)
          let lo = max(0, min(index, index - clampedSteps))
          let hi = min(ids.count - 1, max(index, index - clampedSteps))
          if lo <= hi {
            passedIDs.formUnion(ids[lo...hi])
          }
        }
      }
      isEndOfSwipe = false
    }
    self.front = front
    let near = ids.indices.filter {
      $0 == index || shown.contains($0) || passedIDs.contains(ids[$0])
    }.map { Page(id: ids[$0], place: frontPlace + $0 - index) }
    guard let left, ids.contains(left.id) else {
      pages = near
      return
    }
    pages = near.filter { $0.id != left.id && $0.place != left.place } + [left]
  }
}

extension Transaction {
  /// How the row comes to rest after a swipe. Nil for a Space that was chosen in another way.
  @Entry fileprivate var spaceSettling: Animation?
}

enum SpacePagerDecision {
  static let projectionTime: TimeInterval = 0.12

  /// Faster than this the row would shoot past its place.
  private static let highestStart = 18.0

  /// The row goes on with the speed it has. A spring that starts from rest would stop it for a
  /// moment when the fingers let go. `distance` is the way that is left.
  static func settling(velocity: CGFloat, distance: CGFloat) -> Animation {
    .interpolatingSpring(
      Spring(response: 0.35, dampingRatio: 0.85),
      initialVelocity: settlingStart(velocity: velocity, distance: distance))
  }

  /// The speed as a part of the way that is left, which is what a spring asks for.
  static func settlingStart(velocity: CGFloat, distance: CGFloat) -> Double {
    guard velocity.isFinite, distance.isFinite, abs(distance) > 1 else { return 0 }
    return min(max(Double(velocity / distance), -highestStart), highestStart)
  }

  static func logicalDelta(_ physicalDelta: CGFloat, isRightToLeft: Bool) -> CGFloat {
    isRightToLeft ? -physicalDelta : physicalDelta
  }

  static func rubberBand(_ offset: CGFloat, index: Int, count: Int, width: CGFloat) -> CGFloat {
    guard width.isFinite, width > 0, count > 1, (0..<count).contains(index), offset.isFinite
    else { return 0 }
    let minOffset = -CGFloat(count - 1 - index) * width
    let maxOffset = CGFloat(index) * width
    if offset < minOffset { return minOffset - resistance(minOffset - offset, width: width) }
    if offset > maxOffset { return maxOffset + resistance(offset - maxOffset, width: width) }
    return offset
  }

  private static func resistance(_ distance: CGFloat, width: CGFloat) -> CGFloat {
    width * ((0.55 * distance) / (width + 0.55 * distance))
  }

  static func targetIndex(
    index: Int, count: Int, offset: CGFloat, velocity: CGFloat, width: CGFloat
  ) -> Int {
    guard count > 0, width > 0 else { return index }
    let current = min(max(index, 0), count - 1)
    // Long drags can pass several Spaces. A single fast sample adds at most one more.
    guard offset.isFinite, velocity.isFinite else { return current }
    let projected = offset + min(width, max(-width, velocity * projectionTime))
    guard projected.isFinite else { return current }
    let target = Double(current) + Double((-projected / width).rounded())
    guard target.isFinite else { return current }
    if target <= 0 { return 0 }
    if target >= Double(count - 1) { return count - 1 }
    return Int(target)
  }
}

/// Shows the Spaces side by side. Only the few that can come into view are built, because each frame
/// of a swipe moves all that are, and there can be tens of Spaces.
struct SpacePager<Content: View>: View {
  let store: BrowserStore
  let state: SpacePagerState
  let reduceMotion: Bool
  @ViewBuilder let content: (BrowserSpace) -> Content

  var body: some View {
    GeometryReader { geometry in
      let spaces = store.session.spaces
      let row = state.pages(among: spaces.map(\.id), front: store.session.selectedSpaceID)
      ZStack(alignment: .leading) {
        ForEach(row.pages) { page in
          if let space = spaces.first(where: { $0.id == page.id }) {
            content(space)
              .frame(width: geometry.size.width)
              .offset(x: CGFloat(page.place) * geometry.size.width)
              .animation(nil, value: page.place)
              .transition(.identity)
              .allowsHitTesting(space.id == store.session.selectedSpaceID)
              .accessibilityHidden(space.id != store.session.selectedSpaceID)
          }
        }
      }
      .offset(
        x: -CGFloat(row.frontPlace) * geometry.size.width + state.offset
      )
      .frame(width: geometry.size.width, alignment: .leading)
      .transaction { if let settling = $0.spaceSettling { $0.animation = settling } }
      .animation(
        reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.85),
        value: store.session.selectedSpaceID
      )
      .clipped()
      .onAppear { update(geometry.size.width) }
      .onChange(of: geometry.size.width) { _, width in update(width) }
      .onChange(of: reduceMotion) { _, _ in update(geometry.size.width) }
    }
  }

  private func update(_ width: CGFloat) {
    if state.width != width { state.width = width }
    if state.reduceMotion != reduceMotion { state.reduceMotion = reduceMotion }
  }
}
