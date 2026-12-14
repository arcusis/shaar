// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import CoreImage
import Metal

let out = URL(fileURLWithPath: "output", isDirectory: true)
let copy = try JSONDecoder().decode(
  [[String]].self, from: Data(contentsOf: URL(fileURLWithPath: "copy.json")))
let gpu = MTLCreateSystemDefaultDevice()!
let metal = CIContext(mtlDevice: gpu)
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
let faces = ["cabinet-grotesk", "switzer", "geist-mono"].map {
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
  let style: [NSAttributedString.Key: Any] = [
    .font: font, .foregroundColor: color(fill), .kern: size * [-0.035, -0.01, 0.065][face],
  ]
  for (index, line) in string.components(separatedBy: "\n").enumerated() {
    let label = NSAttributedString(string: line, attributes: style)
    label.draw(
      at: CGPoint(
        x: x - (center ? label.size().width / 2 : 0),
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
  let source = crop ?? full
  precondition(full.contains(source))
  let scale = width / source.width
  let area = CGRect(x: x, y: y, width: width, height: source.height * scale)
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
    x: x - source.minX * scale, y: y - source.minY * scale,
    width: full.width * scale, height: full.height * scale)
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
  image("logo", x, y, 44 * scale)
  text(copy[0][0], x + 56 * scale, y - 4 * scale, 41 * scale, dark ? paper : ink)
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
  brand(320, 60)
  text(copy[0][1], 316, 117, 115)
}
try page("social", paper, w: 1200, h: 630) {
  scene(0, -16, 600)
  brand(49, 42, 0.55)
  text(copy[0][1], 48, 79, 45)
}

let screens = "../../../website/screens/"
try page("01-gateway", paper) {
  scene(-110, 0, 1600)
  brand(120, 89, 1.23)
  text(copy[0][1], 115, 164, 108)
  image("space", 120, 490, 748, crop: CGRect(x: 0, y: 150, width: 2660, height: 1662))
}
try page("02-spaces", paper) {
  title(1, 98, 255, 85)
  image("home", 647, 106, 323, crop: CGRect(x: 0, y: 0, width: 415, height: 1050))
  image("space", 1006, 184, 323, crop: CGRect(x: 0, y: 0, width: 415, height: 1050))
}
try page("03-nativ", 0x071a12) {
  title(2, 720, 80, 91, dark: true, centered: true)
  image("search", 196, 339, 1048, crop: CGRect(x: 1072, y: 814, width: 1135, height: 430))
}
try page("04-profiles", 0xe9f0e4) {
  image("profiles", 68, 185, 815, crop: CGRect(x: 396, y: 74, width: 1398, height: 912))
  title(3, 947, 279, 86)
}
try page("05-permissions", paper) {
  title(4, 111, 267, 88)
  image("site-controls", 745, 89, 575, crop: CGRect(x: 2184, y: 434, width: 630, height: 786))
}
try page("06-private", 0x013c3c) {
  title(5, 720, 74, 88, dark: true, centered: true)
  image(screens + "private-window-light.png", 60, 352, 1320, window: true)
}
try page("07-video", paper) {
  image("pip", 66, 223, 790, window: true)
  title(6, 920, 285, 84)
}
try page("08-hebrew", 0xeaf2f7) {
  title(7, 720, 62, 88, centered: true)
  image("rtl", 96, 292, 1248, crop: CGRect(x: 0, y: 150, width: 2880, height: 1420))
}
try page("09-sleep", ink) {
  scene(-80, 0, 1600, night: true)
  title(8, 119, 105, 93, dark: true)
  image(
    screens + "sleeping-tabs-settings.png", 120, 478, 757,
    crop: CGRect(x: 427, y: 283, width: 1370, height: 460))
}
