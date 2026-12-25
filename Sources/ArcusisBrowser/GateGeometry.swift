// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Curves of the movement. Everything runs from 0 to 1.
enum GateCurve {
  static func clamp(_ value: Double, _ low: Double = 0, _ high: Double = 1) -> Double {
    min(high, max(low, value))
  }

  static func mix(_ from: Double, _ to: Double, _ part: Double) -> Double {
    from + (to - from) * part
  }

  static func smooth(_ value: Double) -> Double {
    let t = clamp(value)
    return t * t * (3 - 2 * t)
  }

  /// How far a movement is between two moments of a longer one.
  static func part(_ value: Double, from: Double, to: Double) -> Double {
    clamp((value - from) / (to - from))
  }
}

/// The form of the gate: four recessed arches behind each other. One unit is one point at its front
/// in a window of 1200 by 760.
enum GateShape {
  /// `rise` is where the round part starts.
  struct Arch: Equatable {
    let radius: Double
    let rise: Double
    let depth: Double
  }

  static let arches = [
    Arch(radius: 236, rise: 300, depth: 0), Arch(radius: 214, rise: 313, depth: 72),
    Arch(radius: 192, rise: 325, depth: 144), Arch(radius: 170, rise: 341, depth: 216),
  ]
  static let back = 296.0
  static let outerRadius = 300.0
  static let outerRise = 300.0
  static let rimRadius = 314.0
  static let eyeHeight = 95.0

  static var opening: Arch {
    Arch(radius: arches[3].radius, rise: arches[3].rise, depth: back)
  }

  /// Where the stones of the Spaces sit: around the crown, and down the piers when there are many.
  static func stonePlaces(_ count: Int) -> [CGPoint] {
    let band = (outerRadius + arches[0].radius) / 2
    let round = band * .pi / 2
    let step = min(78, 2 * (round + 236) / Double(max(1, count - 1)))
    return (0..<count).map { index in
      let along = (Double(index) - Double(count - 1) / 2) * step
      let over = abs(along) - round
      guard over <= 0 else { return CGPoint(x: along < 0 ? -band : band, y: outerRise - over) }
      let angle = along / band
      return CGPoint(x: sin(angle) * band, y: outerRise + cos(angle) * band)
    }
  }
}

/// What moves in the picture.
struct GateMotion: Equatable, Animatable {
  /// 0 before the gate, 1 on the other side.
  var walk = 0.0
  /// 1 while the person chooses, a little closer to the gate.
  var nearness = 0.0
  /// How much light falls through the gate.
  var light = 1.0

  var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
    get { .init(walk, .init(nearness, light)) }
    set {
      walk = newValue.first
      nearness = newValue.second.first
      light = newValue.second.second
    }
  }
}

/// The places of the picture in a window of any size.
struct GateLayout: Equatable {
  let size: CGSize
  /// The size of one unit of the gate.
  let unit: Double
  /// The middle of the gate, and the ground it stands on.
  let axis: Double
  let base: Double
  /// The title bar and the sidebar of the window that appears at the end of the walk.
  let titleBarHeight: Double
  let sidebarWidth: Double

  init(size: CGSize, titleBarHeight: Double = 40, sidebarWidth: Double = 200) {
    self.size = size
    self.titleBarHeight = titleBarHeight
    self.sidebarWidth = sidebarWidth
    unit = max(0.6, min(size.width / 1118, size.height / 760))
    let room = GateCurve.part(unit, from: 0.68, to: 1)
    axis = size.width * GateCurve.mix(536.0 / 760, 804.0 / 1200, room)
    base = size.height - GateCurve.mix(52, 88, room) * max(1, unit)
  }
}

/// One-point perspective: an arch stays an arch, so the whole gate is made of plain paths.
struct GateCamera: Equatable {
  let focus: Double
  let distance: Double
  let x: Double
  let center: CGPoint

