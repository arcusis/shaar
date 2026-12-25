// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Draws what the gate stands on: the hill, the path that leads through it, the shadow and the grass.
struct GateGround {
  let layout: GateLayout
  let camera: GateCamera
  let palette: GatePalette
  let grain: GateGrain

  private typealias Curve = GateCurve

  func draw(in context: inout GraphicsContext) {
    let hill = hillPath
    drawHill(hill, in: &context)
    drawPath(in: &context)
    var meadow = context
    meadow.clip(to: hill)
    drawShadow(in: &meadow)
  }

  // MARK: - Hill

  /// A point of the ridge, `height` above the ground beside the gate.
  private func ridge(_ x: Double, _ height: Double) -> CGPoint {
    let place = camera.point(x, 0, 0)
    return CGPoint(x: place.x, y: place.y - height * camera.focus / max(20, camera.distance))
  }

  private var hillPath: Path {
    var path = Path()
    path.move(to: ridge(-760, -250))
    path.addCurve(to: ridge(-250, 24), control1: ridge(-600, -120), control2: ridge(-500, 18))
    path.addCurve(to: ridge(330, 22), control1: ridge(-60, 30), control2: ridge(160, 30))
    path.addCurve(to: ridge(900, -150), control1: ridge(520, 8), control2: ridge(640, -40))
    path.addLine(to: CGPoint(x: layout.size.width + 900, y: layout.size.height + 900))
    path.addLine(to: CGPoint(x: -900, y: layout.size.height + 900))
    path.closeSubpath()
    return path
  }

  private func drawHill(_ hill: Path, in context: inout GraphicsContext) {
    let top = ridge(0, 30).y
    context.fill(
      hill,
      with: .linearGradient(
        Gradient(colors: [
          palette.pick(0xBCCB6C, 0x2C6456).color, palette.pick(0x7DA252, 0x12362E).color,
        ]), startPoint: CGPoint(x: 0, y: top),
        endPoint: CGPoint(x: 0, y: top + 190 * layout.unit)))
    var meadow = context
    meadow.clip(to: hill)
    var rows = Path()
    for x in stride(from: -1100.0, to: 1300, by: 74) {
      rows.move(to: camera.point(x, 0, 60))
      rows.addLine(to: camera.point(x * 1.12 - 90, 0, max(-420, 40 - camera.distance)))
    }
    let row = palette.isNight ? GateColor(0xBED6AA).opacity(0.1) : GateColor(0xF6F4CD).opacity(0.42)
    meadow.stroke(rows, with: .color(row), lineWidth: 1.5 * layout.unit)
    grain.draw(on: hill, strength: palette.pick(0.5, 0.3), in: context)
    drawBushes(in: &context)
  }

  private func drawBushes(in context: inout GraphicsContext) {
    var numbers = GateNumbers(seed: 9)
    var bushes = Path()
    for x in stride(from: -640.0, to: 860, by: 17) {
      let place = ridge(x, bushHeight(at: x))
      let width = (9 + numbers.next() * 7) * layout.unit
      let height = (2.4 + numbers.next() * 2.2) * layout.unit
      bushes.addEllipse(
        in: CGRect(
          x: place.x - width, y: place.y + 2 - height, width: 2 * width, height: 2 * height))
    }
    context.fill(bushes, with: .color(palette.pick(0x5F8A4B, 0x1B463B).color))
  }

  private func bushHeight(at x: Double) -> Double {
    if x < -250 {
      let part = Curve.part(x, from: -760, to: -250)
      return Curve.mix(-250, 24, 1 - pow(1 - part, 2.1))
    }
    if x > 330 {
      let part = 1 - Curve.part(x, from: 330, to: 900)
      return Curve.mix(-150, 22, 1 - pow(1 - part, 1.7))
    }
    return 26
  }

  // MARK: - Path

  /// One edge of the way, from behind the gate to the feet of the viewer. The way bends a little.
  private func edge(_ side: Double, inset: Double = 0) -> [(x: Double, depth: Double)] {
    let start = max(-430, 40 - camera.distance)
    return (0..<16).map { index in
      let depth = Curve.mix(GateShape.back, start, Double(index) / 15)
      let bend = depth < 0 ? -0.00042 * depth * depth : 0
      let width = Curve.mix(92, 104, Curve.part(depth, from: 0, to: -430))
      return (side * (width - inset) + bend, depth)
    }
  }

