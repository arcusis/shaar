// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Typesets the editorial layer in memory. The UI comes entirely from the probe.
// `plates` writes the captions and the click locator, `slides` writes the frames of the shared screen.

import CoreText
import Foundation
import ImageIO

let hebrew = ProcessInfo.processInfo.environment["SHAAR_MARKETING_LOCALE"] == "he"
let output = URL(fileURLWithPath: hebrew ? "output-he" : "output", isDirectory: true)
let fontFile =
  hebrew
  ? output.appendingPathComponent("heebo.ttf")
  : URL(fileURLWithPath: "../../website/fonts/ArcusisSans.woff2")
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: Int) -> CGColor {
  func part(_ shift: Int) -> CGFloat { CGFloat(hex >> shift & 255) / 255 }
  return CGColor(srgbRed: part(16), green: part(8), blue: part(0), alpha: 1)
}

let white = color(0xffffff)
let cream = color(0xf7fcf2)
let mint = color(0x83f0b4)
let lime = color(0xd7fa5c)

func font(_ size: CGFloat, weight: Int) -> CTFont {
  guard
    let found = CTFontManagerCreateFontDescriptorsFromURL(fontFile as CFURL) as? [CTFontDescriptor],
    let face = found.first
  else { fatalError("Missing font \(fontFile.path)") }
  let weightAxis = 0x7767_6874  // "wght"
  let change = [kCTFontVariationAttribute: [weightAxis: weight]] as CFDictionary
  return CTFontCreateWithFontDescriptor(
    CTFontDescriptorCreateCopyWithAttributes(face, change), size, nil)
}

func ascent(_ font: CTFont) -> CGFloat { CTFontGetAscent(font).rounded(.up) }

/// Positions count from the top left corner.
struct Canvas {
  let context: CGContext

  init(_ width: Int, _ height: Int) {
    context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
      space: sRGB,
      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
        | CGBitmapInfo.byteOrder32Little.rawValue)!
    context.setShouldSmoothFonts(false)
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: 1, y: -1)
    context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
  }

  /// `anchor` is the part of the text that stands at x: 0 its left end, 0.5 its middle, 1 its right end.
  @discardableResult
  func text(
    _ text: String, _ font: CTFont, _ color: CGColor, x: CGFloat, baseline: CGFloat,
    anchor: CGFloat = 0
  ) -> CGFloat {
    let style =
      [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color] as CFDictionary
    let line = CTLineCreateWithAttributedString(
      CFAttributedStringCreate(nil, text as CFString, style))
    let width = CTLineGetTypographicBounds(line, nil, nil, nil)
    context.textPosition = CGPoint(x: x - width * anchor, y: baseline)
    CTLineDraw(line, context)
    return width
  }

  func fill(_ path: CGPath, _ color: CGColor) {
    context.setFillColor(color)
    context.addPath(path)
    context.fillPath()
  }

  func pill(_ rect: CGRect, radius: CGFloat, _ color: CGColor) {
    fill(
      CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil), color)
  }

  func circle(inset: CGFloat, width: CGFloat, _ color: CGColor) {
    let edge = inset + width / 2
    context.setStrokeColor(color)
    context.setLineWidth(width)
    context.strokeEllipse(
      in: CGRect(x: 0, y: 0, width: context.width, height: context.height)
        .insetBy(dx: edge, dy: edge))
  }

  func save(_ name: String) {
    let file = output.appendingPathComponent(name) as CFURL
    let png = CGImageDestinationCreateWithURL(file, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(png, context.makeImage()!, nil)
    guard CGImageDestinationFinalize(png) else { fatalError("Could not write \(name)") }
  }
}

func captions() throws -> [[String]] {
  guard hebrew else {
    return [
      ["", "All your profiles. One browser."],
      ["Spaces", "One click to switch profiles."],
      ["Command-T", "Find a tab across Spaces."],
      ["Split tabs", "See the whole project."],
      ["Pins", "Keep the brief close."],
      ["Favorites", "A different set for each profile."],
      ["Smart Mini", "Terminal links open in the right Space."],
      ["Meetings", "Allow camera and mic in one click."],
      ["Shaar Inspector", "Pick an element."],
      ["Copy for AI", "Turn it into a prompt."],
    ]
  }
  struct Strings: Decodable { let captions: [[String]] }
  let file = try Data(contentsOf: URL(fileURLWithPath: "he.json"))
  return try JSONDecoder().decode(Strings.self, from: file).captions
}

