// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI
import Testing

@testable import ArcusisBrowser

struct GateGeometryTests {
  private let window = GateLayout(size: CGSize(width: 1200, height: 760))

  @Test func theGateStandsBesideTheWordsInEachWindow() {
    #expect(window.unit == 1)
    #expect(window.axis == 804)
    #expect(window.base == 672)
    let small = GateLayout(size: CGSize(width: 760, height: 520))
    #expect(abs(small.unit - 0.68) < 0.001)
    #expect(abs(small.axis - 536) < 1)
    #expect(abs(small.base - 468) < 1)
  }

  @Test(arguments: [
    CGSize(width: 760, height: 520), CGSize(width: 1200, height: 760),
    CGSize(width: 1440, height: 900), CGSize(width: 2560, height: 1300),
    CGSize(width: 900, height: 1200),
  ])
  func theWholeGateIsInsideTheWindow(_ size: CGSize) {
    let window = CGRect(origin: .zero, size: size)
    let camera = GateCamera(GateLayout(size: size), GateMotion())
    let rim = GateShape.Arch(radius: GateShape.rimRadius, rise: GateShape.outerRise, depth: -12)
    #expect(window.contains(camera.filled(rim).boundingRect))
    // Also when the gate comes closer, no stone is cut off.
    let near = GateCamera(GateLayout(size: size), GateMotion(nearness: 1))
    let radius = 19 * near.scale(at: 0)
    for place in GateShape.stonePlaces(20) {
      let center = near.point(place.x, place.y, 0)
      #expect(window.insetBy(dx: radius, dy: radius).contains(center))
    }
  }

  @Test func anArchStaysAnArchAndGetsSmallerWithDistance() {
    let camera = GateCamera(window, GateMotion())
    let front = camera.filled(GateShape.arches[0]).boundingRect
    let back = camera.filled(GateShape.opening).boundingRect
    #expect(abs(front.width - 2 * 236 * camera.scale(at: 0)) < 0.01)
    #expect(front.contains(back))
    #expect(abs(camera.point(0, 0, 0).y - Double(front.maxY)) < 0.01)
  }

  @Test func theWalkEndsBehindTheGate() {
    let before = GateCamera(window, GateMotion())
    let after = GateCamera(window, GateMotion(walk: 1))
    #expect(before.isInFront(of: 0) && before.isInFront(of: GateShape.back))
    #expect(!after.isInFront(of: 0) && !after.isInFront(of: GateShape.back))
    #expect(after.center.x == window.size.width / 2)
    let near = GateCamera(window, GateMotion(nearness: 1))
    #expect(near.scale(at: 0) > before.scale(at: 0))
  }

  @Test func whatIsOutOfSightIsKnown() {
    let bounds = CGRect(origin: .zero, size: window.size)
    let sees = { (walk: Double, arch: GateShape.Arch) in
      !GateCamera(window, GateMotion(walk: walk)).opening(arch, surrounds: bounds)
    }
    for arch in GateShape.arches { #expect(sees(0, arch) && sees(0.3, arch)) }
    #expect(!sees(0.5, GateShape.arches[0]) && sees(0.5, GateShape.arches[3]))
  }

  @Test(arguments: [0, 1, 2, 6, 11, 20, 40])
  func stonesSitOnTheFirstArchWithoutTouching(_ count: Int) {
    let places = GateShape.stonePlaces(count)
    #expect(places.count == count)
    let limits = GateShape.arches[0].radius...GateShape.outerRadius
    for place in places {
      let height = place.y - GateShape.outerRise
      #expect(limits.contains(height > 0 ? hypot(place.x, height) : abs(place.x)))
      #expect(place.y > 40)
    }
    let gaps = zip(places, places.dropFirst()).map { hypot($0.x - $1.x, $0.y - $1.y) }
    #expect(gaps.allSatisfy { $0 > (count > 20 ? 30 : 46) })
    let mirrored = zip(places, places.reversed()).allSatisfy { abs($0.x + $1.x) < 0.001 }
    #expect(mirrored)
  }

  @Test func curvesStayInTheirRange() {
    #expect(GateCurve.smooth(-1) == 0 && GateCurve.smooth(0.5) == 0.5 && GateCurve.smooth(2) == 1)
    #expect(GateCurve.part(0.3, from: 0.2, to: 0.4).isAlmost(0.5))
    #expect(GateCurve.part(9, from: 0.2, to: 0.4) == 1)
  }

  @Test func colorsMixAndNumbersRepeat() {
    #expect(GateColor(0xFF0000).mixed(with: GateColor(0x0000FF), 1) == GateColor(0x0000FF))
    #expect(GateColor(0x204060).channels.x.isAlmost(32.0 / 255))
    var first = GateNumbers(seed: 5)
    var second = GateNumbers(seed: 5)
    #expect((0..<20).allSatisfy { _ in first.next() == second.next() })
  }
}

@MainActor
struct GateSceneTests {
  private static let size = NSSize(width: 1200, height: 760)