  init(focus: Double, distance: Double, x: Double, center: CGPoint) {
    self.focus = focus
    self.distance = distance
    self.x = x
    self.center = center
  }

  init(_ layout: GateLayout, _ motion: GateMotion) {
    let unit = layout.unit
    let near = GateCurve.smooth(motion.nearness)
    let gone = GateCurve.smooth(GateCurve.part(motion.walk, from: 0.03, to: 0.8))
    let eyeLine = layout.base - GateShape.eyeHeight * unit
    let distance = GateCurve.mix(900, 820, near)
    // The stones on the right pier stay inside a narrow window when the gate comes closer.
    let stones = (GateShape.outerRadius + 30) * 900 * unit / distance
    let beside = min(layout.axis - 30 * unit + near * 22 * unit, layout.size.width - stones)
    self.init(
      focus: 900 * unit,
      distance: GateCurve.mix(distance, -330, gone),
      x: GateCurve.mix(-30, 0, gone),
      center: CGPoint(
        x: GateCurve.mix(beside, layout.size.width / 2, gone),
        y: GateCurve.mix(eyeLine + near * 14 * unit, eyeLine - 60 * unit, gone)))
  }

  func scale(at depth: Double) -> Double { focus / max(1, depth + distance) }

  func isInFront(of depth: Double) -> Bool { depth + distance > 14 }

  func point(_ px: Double, _ py: Double, _ depth: Double) -> CGPoint {
    let scale = scale(at: depth)
    return CGPoint(
      x: center.x + (px - x) * scale, y: center.y - (py - GateShape.eyeHeight) * scale)
  }

  func shifted(x: Double, y: Double) -> GateCamera {
    GateCamera(
      focus: focus, distance: distance, x: self.x,
      center: CGPoint(x: center.x + x, y: center.y + y))
  }

  /// Whether the window lies inside the opening of this arch, so that nothing around it shows.
  func opening(_ arch: GateShape.Arch, surrounds window: CGRect) -> Bool {
    let center = point(0, arch.rise, arch.depth)
    let radius = arch.radius * scale(at: arch.depth)
    let width = max(abs(window.minX - center.x), abs(window.maxX - center.x))
    let height = max(0, center.y - window.minY)
    return window.maxY <= point(0, 0, arch.depth).y && hypot(width, height) <= radius
  }

  /// The open outline of an arch, from its left foot over the crown to its right one.
  func outline(_ arch: GateShape.Arch) -> Path {
    var path = Path()
    addOutline(arch, to: &path, isBackward: false)
    return path
  }

  func filled(_ arch: GateShape.Arch) -> Path {
    var path = outline(arch)
    path.closeSubpath()
    return path
  }

  /// The surface between two arches.
  func band(_ first: GateShape.Arch, _ second: GateShape.Arch) -> Path {
    var path = outline(first)
    addOutline(second, to: &path, isBackward: true)
    path.closeSubpath()
    return path
  }

  func polygon(_ points: [CGPoint]) -> Path {
    var path = Path()
    path.addLines(points)
    path.closeSubpath()
    return path
  }

  private func addOutline(_ arch: GateShape.Arch, to path: inout Path, isBackward: Bool) {
    let center = point(0, arch.rise, arch.depth)
    let foot = point(0, 0, arch.depth).y
    let radius = arch.radius * scale(at: arch.depth)
    let left = CGPoint(x: center.x - radius, y: foot)
    let right = CGPoint(x: center.x + radius, y: foot)
    if isBackward {
      path.addLine(to: right)
      path.addArc(
        center: center, radius: radius, startAngle: .zero, endAngle: .radians(-.pi),
        clockwise: true)
      path.addLine(to: left)
    } else {
      path.move(to: left)
      path.addArc(
        center: center, radius: radius, startAngle: .radians(.pi), endAngle: .radians(2 * .pi),
        clockwise: false)
      path.addLine(to: right)
    }
  }
}
