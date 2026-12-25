// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Where everything is at each moment of the walk through the gate: the stones fly into the foot of
/// the sidebar, the sidebar goes to its place, and the window closes around the last picture.
struct ImportGateWalk {
  static let duration = 3.6
  static let sidebarWidth = Double(BrowserChromeLayout.sidebarWidth)

  let layout: GateLayout
  let page: CGRect
  let motion: GateMotion

  private typealias Curve = GateCurve
  private var walk: Double { motion.walk }

  init(layout: GateLayout, page: CGRect, motion: GateMotion) {
    self.layout = layout
    self.page = page
    self.motion = motion
  }

  /// Slow at the first and the last step, even between them.
  static func pace(_ time: Double) -> Double {
    Curve.mix(time, Curve.smooth(time), 0.55)
  }

  // MARK: - Sidebar

  struct Sidebar: Equatable {
    var frame: CGRect
    /// Words are never drawn smaller than at real size: the sidebar gets narrower instead.
    var zoom: Double
    /// 0 in the gate, 1 out in front of it.
    var floating: Double
    /// 0 in the gate, 1 at its place in the window.
    var docked: Double
  }

  func sidebar(height: Double) -> Sidebar {
    let docked = Curve.smooth(Curve.part(walk, from: 0.6, to: 0.98))
    // It rises over the head of the person first, then moves aside and lets them walk in.
    let risen = Curve.smooth(Curve.part(walk, from: 0, to: 0.1))
    let floating = Curve.smooth(Curve.part(walk, from: 0.06, to: 0.26))
    let standing = layout.unit * (1 + 0.09 * Curve.smooth(motion.nearness))
    let scale = Curve.mix(standing, 1, docked)
    let home = GateCamera(layout, GateMotion(nearness: motion.nearness))
      .point(0, 0, GateShape.back)
    let width = Self.sidebarWidth * scale
    let tall = min(400, height + 40)
    let x = Curve.mix(home.x, layout.size.width * 0.28, floating) - width / 2
    let y = Curve.mix(
      home.y - height * standing, layout.size.height * 0.46 - tall * layout.unit / 2, risen)
    let top = Double(page.minY - BrowserChromeLayout.pageCardInset)
    let points = Curve.mix(height, tall, risen)
    let frame = CGRect(
      x: Curve.mix(x, 0, docked), y: Curve.mix(y, top, docked), width: width,
      height: Curve.mix(points * scale, layout.size.height - top, docked))
    return Sidebar(frame: frame, zoom: max(1, scale), floating: risen, docked: docked)
  }

  // MARK: - Stones

  struct Stone: Equatable {
    var center: CGPoint
    var scale: Double
    var opacity: Double
    var hasLanded: Bool
  }

  /// Every stone starts a little after the one before it. `count` is how many come along.
  func stone(at place: CGPoint, number: Int, count: Int, sidebar: Sidebar) -> Stone {
    let start = 0.05 + (count > 1 ? 0.3 * Double(number) / Double(count - 1) : 0.1)
    let flown = Curve.smooth(Curve.part(walk, from: start, to: start + 0.3))
    let camera = GateCamera(
      layout, GateMotion(walk: min(walk, start), nearness: motion.nearness))
    let from = camera.point(place.x, place.y, 0)
    guard flown > 0 else {
      return Stone(center: from, scale: camera.scale(at: 0), opacity: 1, hasLanded: false)
    }
    let to = Self.dot(number, of: count, in: sidebar)
    let side = from.x < layout.size.width / 2 ? -1.0 : 1
    let center = CGPoint(
      x: Curve.mix(from.x, to.x, flown) + side * sin(flown * .pi) * 130 * layout.unit,
      y: Curve.mix(from.y, to.y, pow(flown, 0.8)))
    return Stone(
      center: center, scale: Curve.mix(camera.scale(at: 0), 0.42, flown),
      opacity: 1 - Curve.part(flown, from: 0.86, to: 1), hasLanded: flown > 0.92)
  }

  /// A stone that stays behind goes out before the gate is reached.
  func stayingStone(at place: CGPoint) -> Stone {
    let camera = GateCamera(layout, motion)
    guard camera.isInFront(of: 0) else {
      return Stone(center: .zero, scale: 1, opacity: 0, hasLanded: false)
    }
    return Stone(
      center: camera.point(place.x, place.y, 0), scale: camera.scale(at: 0),
      opacity: 1 - Curve.part(walk, from: 0.1, to: 0.3), hasLanded: false)
  }

  /// The place of a dot in the foot of the sidebar, which shows nine at most.
  private static func dot(_ number: Int, of count: Int, in sidebar: Sidebar) -> CGPoint {
    let shown = min(count, 9)
    let offset = (Double(min(number, shown - 1)) - Double(shown - 1) / 2) * 12
    return CGPoint(
      x: sidebar.frame.midX + offset * sidebar.zoom,
      y: sidebar.frame.maxY - 20 * sidebar.zoom)
  }

  // MARK: - Window

  /// What the picture still covers. The real window comes out from behind it.
  var picture: GateScene.Closing {
    let closed = Curve.smooth(Curve.part(walk, from: 0.72, to: 1))
    let whole = CGRect(origin: .zero, size: layout.size)
    let mix = { (from: CGFloat, to: CGFloat) in Curve.mix(from, to, closed) }
    return GateScene.Closing(
      frame: CGRect(
        x: mix(whole.minX, page.minX), y: mix(whole.minY, page.minY),
        width: mix(whole.width, page.width), height: mix(whole.height, page.height)),
      radius: closed * BrowserChromeLayout.pageCardRadius)
  }
}
