// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Compose the App Store pictures from the captured screens and the listing copy.

import AppKit
import CoreImage
import Metal

let hebrew = ProcessInfo.processInfo.environment["SHAAR_MARKETING_LOCALE"] == "he"
let out = URL(fileURLWithPath: hebrew ? "output-he" : "output", isDirectory: true)
let copy = try JSONDecoder().decode(
  [[String]].self, from: Data(contentsOf: URL(fileURLWithPath: hebrew ? "copy.he.json" : "copy.json")))
let gpu = MTLCreateSystemDefaultDevice()!
let metal = CIContext(mtlDevice: gpu)
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
let families = hebrew
  ? ["heebo-700", "heebo-450", "heebo-700", "geist-mono"]
  : ["arcusis-sans-700", "arcusis-sans-450", "geist-mono", "geist-mono"]
let faces = families.map {
  CGFont(CGDataProvider(url: out.appending(path: "fonts/\($0).ttf") as CFURL)!)!
}
let ink = 0x09241b
let forest = 0x026748
let paper = 0xf9f9f3
let mint = 0x83f0b4

func color(_ n: Int) -> NSColor {
  NSColor(
    srgbRed: CGFloat(n >> 16) / 255, green: CGFloat(n >> 8 & 255) / 255,
    blue: CGFloat(n & 255) / 255, alpha: 1)
}

func text(
  _ string: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat,
  _ fill: Int = ink, _ face: Int = 0, center: Bool = false
) {
  let font = CTFontCreateWithGraphicsFont(faces[face], size, nil, nil)
  let rtl = hebrew && face != 3
  let style: [NSAttributedString.Key: Any] = [
    .font: font, .foregroundColor: color(fill), .kern: rtl ? 0 : size * [-0.035, -0.01, 0.065, 0.065][face],
  ]
  for (index, line) in string.components(separatedBy: "\n").enumerated() {
    let label = NSAttributedString(string: line, attributes: style)
    label.draw(
      at: CGPoint(
        x: rtl ? x - label.size().width : x - (center ? label.size().width / 2 : 0),
        y: y + CGFloat(index) * size * (face == 0 ? 0.96 : 1.36)))
  }
}

