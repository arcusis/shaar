// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ImageIO
import SwiftUI

/// The two landscapes, by day and by night. A picture is read once, when it is first shown, and
/// its memory is free again when the gate goes away with its owner.
@MainActor
final class GatePictures {
  enum Name: String, CaseIterable {
    case beforeDay = "before-day"
    case beforeNight = "before-night"
    case beyondDay = "beyond-day"
    case beyondNight = "beyond-night"
  }

  private(set) lazy var grain = GateGrain.makeTile()
  private var images: [Name: CGImage] = [:]

  func image(_ name: Name) -> Image? {
    images[name] = images[name] ?? Self.read(name)
    return images[name].map { Image(decorative: $0, scale: 1) }
  }

  static func file(_ name: Name) -> URL {
    Bundle.main.url(forResource: name.rawValue, withExtension: "webp", subdirectory: "Gate")
      ?? URL(filePath: "Resources/Gate/\(name.rawValue).webp")
  }

  /// Unpacked at once, so that no frame of the walk waits for it.
  private static func read(_ name: Name) -> CGImage? {
    let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
    return CGImageSourceCreateWithURL(file(name) as CFURL, nil).flatMap {
      CGImageSourceCreateImageAtIndex($0, 0, options)
    }
  }
}

/// The picture around the import: the gate in its landscape, and the walk through it. It has no
/// words and no buttons. In Hebrew the whole picture is mirrored.
struct GateScene: View, Animatable {
  /// What the picture still covers while the window comes out from behind it.
  struct Closing: Equatable {
    let frame: CGRect
    let radius: Double

    var path: Path { Path(roundedRect: frame, cornerRadius: radius, style: .continuous) }
  }

  var motion: GateMotion
  /// One for each Space, see `GateShape.stonePlaces`.
  let stones: [CGPoint]
  let pictures: GatePictures
  var titleBarHeight = 40.0
  var sidebarWidth = 200.0
  /// The picture cuts itself. A mask around it would have macOS cut every moving picture once more.
  var closing: Closing?
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.layoutDirection) private var layoutDirection
  @Environment(\.displayScale) private var displayScale

  nonisolated var animatableData: GateMotion.AnimatableData {
    get { motion.animatableData }
    set { motion.animatableData = newValue }
  }

  var body: some View {
    let palette = GatePalette(isNight: colorScheme == .dark)
    let before = pictures.image(palette.isNight ? .beforeNight : .beforeDay)
    let tile = pictures.grain
    let beyond = pictures.image(palette.isNight ? .beyondNight : .beyondDay)
    Canvas(opaque: closing == nil) { context, size in
      if layoutDirection == .rightToLeft {
        context.translateBy(x: size.width, y: 0)
        context.scaleBy(x: -1, y: 1)
      }
      if let closing, closing.radius > 0 { context.clip(to: closing.path) }
      let layout = GateLayout(
        size: size, titleBarHeight: titleBarHeight, sidebarWidth: sidebarWidth)
      GateScenePainter(
        layout: layout, motion: motion, stones: stones, palette: palette,
        grain: GateGrain(tile: tile, pixelsPerPoint: displayScale),
        before: before, beyond: beyond
      ).draw(in: &context)
    }
    .accessibilityHidden(true)
  }
}

/// One frame of the picture, from the back to the front.
struct GateScenePainter {
  let layout: GateLayout
  let motion: GateMotion
  let stones: [CGPoint]
  let palette: GatePalette
  let grain: GateGrain
  let before: Image?
  let beyond: Image?

  private typealias Curve = GateCurve
  private var camera: GateCamera { GateCamera(layout, motion) }
  private var window: CGRect { CGRect(origin: .zero, size: layout.size) }

