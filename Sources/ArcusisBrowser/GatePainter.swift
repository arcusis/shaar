// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Draws the gate: every surface of its four arches, with the light from the upper right.
struct GatePainter {
  let camera: GateCamera
  let palette: GatePalette
  let light: Double
  let grain: GateGrain
  /// Close to the gate, its nearest arches are many times larger than the window and out of sight.
  /// They are left out, because painting them holds up the walk.
  let window: CGRect

  private var isNight: Bool { palette.isNight }

  func draw(in context: inout GraphicsContext) {
    for index in GateShape.arches.indices.reversed() {
      drawReveal(index, in: &context)
      drawFace(index, in: &context)
    }
    drawRim(in: &context)
    for index in GateShape.arches.indices.reversed() { drawPlinth(index, in: &context) }
    guard camera.isInFront(of: -12), !camera.opening(GateShape.opening, surrounds: window) else {
      return
    }
    let front = GateShape.Arch(radius: GateShape.rimRadius + 7, rise: 300, depth: -12)
    grain.draw(
      on: camera.band(front, GateShape.opening), strength: palette.pick(0.4, 0.3), in: context)
  }

  /// The round sockets in which the stones of the Spaces sit.
  func drawSockets(_ places: [CGPoint], in context: inout GraphicsContext) {
    guard camera.isInFront(of: -40) else { return }
    let scale = camera.scale(at: 0)
    let radius = 23 * scale
    let floor = GatePalette.socket.mixed(with: .shade, palette.pick(0, 0.3)).color
    for place in places {
      let center = camera.point(place.x, place.y, 0)
      context.fill(circle(center, radius), with: .color(floor))
      context.stroke(
        arc(center, radius - 0.6, from: 1.05, to: 1.95),
        with: .color(GateColor(0x031613).opacity(0.5)), lineWidth: 1.6 * scale)
      context.stroke(
        arc(center, radius, from: 0.1, to: 0.9), with: .color(GateColor.glint.opacity(0.3)),
        lineWidth: 1.2 * scale)
    }
  }

  // MARK: - Surfaces

  /// The way through one arch, in slices from the back to the front.
  private func drawReveal(_ index: Int, in context: inout GraphicsContext) {
    let arch = GateShape.arches[index]
    let isLast = index == GateShape.arches.count - 1
    let next = isLast ? GateShape.back : GateShape.arches[index + 1].depth
    let slices = camera.distance > 700 ? 7 : 18
    for slice in (0..<slices).reversed() {
      let part = Double(slice) / Double(slices)
      let front = GateCurve.mix(arch.depth, next, part)
      guard camera.isInFront(of: front) else { continue }
      // One slice reaches under the next one, so no light comes through between them.
      let back = min(next, GateCurve.mix(arch.depth, next, part + 2 / Double(slices)))
      let near = GateShape.Arch(radius: arch.radius, rise: arch.rise, depth: front)
      let far = GateShape.Arch(radius: arch.radius, rise: arch.rise, depth: back)
      guard !camera.opening(far, surrounds: window) else { continue }
      let paint = revealPaint(
        GatePalette.reveals[index], at: near, darkness: isLast ? 0.4 * (1 - part) : part,
        light: light * palette.pick(1, 0.5))
      context.fill(camera.band(near, far), with: paint)
    }
  }

  /// What looks to the right is lit, what looks to the left lies in shade.
  private func revealPaint(
    _ color: GateColor, at arch: GateShape.Arch, darkness: Double, light: Double
  ) -> GraphicsContext.Shading {
    let lit = color.mixed(with: GateColor(0xB7D879), 0.36 * light)
    let dark = color.mixed(with: GateColor(0x1B5140), 0.52)
    func stop(_ color: GateColor, _ place: Double) -> Gradient.Stop {
      .init(color: color.mixed(with: .shade, 0.34 * darkness).color, location: place)
    }
    let gradient = Gradient(stops: [
      stop(lit, 0), stop(lit, 0.27), stop(color.mixed(with: dark, 0.35), 0.5), stop(dark, 0.68),
      stop(dark, 1),
    ])
    return .conicGradient(
      gradient, center: camera.point(0, arch.rise, arch.depth), angle: .degrees(90))
  }