  @Test func allPicturesAreThere() {
    let pictures = GatePictures()
    for name in GatePictures.Name.allCases {
      #expect(pictures.image(name) != nil, "Missing picture: \(name.rawValue)")
    }
    #expect(pictures.grain?.width == GateGrain.side)
  }

  @Test func theGateIsDrawnWithSkyAndLight() throws {
    let picture = try draw("before", GateMotion())
    // The sky beside the gate, its outermost arch, the opening and the coat of the person.
    #expect(try picture.at(120, 60).isLighter(than: 0.7))
    #expect(try picture.at(540, 420).isDarker(than: 0.35))
    #expect(try picture.at(796, 420).isLighter(than: 0.8))
    let coat = try picture.at(570, 620)
    #expect(coat.redComponent > coat.greenComponent + 0.3)
  }

  @Test func hebrewMirrorsThePicture() throws {
    let picture = try draw("hebrew", GateMotion(), direction: .rightToLeft)
    #expect(try picture.at(1080, 60).isLighter(than: 0.7))
    #expect(try picture.at(660, 420).isDarker(than: 0.35))
  }

  @Test func theNightIsDark() throws {
    let day = try draw("day", GateMotion())
    let night = try draw("night", GateMotion(), appearance: .darkAqua)
    #expect(try night.at(120, 60).brightnessComponent < day.at(120, 60).brightnessComponent - 0.3)
  }

  @Test(arguments: [0.1, 0.25, 0.4, 0.5, 0.65, 0.8, 0.9, 1])
  func everyMomentOfTheWalkFillsTheWindow(_ walk: Double) throws {
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
      let name = "walk-\(walk)-\(appearance == .aqua ? "day" : "night")"
      let picture = try draw(name, GateMotion(walk: walk), appearance: appearance)
      #expect(picture.size == Self.size)
    }
  }

  @Test func otherWindowsAreFilledToo() throws {
    for size in [
      NSSize(width: 760, height: 520), NSSize(width: 2200, height: 1000),
      NSSize(width: 900, height: 1200),
    ] {
      let name = "window-\(Int(size.width))"
      let picture = try draw(name, GateMotion(nearness: 1), size: size, stones: 20)
      // Sky up to the corners. The picture has a sun, and the gate always stands before it.
      #expect(try picture.at(4, 4).isLighter(than: 0.6))
      #expect(try picture.at(size.width - 4, 4).isLighter(than: 0.6))
      for part in 1...8 {
        let sky = try picture.at(size.width - 6, size.height * 0.06 * Double(part))
        #expect(sky.redComponent < sky.blueComponent + 0.25)
      }
    }
  }

  @Test func theWalkIsFilledInBetweenTwoStates() {
    var scene = GateScene(motion: GateMotion(), stones: [], pictures: GatePictures())
    scene.animatableData = .init(0.5, .init(0.25, 0.75))
    #expect(scene.motion == GateMotion(walk: 0.5, nearness: 0.25, light: 0.75))
    #expect(scene.animatableData.first == 0.5)
  }

  // MARK: - Help

  /// With SHAAR_GATE_CAPTURE the pictures stay in that folder.
  private func draw(
    _ name: String, _ motion: GateMotion, size: NSSize = Self.size, stones: Int = 6,
    appearance: NSAppearance.Name = .aqua, direction: LayoutDirection = .leftToRight
  ) throws -> NSBitmapImageRep {
    let capture = ProcessInfo.processInfo.environment["SHAAR_GATE_CAPTURE"]
    let folder = capture.map { URL(filePath: $0) } ?? FileManager.default.temporaryDirectory
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appending(path: "gate-\(name).png")
    defer { if capture == nil { try? FileManager.default.removeItem(at: file) } }
    let scene = GateScene(
      motion: motion, stones: GateShape.stonePlaces(stones), pictures: GatePictures()
    )
    .environment(\.colorScheme, appearance == .aqua ? .light : .dark)
    .environment(\.layoutDirection, direction)
    .frame(width: size.width, height: size.height)
    return try VisualCapture.renderOffscreen(scene, size: size, appearance: appearance, to: file)
  }
}

extension Double {
  fileprivate func isAlmost(_ other: Double) -> Bool { abs(self - other) < 0.000_001 }
}

extension NSBitmapImageRep {
  fileprivate func at(_ x: Double, _ y: Double) throws -> NSColor {
    let scale = Double(pixelsWide) / size.width
    return try #require(colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB))
  }
}

extension NSColor {
  fileprivate func isLighter(than value: Double) -> Bool { brightnessComponent > value }
  fileprivate func isDarker(than value: Double) -> Bool { brightnessComponent < value }
}