  func draw(in context: inout GraphicsContext) {
    let camera = camera
    // The last picture has a hole nowhere, so it needs nothing in front of it.
    guard camera.isInFront(of: GateShape.back), motion.walk <= 0.86 else {
      drawBeyond(in: &context)
      return
    }
    context.fill(Path(window), with: .color(palette.pick(0xBFDFDD, 0x1E4A47).color))
    drawBefore(camera, in: &context)
    let ground = GateGround(layout: layout, camera: camera, palette: palette, grain: grain)
    ground.draw(in: &context)
    var opening = context
    opening.clip(to: camera.filled(GateShape.opening))
    drawBeyond(in: &opening)
    let gate = GatePainter(
      camera: camera, palette: palette, light: motion.light, grain: grain, window: window)
    gate.draw(in: &context)
    gate.drawSockets(stones, in: &context)
    ground.drawGrass(in: &context)
    drawWalker(camera, in: context)
  }

  /// The sky and the hills around the gate. The picture keeps its size beside the gate, because
  /// the gate covers what is not meant to be seen in it. In other windows its even sky goes on
  /// above it, and its edges are mirrored.
  private func drawBefore(_ camera: GateCamera, in context: inout GraphicsContext) {
    guard let before, camera.isInFront(of: 0) else { return }
    let foot = camera.point(0, 0, 0)
    let scale = 0.9 * camera.scale(at: 0)
    let frame = CGRect(
      x: foot.x - 1_000 * scale, y: foot.y - 772 * scale, width: 1_550 * scale,
      height: 1_050 * scale)
    grain.draw(on: Path(window), strength: palette.pick(0.5, 0.3), in: context)
    context.draw(before, in: frame)
    if frame.minX > 0 { drawMirrored(before, in: frame, at: frame.minX, context: context) }
    if frame.maxX < window.maxX {
      drawMirrored(before, in: frame, at: frame.maxX, context: context)
    }
  }

  private func drawMirrored(
    _ picture: Image, in frame: CGRect, at edge: Double, context: GraphicsContext
  ) {
    var mirrored = context
    mirrored.translateBy(x: 2 * edge, y: 0)
    mirrored.scaleBy(x: -1, y: 1)
    mirrored.draw(picture, in: frame)
  }

  private func drawWalker(_ camera: GateCamera, in context: GraphicsContext) {
    guard let person else { return }
    GateWalker(palette: palette, stride: motion.walk * 9, opacity: person.opacity).draw(
      at: person.feet, height: person.height, in: context)
  }

  struct Person: Equatable {
    let feet: CGPoint
    let height: Double
    var opacity = 1.0
  }

  /// The person stands beside the path, steps onto it and walks in ahead of us. The picture of the
  /// other side has the person in it, so this one goes out when that one is near.
  var person: Person? {
    let walk = motion.walk
    let gone = Curve.part(walk, from: 0.4, to: 0.48)
    let depth = Curve.mix(-74, 1_500, Curve.smooth(Curve.part(walk, from: 0.03, to: 0.5)))
    guard gone < 1, camera.isInFront(of: depth) else { return nil }
    // With many stones the piers are full, and the person stands beside them.
    let aside = stones.count > 11 ? -176.0 : -214
    let x = Curve.mix(aside, -8, Curve.smooth(Curve.part(walk, from: 0, to: 0.2)))
    return Person(
      feet: camera.point(x, 0, depth), height: 92 * camera.scale(at: depth), opacity: 1 - gone)
  }

  /// The person on the other side, at the end of the shadow of the gate.
  var arrivedPerson: Person {
    let frame = beyondFrame
    let page = layout.size.width - layout.sidebarWidth
    return Person(
      feet: Self.meadow(0.02, 0.86, in: frame), height: 74 * layout.unit * frame.width / page)
  }

  /// A point of the meadow behind the gate: `side` across the shadow, `up` along it.
  private static func meadow(_ side: Double, _ up: Double, in frame: CGRect) -> CGPoint {
    let part = 1 - 1 / (1 + up * 2.1)
    let middle = frame.minX + frame.width * 0.515
    return CGPoint(
      x: middle + side * frame.width * Curve.mix(0.36, 0.1, part) + frame.width * 0.05 * part,
      y: Curve.mix(frame.maxY, frame.minY + frame.height * 0.785, part / 0.68))
  }