  private func drawFace(_ index: Int, in context: inout GraphicsContext) {
    let arch = GateShape.arches[index]
    guard camera.isInFront(of: arch.depth), !camera.opening(arch, surrounds: window) else {
      return
    }
    let around = index == 0 ? nil : GateShape.arches[index - 1]
    let outer = GateShape.Arch(
      radius: around?.radius ?? GateShape.outerRadius, rise: around?.rise ?? GateShape.outerRise,
      depth: arch.depth)
    let face = camera.band(outer, arch)
    context.fill(face, with: facePaint(GatePalette.faces[index]))
    var inside = context
    inside.clip(to: face)
    drawJoints(from: arch, to: outer, count: index == 0 ? 13 : 15, in: &inside)
    drawCastShadow(of: outer, inset: index == 0 ? 6 : 0, in: &inside)
    drawEdge(of: arch, in: &context)
  }

  private func facePaint(_ color: GateColor) -> GraphicsContext.Shading {
    let top = camera.point(0, 600, 0).y
    let foot = camera.point(0, 0, 0).y
    let gradient = Gradient(stops: [
      .init(
        color: color.mixed(with: isNight ? .night : .shade, palette.pick(0.12, 0.5)).color,
        location: 0),
      .init(color: color.mixed(with: .night, palette.pick(0, 0.42)).color, location: 0.55),
      .init(
        color: color.mixed(with: isNight ? .night : .sun, palette.pick(0.12, 0.36)).color,
        location: 1),
    ])
    return .linearGradient(
      gradient, startPoint: CGPoint(x: camera.center.x - 200, y: top),
      endPoint: CGPoint(x: camera.center.x + 260, y: foot))
  }

  /// Joints between the stones: rays in the round part, courses in the piers.
  private func drawJoints(
    from arch: GateShape.Arch, to outer: GateShape.Arch, count: Int,
    in context: inout GraphicsContext
  ) {
    let scale = camera.scale(at: arch.depth)
    let center = camera.point(0, arch.rise, arch.depth)
    let inner = arch.radius - 4
    let reach = outer.radius + 30
    var lines = Path()
    for index in 0...count {
      let angle = Double.pi * (1 + Double(index) / Double(count))
      let ray = CGPoint(x: cos(angle) * scale, y: sin(angle) * scale)
      lines.move(to: CGPoint(x: center.x + ray.x * inner, y: center.y + ray.y * inner))
      lines.addLine(to: CGPoint(x: center.x + ray.x * reach, y: center.y + ray.y * reach))
    }
    for height in stride(from: arch.rise - 60, to: 40, by: -60) {
      for side in [-1.0, 1] {
        lines.move(to: camera.point(side * inner, height, arch.depth))
        lines.addLine(to: camera.point(side * reach, height, arch.depth))
      }
    }
    context.stroke(
      lines, with: .color(GatePalette.joint.opacity(0.17)), lineWidth: max(0.8, 1.1 * scale))
  }

  /// The arch in front throws its shadow on this one.
  private func drawCastShadow(
    of outer: GateShape.Arch, inset: Double, in context: inout GraphicsContext
  ) {
    let scale = camera.scale(at: outer.depth)
    let lit = GateShape.Arch(radius: outer.radius - inset, rise: outer.rise, depth: outer.depth)
    var shadow = Path(CGRect(x: -4_000, y: -4_000, width: 12_000, height: 12_000))
    shadow.addPath(camera.shifted(x: -9 * scale, y: 10 * scale).filled(lit))
    context.fill(
      shadow, with: .color(GateColor(0x061E1B).opacity(0.34)), style: FillStyle(eoFill: true))
  }