func plates() throws {
  let opening = hebrew ? font(112, weight: 700) : font(120, weight: 680)
  let display = font(78, weight: 650)
  let small = font(35, weight: 550)
  for (index, caption) in try captions().enumerated() {
    let plate = Canvas(1920, 240)
    let width: CGFloat
    if index == 0 {
      width = plate.text(
        caption[1], opening, cream, x: hebrew ? 1840 : 960, baseline: 150, anchor: hebrew ? 1 : 0.5)
    } else {
      let anchor: CGFloat = hebrew ? 1 : 0
      plate.text(caption[0], small, mint, x: hebrew ? 1840 : 80, baseline: 82, anchor: anchor)
      width = plate.text(
        caption[1], display, cream, x: hebrew ? 1840 : 78, baseline: 170, anchor: anchor)
    }
    precondition(width < 1780, "Too wide: \(caption[1])")
    plate.save("title\(index).png")
  }
  // Click locator for small native controls.
  let ring = Canvas(240, 240)
  ring.circle(inset: 6, width: 8, color(0x026748))
  ring.circle(inset: 14, width: 4, mint)
  ring.save("ring.png")
}

/// One petal of the flower on the shared screen, turned around its middle.
func petal(_ angle: CGFloat) -> CGPath {
  let path = CGMutablePath()
  let turn = CGAffineTransform(translationX: 714, y: 238).rotated(by: angle)
  path.addLines(
    between: [(59, 0), (210, 0), (168, 49), (47, 19)].map { CGPoint(x: $0.0, y: $0.1) },
    transform: turn)
  return path
}

/// Original, silent screen share for the Orbit review call: 85 BGRA frames of 960 x 540 pixels.
func slides() throws {
  let title = font(78, weight: 690)
  let body = font(38, weight: 690)
  let caption = font(26, weight: 690)
  let lines = hebrew ? ["קולקציית", "האביב"] : ["Spring", "collection"]
  for index in 0..<85 {
    let time = CGFloat(index)
    let slide = Canvas(960, 540)
    slide.fill(
      CGPath(rect: CGRect(x: 0, y: 0, width: 960, height: 540), transform: nil), color(0x194ca9))
    for leaf in 0..<16 {
      slide.fill(
        petal(2 * .pi * CGFloat(leaf) / 16 + time * 0.005),
        leaf.isMultiple(of: 2) ? lime : color(0xbbdcfe))
    }
    slide.text(
      hebrew ? "מורו   /   אריזות" : "Morrow   /   Packaging", body, white, x: 52,
      baseline: 40 + ascent(body))
    for (row, line) in lines.enumerated() {
      slide.text(
        line, title, white, x: 52,
        baseline: 146 + ascent(title) + (ascent(title) - 8) * CGFloat(row))
    }
    slide.pill(CGRect(x: 36, y: 423, width: 427, height: 80), radius: 40, color(0x102c65))
    slide.text(
      hebrew ? "מיה משתפת מסך" : "MK    Mia Kim · Presenting", caption, white, x: 62,
      baseline: 446 + ascent(caption))
    for bar in 0..<6 {
      let height = 6 + 8 * (1 + sin(time * 0.34 + CGFloat(bar) * 1.1))
      slide.pill(
        CGRect(x: 378 + CGFloat(bar) * 10, y: 462 - height, width: 6, height: 2 * height),
        radius: 2, lime)
    }
    try FileHandle.standardOutput.write(
      contentsOf: Data(bytes: slide.context.data!, count: 960 * 540 * 4))
  }
}

switch CommandLine.arguments.dropFirst().first {
case "plates": try plates()
case "slides": try slides()
default: fatalError("Expected plates or slides")
}
