// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI

/// Scrolls the strip of Spaces while a drag rests near its left or right edge, faster the longer it
/// stays. macOS scrolls there too, but at one slow speed.
@MainActor
final class LibraryEdgeScroll {
  static let zone: CGFloat = 32
  /// Points per second, gained in each second: one card in the first one, 30 Spaces in five.
  static let acceleration: CGFloat = 650

  /// A view inside the strip.
  weak var content: NSView?
  private let pointer: (NSWindow) -> NSPoint
  private let isButtonDown: () -> Bool
  private var destination: AnyHashable?
  private var direction: CGFloat = 0
  private var held: TimeInterval = 0
  private var task: Task<Void, Never>?

  init(
    pointer: @escaping (NSWindow) -> NSPoint = { $0.mouseLocationOutsideOfEventStream },
    isButtonDown: @escaping () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }
  ) {
    self.pointer = pointer
    self.isButtonDown = isButtonDown
  }

  /// Every destination in the strip reports its drags here.
  func follow(_ phase: DropSession.Phase, over id: AnyHashable) {
    switch phase {
    case .entering, .active:
      destination = id
      if task == nil { task = Task { [weak self] in await self?.run() } }
    default:
      if destination == id { destination = nil }
    }
  }

  private func run() async {
    let clock = ContinuousClock()
    var last = clock.now
    var left: TimeInterval = 0
    // Between two cards the drag belongs to nobody for a moment.
    while isButtonDown(), left < 0.3 {
      try? await Task.sleep(for: .milliseconds(16))
      let now = clock.now
      // A pause of the app must not become a jump.
      let seconds = min((now - last) / .seconds(1), 0.05)
      last = now
      left = destination == nil ? left + seconds : 0
      if let window = content?.window { step(seconds, pointer: pointer(window)) }
    }
    destination = nil
    direction = 0
    task = nil
  }

  func step(_ seconds: TimeInterval, pointer: NSPoint) {
    guard let scrollView = content?.enclosingScrollView, let strip = scrollView.documentView
    else { return }
    let clip = scrollView.contentView
    let direction = Self.direction(
      at: clip.convert(pointer, from: nil).x - clip.bounds.minX, width: clip.bounds.width)
    if direction != self.direction { held = 0 }
    self.direction = direction
    guard direction != 0 else { return }
    held += seconds
    let end = max(strip.frame.minX, strip.frame.maxX - clip.bounds.width)
    let wanted = clip.bounds.minX + direction * Self.acceleration * held * seconds
    clip.scroll(to: NSPoint(x: min(max(wanted, strip.frame.minX), end), y: clip.bounds.minY))
    scrollView.reflectScrolledClipView(clip)
  }

  private static func direction(at x: CGFloat, width: CGFloat) -> CGFloat {
    guard (0...width).contains(x) else { return 0 }
    if x < zone { return -1 }
    return x > width - zone ? 1 : 0
  }
}

/// Tells the edge scroll which strip it moves.
struct LibraryEdgeScrollAnchor: NSViewRepresentable {
  let edgeScroll: LibraryEdgeScroll

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    edgeScroll.content = view
    return view
  }

  func updateNSView(_ view: NSView, context: Context) {}
}