  // MARK: - Beyond the gate

  /// First small in the opening, then the whole window, at the end the page of the window.
  var beyondFrame: CGRect {
    let unit = layout.unit
    let size = layout.size
    let camera = camera
    let far = camera.point(0, 0, GateShape.back)
    let width = 900 * unit * (1 + 0.05 * motion.nearness)
    let start = square(x: far.x - width / 2, y: far.y - width * 0.68, width: width)
    let whole = max(size.width, size.height / 0.885)
    let full = square(
      x: (size.width - whole) / 2, y: size.height - whole * 0.885, width: whole)
    // The person stands a little above the lower edge of the page, whatever its form is.
    let pageWidth = size.width - layout.sidebarWidth
    let feet = 0.7626
    let wide = max(pageWidth, 1.08 * (size.height - 20 - layout.titleBarHeight) / feet)
    let page = square(
      x: layout.sidebarWidth - (wide - pageWidth) * 0.43, y: size.height - 20 - wide * feet,
      width: wide)
    let inside = Curve.smooth(Curve.part(motion.walk, from: 0.05, to: 0.52))
    let last = Curve.smooth(Curve.part(motion.walk, from: 0.72, to: 1))
    return blend(blend(start, full, inside), page, last)
  }

  private func square(x: Double, y: Double, width: Double) -> CGRect {
    CGRect(x: x, y: y, width: width, height: width * 900 / 940)
  }

  private func blend(_ from: CGRect, _ to: CGRect, _ part: Double) -> CGRect {
    CGRect(
      x: Curve.mix(from.minX, to.minX, part), y: Curve.mix(from.minY, to.minY, part),
      width: Curve.mix(from.width, to.width, part),
      height: Curve.mix(from.height, to.height, part))
  }

  private func drawBeyond(in context: inout GraphicsContext) {
    let frame = beyondFrame
    if let beyond { context.draw(beyond, in: frame) }
    // The light on the other side: strong while it is far away, gone when the person stands in it.
    let far = 1 - Curve.smooth(Curve.part(motion.walk, from: 0.42, to: 0.86))
    let veil =
      palette.isNight
      ? GateColor(0xE4D696).opacity(far * 0.18) : GateColor(0xFFF9E2).opacity(far * 0.52)
    context.fill(Path(window), with: .color(veil))
    drawArrival(in: frame, context: &context)
  }

  /// Behind the person stands the gate: its long shadow lies on the meadow, and the opening is a
  /// path of light.
  private func drawArrival(in frame: CGRect, context: inout GraphicsContext) {
    guard motion.walk >= 0.45 else { return }
    let place = { Self.meadow($0, $1, in: frame) }
    let shape = { (half: Double, height: Double) -> Path in
      var path = Path()
      path.addLines([place(-half, 0), place(-half, height)])
      for index in 0...24 {
        let angle = Double.pi * (1 - Double(index) / 24)
        path.addLine(to: place(cos(angle) * half, height + sin(angle) * half * 0.5))
      }
      path.addLine(to: place(half, 0))
      path.closeSubpath()
      return path
    }
    var arrival = context
    arrival.opacity = Curve.smooth(Curve.part(motion.walk, from: 0.6, to: 0.9))
    let opening = shape(0.62, 1.15)
    var shadow = shape(1.05, 1.3)
    shadow.addPath(opening)
    let dark =
      palette.isNight ? GateColor(0x021211).opacity(0.42) : GateColor(0x143A2E).opacity(0.4)
    let light =
      palette.isNight ? GateColor(0xECDEA0).opacity(0.13) : GateColor(0xFFEEB2).opacity(0.3)
    arrival.fill(shadow, with: .color(dark), style: FillStyle(eoFill: true))
    arrival.fill(opening, with: .color(light))
    let person = arrivedPerson
    GateWalker(palette: palette, shadow: .towardsTheLight).draw(
      at: person.feet, height: person.height, in: arrival)
  }
}