  /// A thin edge catches the light on the left and at the crown.
  private func drawEdge(of arch: GateShape.Arch, in context: inout GraphicsContext) {
    let gradient = Gradient(stops: [
      .init(color: GateColor.glint.opacity(0.5), location: 0),
      .init(color: GateColor.glint.opacity(0.42), location: 0.45),
      .init(color: GateColor.glint.opacity(0.08), location: 0.62),
      .init(color: GateColor.glint.opacity(0.05), location: 1),
    ])
    let line = GateShape.Arch(radius: arch.radius + 0.6, rise: arch.rise, depth: arch.depth)
    context.stroke(
      camera.outline(line),
      with: .conicGradient(
        gradient, center: camera.point(0, arch.rise, arch.depth), angle: .degrees(90)),
      lineWidth: max(1, 1.3 * camera.scale(at: arch.depth)))
  }

  private func drawRim(in context: inout GraphicsContext) {
    let inner = GateShape.outerRadius - 8
    let behindRim = GateShape.Arch(radius: inner, rise: 300, depth: 0)
    guard camera.isInFront(of: -12), !camera.opening(behindRim, surrounds: window) else { return }
    let outside = GateShape.Arch(radius: GateShape.rimRadius, rise: 300, depth: -12)
    let front = GateShape.Arch(radius: inner, rise: 300, depth: -12)
    let center = GateShape.Arch(radius: GateShape.outerRadius, rise: 300, depth: -12)
    context.fill(
      camera.band(front, behindRim),
      with: revealPaint(GatePalette.rim, at: center, darkness: 0.2, light: 0.6))
    context.fill(
      camera.band(outside, front),
      with: .color(GatePalette.rim.mixed(with: .night, palette.pick(0, 0.45)).color))
    let line = GateShape.Arch(radius: GateShape.rimRadius - 0.5, rise: 300, depth: -12)
    context.stroke(
      camera.outline(line), with: .color(GateColor.glint.opacity(0.26)), lineWidth: 1)
  }

  /// The feet of an arch: a front and the side that looks into the gate.
  private func drawPlinth(_ index: Int, in context: inout GraphicsContext) {
    let isFront = index == 0
    let arch = GateShape.arches[index]
    let front = arch.depth - (isFront ? 18 : 6)
    let height = isFront ? 34.0 : 26.0
    let inner = arch.radius - 3
    let farSide = GateShape.Arch(radius: inner, rise: arch.rise, depth: arch.depth + 60)
    guard camera.isInFront(of: front), !camera.opening(farSide, surrounds: window) else { return }
    let outer = isFront ? GateShape.rimRadius + 6 : GateShape.arches[index - 1].radius
    let color =
      isFront ? GatePalette.rim : GatePalette.faces[index].mixed(with: .shade, 0.25)
    for side in [-1.0, 1] {
      let isLit = side < 0
      let wall = [
        camera.point(side * inner, 0, front), camera.point(side * inner, height, front),
        camera.point(side * inner, height, arch.depth + 60),
        camera.point(side * inner, 0, arch.depth + 60),
      ]
      let face = [
        camera.point(side * inner, 0, front), camera.point(side * inner, height, front),
        camera.point(side * outer, height, front), camera.point(side * outer, 0, front),
      ]
      context.fill(
        camera.polygon(wall),
        with: .color(color.mixed(with: isLit ? .sun : .shade, isLit ? 0.26 : 0.45).color))
      context.fill(
        camera.polygon(face),
        with: .color(color.mixed(with: .shade, palette.pick(0, 0.3)).color))
      var top = Path()
      top.move(to: CGPoint(x: face[1].x, y: face[1].y + 0.5))
      top.addLine(to: CGPoint(x: face[2].x, y: face[2].y + 0.5))
      context.stroke(top, with: .color(GateColor.glint.opacity(0.22)), lineWidth: 1)
    }
  }

  private func circle(_ center: CGPoint, _ radius: Double) -> Path {
    Path(
      ellipseIn: CGRect(
        x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius))
  }

  /// `from` and `to` are parts of half a turn.
  private func arc(_ center: CGPoint, _ radius: Double, from: Double, to: Double) -> Path {
    var path = Path()
    path.addArc(
      center: center, radius: radius, startAngle: .radians(from * .pi),
      endAngle: .radians(to * .pi), clockwise: false)
    return path
  }
}