  private func drawPath(in context: inout GraphicsContext) {
    let first = GateShape.arches[0]
    let floor = [
      camera.point(-first.radius, 0, 0), camera.point(first.radius, 0, 0),
      camera.point(GateShape.opening.radius, 0, GateShape.back),
      camera.point(-GateShape.opening.radius, 0, GateShape.back),
    ]
    context.fill(
      camera.polygon(floor), with: .color(palette.pick(0x7B9A50, 0x17433A).color))
    let way = (edge(-1) + edge(1).reversed()).map { camera.point($0.x, 0, $0.depth) }
    let sand = camera.polygon(way)
    let stops: [Gradient.Stop] = [
      .init(color: palette.pick(0xFFF2CC, 0x9A9566).color, location: 0),
      .init(
        color: palette.pick(0xF2D59D, 0x4D7061).color, location: palette.pick(0.3, 0.25)),
      .init(color: palette.pick(0xEDCA8B, 0x30564B).color, location: 1),
    ]
    let start = max(-430, 40 - camera.distance)
    context.fill(
      sand,
      with: .linearGradient(
        Gradient(stops: stops),
        startPoint: CGPoint(x: 0, y: camera.point(0, 0, GateShape.back).y),
        endPoint: CGPoint(x: 0, y: camera.point(0, 0, start).y)))
    grain.draw(on: sand, strength: palette.pick(0.5, 0.3), in: context)
    drawLightLine(in: &context)
    drawTufts(in: &context)
  }

  /// The light line on the way, as in all landscapes of the brand.
  private func drawLightLine(in context: inout GraphicsContext) {
    var line = Path()
    line.addLines(edge(1, inset: 34).map { camera.point($0.x, 0, $0.depth) })
    let color =
      palette.isNight ? GateColor(0xECE4B4).opacity(0.22) : GateColor(0xFFFCEC).opacity(0.85)
    context.stroke(
      line, with: .color(color), style: StrokeStyle(lineWidth: 3 * layout.unit, lineCap: .round))
  }

  /// Tufts along the way, so that sand and meadow meet softly.
  private func drawTufts(in context: inout GraphicsContext) {
    var numbers = GateNumbers(seed: 21)
    var tufts = Array(repeating: Path(), count: palette.tufts.count)
    for side in [-1.0, 1] {
      for (x, depth) in edge(side) where depth <= -6 {
        for index in 0..<7 {
          let far = depth - Double(index) * 4.3
          let place = camera.point(x + side * numbers.next() * 5, 0, far)
          let scale = camera.scale(at: far)
          let color = Int(numbers.next() * Double(tufts.count))
          let width = (3 + numbers.next() * 7) * scale
          let height = (0.9 + numbers.next() * 1.1) * scale
          tufts[color].addEllipse(
            in: CGRect(
              x: place.x - width, y: place.y - height, width: 2 * width, height: 2 * height))
        }
      }
    }
    for (path, color) in zip(tufts, palette.tufts) { context.fill(path, with: .color(color.color)) }
  }

  // MARK: - Shadow and grass

  /// The shadow of the gate on the ground, to the left and a little towards the viewer.
  private func drawShadow(in context: inout GraphicsContext) {
    guard camera.isInFront(of: -170) else { return }
    // One shape around the opening. Two shapes with a common edge would leave a line on the way.
    let shadow = camera.polygon(
      fallenArch(GateShape.rimRadius, 300) + fallenArch(176, 330).reversed())
    let color =
      palette.isNight ? GateColor(0x031412).opacity(0.4) : GateColor(0x184742).opacity(0.36)
    context.fill(shadow, with: .color(color))
  }

  /// An arch lying on the ground, from its left foot to its right one.
  private func fallenArch(_ radius: Double, _ height: Double) -> [CGPoint] {
    let crown = (0...28).map { index in
      let angle = Double.pi * (1 - Double(index) / 28)
      return fallen(cos(angle) * radius, height + sin(angle) * radius)
    }
    return [fallen(-radius, 0)] + crown + [fallen(radius, 0)]
  }

  private func fallen(_ x: Double, _ height: Double) -> CGPoint {
    camera.point(x - height * 0.5, 0, -height * 0.58)
  }

  /// Blades of grass over the feet: the gate grows out of the meadow.
  func drawGrass(in context: inout GraphicsContext) {
    var numbers = GateNumbers(seed: 5)
    let arches = GateShape.arches
    let rows: [(from: Double, to: Double, depth: Double, count: Int)] = [
      (arches[0].radius - 14, GateShape.rimRadius + 40, -22, 120),
      (arches[1].radius - 8, arches[0].radius - 2, 66, 26),
      (arches[2].radius - 6, arches[1].radius, 138, 20),
    ]
    let style = { StrokeStyle(lineWidth: $0, lineCap: .round) }
    for row in rows {
      for side in [-1.0, 1] {
        var blades = Array(repeating: Path(), count: palette.grass.count)
        for _ in 0..<row.count {
          let x = side * Curve.mix(row.from, row.to, numbers.next())
          let height = 5 + numbers.next() * 13
          let lean = numbers.next() * 7 - 1
          let depth = row.depth - numbers.next() * 16
          let color = Int(numbers.next() * Double(blades.count))
          guard camera.isInFront(of: depth) else { continue }
          blades[color].move(to: camera.point(x, -3, depth))
          blades[color].addLine(to: camera.point(x + lean, height, depth))
        }
        guard camera.isInFront(of: row.depth) else { continue }
        let width = 1.7 * camera.scale(at: row.depth - 8)
        for (path, color) in zip(blades, palette.grass) {
          context.stroke(path, with: .color(color.color), style: style(width))
        }
      }
    }
  }
}