func image(
  _ name: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat,
  window: Bool = false, crop: CGRect? = nil
) {
  let url = out.appending(path: name.contains("/") ? name : "inputs/" + name + ".png")
  let picture = NSImage(contentsOf: url)!
  let pixels = picture.representations.first!
  let full = CGRect(x: 0, y: 0, width: pixels.pixelsWide, height: pixels.pixelsHigh)
  var source = crop ?? full
  if hebrew && crop != nil && name != "site-controls" && name != "search" {
    source.origin.x = full.width - source.maxX
  }
  precondition(full.contains(source))
  let scale = width / source.width
  let left = hebrew && (window || crop != nil) ? 1440 - x - width : x
  let area = CGRect(x: left, y: y, width: width, height: source.height * scale)
  NSGraphicsContext.saveGraphicsState()
  defer { NSGraphicsContext.restoreGraphicsState() }
  if window || crop != nil {
    let shape = NSBezierPath(roundedRect: area, xRadius: 15, yRadius: 15)
    NSGraphicsContext.saveGraphicsState()
    let shade = NSShadow()
    shade.shadowColor = color(0x031a12).withAlphaComponent(0.24)
    shade.shadowOffset = NSSize(width: 0, height: -16)
    shade.shadowBlurRadius = 42
    shade.set()
    color(paper).setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()
    shape.addClip()
  }
  let rect = CGRect(
    x: left - source.minX * scale, y: y - source.minY * scale,
    width: full.width * scale, height: full.height * scale)
  if hebrew && ["day", "night", "../../../website/art/gateway.webp"].contains(name) {
    let context = NSGraphicsContext.current!.cgContext
    context.translateBy(x: 2 * rect.midX, y: 0)
    context.scaleBy(x: -1, y: 1)
  }
  picture.draw(
    in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
}

func scene(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, night: Bool = false) {
  image(night ? "night" : "day", x, y, width)
  image("../../../website/art/gateway.webp", x, y, width)
  if night {
    color(0x041930).withAlphaComponent(0.37).setFill()
    NSRect(x: x, y: y, width: width, height: width * 0.5625).fill()
  }
}

func brand(_ x: CGFloat, _ y: CGFloat, _ scale: CGFloat = 1, dark: Bool = false) {
  image("logo", hebrew ? x - 44 * scale : x, y, 44 * scale)
  text(copy[0][0], x + (hebrew ? -56 : 56) * scale, y - 4 * scale, 41 * scale, dark ? paper : ink)
}

func page(
  _ name: String, _ bg: Int, w: Int = 2880, h: Int = 1800,
  draw: () -> Void
) throws {
  let context = CGContext(
    data: nil, width: w, height: h, bitsPerComponent: 8,
    bytesPerRow: 0, space: rgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
  context.translateBy(x: 0, y: CGFloat(h))
  context.scaleBy(x: 2, y: -2)
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
  context.interpolationQuality = .high
  color(bg).setFill()
  NSRect(x: 0, y: 0, width: w, height: h).fill()
  draw()
  NSGraphicsContext.restoreGraphicsState()
  let source = CIImage(cgImage: context.makeImage()!)
  for width in w == 2880 ? [2880, 2560, 1440, 1280] : [w] {
    let factor = CGFloat(width) / CGFloat(w)
    let height = h * width / w
    let result = source.clampedToExtent().applyingFilter(
      "CILanczosScaleTransform",
      parameters: [kCIInputScaleKey: factor, kCIInputAspectRatioKey: 1]
    )
    .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
    let url = out.appending(path: "\(name)-\(width)x\(height).png")
    let rendered = metal.createCGImage(
      result, from: result.extent, format: .RGBA8, colorSpace: rgb)!
    let flat = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8,
      bytesPerRow: 0, space: rgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    flat.draw(rendered, in: result.extent)
    try NSBitmapImageRep(cgImage: flat.makeImage()!).representation(using: .png, properties: [:])!
      .write(to: url)
  }
}

func title(
  _ i: Int, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat,
  dark: Bool = false, centered: Bool = false
) {
  let x = hebrew ? (centered ? 1348 : 1440 - x) : x
  let lines = copy[i]
  text(lines[0].uppercased(), x, y, 17, dark ? mint : forest, 2, center: centered)
  text(lines[1], x, y + 34, size, dark ? paper : ink, center: centered)
  text(
    lines[2], x, y + 57 + CGFloat(lines[1].components(separatedBy: "\n").count) * size,
    24, dark ? 0xc1d8cb : 0x344f44, 1, center: centered)
}

print("Rendering on", gpu.name)
try page("banner", paper, w: 4320, h: 1080) {
  scene(0, -290, 2160)
  brand(hebrew ? 1840 : 320, 60)
  text(copy[0][1], hebrew ? 1844 : 316, 117, 115)
}
try page("social", paper, w: 1200, h: 630) {
  scene(0, -16, 600)
  brand(hebrew ? 551 : 49, 42, 0.55)
  text(copy[0][1], hebrew ? 552 : 48, 71, 41)
}

let screens = "../../../website/screens/"
try page("01-profiles", paper) {
  scene(-110, 0, 1600)
  brand(hebrew ? 1320 : 120, 85, 1.23)
  text(copy[0][1], hebrew ? 1325 : 115, 158, hebrew ? 90 : 105)
  image("drawer", 120, 438, 748, crop: CGRect(x: 0, y: 0, width: 2024, height: 1300))
}
try page("02-spaces", paper) {
  title(1, 80, 121, 82)
  image("profile-1", 634, 104, 741, crop: CGRect(x: 0, y: 0, width: 2790, height: 1920))
  image("pins", 80, 457, 771, crop: CGRect(x: 0, y: 0, width: 2790, height: 1920))
}
try page("03-split", 0xeaf2f7) {
  title(2, 720, 38, 82, centered: true)
  image("split", 77, 282, 1286, crop: CGRect(x: 0, y: 156, width: 2880, height: 1650))
}
try page("04-pins", paper) {
  image("day", 0, 0, 1600)
  title(3, 133, 191, 94)
  image("pins", 856, 78, 431, crop: CGRect(x: 1, y: 168, width: 412, height: 712))
}
try page("05-favorites", 0xe9f0e4) {
  title(4, 720, 92, 79, centered: true)
  for i in 0..<3 {
    image(
      "profile-\(i)", 78 + CGFloat(i) * 440, 386, 402,
      crop: CGRect(x: 0, y: 0, width: 415, height: 226))
    text(copy[4][i + 3], (hebrew ? 1362 : 279) + CGFloat(i) * (hebrew ? -440 : 440), 650, 33, ink, center: true)
  }
}
try page("07-site-controls", paper) {
  title(6, 111, 267, 88)
  image("site-controls", 745, 89, 575, crop: CGRect(x: 2184, y: 434, width: 630, height: 786))
}
try page("08-nativ", 0x071a12) {
  title(7, 720, 80, 91, dark: true, centered: true)
  if hebrew {
    image("search", 250, 312, 940, crop: CGRect(x: 661, y: 688, width: 1158, height: 682))
  } else {
    image("search", 196, 339, 1048, crop: CGRect(x: 1072, y: 850, width: 1135, height: 357))
  }
}
try page("09-hebrew", 0xeaf2f7) {
  title(8, 720, 39, 82, centered: true)
  image("rtl", 62, 244, 1316, crop: CGRect(x: hebrew ? 0 : 960, y: 150, width: 1920, height: 1140))
}
try page("10-private", ink) {
  scene(-80, 0, 1600, night: true)
  title(9, 119, 85, 93, dark: true)
  image(hebrew ? "private" : screens + "private-window-light.png", 120, 524, 825, window: true)
}

let prompt = try String(contentsOf: out.appending(path: "inputs/prompt.txt"), encoding: .utf8)
let sections = prompt.components(separatedBy: "\n\n")
precondition(
  sections[0].hasPrefix("Attached browser context from https://orbit.shaar.arcusis.com/"))
precondition(sections[1].contains("- Tag: h1") && sections[2].contains(hebrew ? "זריחת הירח" : "Moonrise"))
try page("06-inspector", 0x09241b) {
  title(5, 720, 32, 74, dark: true, centered: true)
  image("inspector", 92, 232, 1256, crop: CGRect(x: 432, y: 150, width: 2424, height: 860))
  text(sections[0], 96, 696, 19, paper, 3)
  text(sections[1], 96, 738, 20, mint, 3)
  text(sections[2], 865, 738, 20, paper, 3)
}
