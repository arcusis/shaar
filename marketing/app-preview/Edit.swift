// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreImage
import Foundation
import Metal

let device = MTLCreateSystemDefaultDevice()!
let ci = CIContext(
  mtlDevice: device,
  options: [
    .cacheIntermediates: false,
    .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
  ])
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
let frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
let output = URL(fileURLWithPath: "output", isDirectory: true)
var cache: [String: CIImage] = [:]

func load(_ name: String) -> CIImage {
  if let image = cache[name] { return image }
  guard let image = CIImage(contentsOf: output.appendingPathComponent(name)) else {
    fatalError("Missing capture \(name)")
  }
  cache[name] = image
  return image
}

func ease(_ t: CGFloat) -> CGFloat {
  let x = max(0, min(1, t))
  return x * x * x * (10 + x * (6 * x - 15))
}

extension CIImage {
  func fade(_ amount: CGFloat) -> CIImage {
    applyingFilter(
      "CIColorMatrix",
      parameters: [
        "inputAVector": CIVector(x: 0, y: 0, z: 0, w: amount)
      ])
  }

  func move(_ x: CGFloat, _ y: CGFloat) -> CIImage {
    transformed(by: CGAffineTransform(translationX: x, y: y))
  }

  func sized(_ width: CGFloat) -> CIImage {
    let scale = width / extent.width
    return transformed(by: CGAffineTransform(scaleX: scale, y: scale))
  }
}

// Coordinates in 2x source pixels from the top. Keep the trailing toolbar outside every shot.
func shot(_ name: String, _ width: CGFloat, _ left: CGFloat = 0, _ top: CGFloat = 0) -> CIImage {
  let image = load(name + ".png")
  let rect = CGRect(
    x: left, y: image.extent.height - top - width * 9 / 16, width: width, height: width * 9 / 16)
  precondition(image.extent.contains(rect) && (rect.maxX <= 2440 || top >= 154))
  return image.move(-rect.minX, -rect.minY).transformed(
    by: CGAffineTransform(scaleX: 1920 / width, y: 1920 / width)
  ).cropped(to: frame)
}

func inset(_ name: String, _ width: CGFloat, _ x: CGFloat, _ top: CGFloat, over bg: CIImage)
  -> CIImage
{
  let layer = load(name + ".png").sized(width)
  let box = layer.extent
  let mask = CIFilter(
    name: "CIRoundedRectangleGenerator",
    parameters: [
      "inputExtent": CIVector(cgRect: box), "inputRadius": 28, "inputColor": CIColor.black,
    ])!.outputImage!.cropped(to: box)
  let panel = layer.applyingFilter(
    "CIBlendWithAlphaMask",
    parameters: [kCIInputMaskImageKey: mask, kCIInputBackgroundImageKey: CIImage.empty()])
  let shadow = mask.applyingGaussianBlur(sigma: 30).fade(0.28).move(0, -15)
  return panel.composited(over: shadow).move(x, 1080 - top - box.height).composited(over: bg)
    .cropped(to: frame)
}
let shade = CIFilter(
  name: "CISmoothLinearGradient",
  parameters: [
    "inputPoint0": CIVector(x: 0, y: 115), "inputPoint1": CIVector(x: 0, y: 332),
    "inputColor0": CIColor(red: 0.016, green: 0.105, blue: 0.077, alpha: 1),
    "inputColor1": CIColor(red: 0.016, green: 0.105, blue: 0.077, alpha: 0),
  ])!.outputImage!.cropped(to: frame)

// The locator follows the control through each moving crop.
func click(_ n: Int, at beat: Int, x: CGFloat, y: CGFloat, scale: CGFloat = 1, on image: CIImage)
  -> CIImage
{
  let delta = CGFloat(n - beat)
  guard delta >= -6 && delta < 11 else { return image }
  let phase = (delta + 6) / 17
  let size = (82 + 115 * ease(phase)) * scale
  let opacity = ease((delta + 6) / 5) * ease((11 - delta) / 11)
  let ring = load("ring.png").sized(size).move(x - size / 2, 1080 - y - size / 2).fade(opacity)
  return ring.composited(over: image).cropped(to: frame)
}

func edit(_ n: Int) -> CIImage {
  let cuts = [0, 60, 120, 165, 210, 255, 300, 390, 420, 450, 480, 540, 585, 660, 750, 840]
  let i = cuts.lastIndex(where: { $0 <= n })!
  let u = CGFloat(n - cuts[i]) / CGFloat(cuts[i + 1] - cuts[i])
  let t = 0.55 * u + 0.45 * ease(u)
  let bg: CIImage
  switch i {
  case 0: bg = shot("profile0", 2430 - 95 * t, 0, 67)
  case 1, 2, 3:
    let w = 2120 - 205 * t
    if (105..<135).contains(n) {
      let width = 650 - 110 * CGFloat(n - 105) / 30
      let page = shot("profile\(i-1)", width, 0, 1598 - width * 9 / 16)
      bg = click(n, at: 120, x: 200 * 1920 / width, y: 1080 - 50 * 1920 / width, on: page)
    } else {
      bg = shot("profile\(i-1)", i == 3 ? 2100 + 290 * t : w, 0, 66)
    }
  case 4, 5:
    let width = 2540 - 65 * t
    bg = shot(i == 4 ? "pair" : "trio", width, 0, 154)
  case 6: bg = shot(n < 330 ? "before" : "pinned", 1310 - 260 * t, 0, 154)
  case 7, 8, 9: bg = shot("profile\(9-i)", 1130 - 80 * t, 0, 64)
  case 10:
    let w = 1550 - 200 * t
    bg = shot(n < 495 ? "profile0" : "inspect", w, 340, 315 + 55 * t)
  case 11:
    let w = 1090 - 105 * t
    let page = shot("inspect", w, 2530 - w, 155)
    bg = click(n, at: 574, x: 1920 - 567 * 1920 / w, y: 234 * 1920 / w, on: page)
  case 12: bg = shot("prompt", 1660 - 85 * t, 441, 382)
  case 13:
    let page = inset(
      n < 690 ? "permissions" : "blocked", 630 + 36 * t, 1120 - 30 * t, 48,
      over: shot("profile0", 2430 - 90 * t, 0, 66))
    let scale = (630 + 36 * t) / 640
    bg = click(
      n, at: 690, x: 1120 - 30 * t + 572 * scale, y: 48 + 572 * scale, scale: 0.77, on: page)
  default: bg = shot("gateway", 2230 + 190 * t, 0, 154)
  }
  let captions = [0, 1, 1, 1, 2, 2, 3, 4, 4, 4, 5, 6, 6, 7, 8]
  let label = captions[i]
  if label == 8 { return bg }
  let first = cuts[captions.firstIndex(of: label)!]
  let last = cuts[captions.lastIndex(of: label)! + 1]
  let enter = label == 0 ? 1 : ease(CGFloat(n - first + 3) / 7)
  let exit = ease(CGFloat(last - n) / 6)
  let upper = (105..<135).contains(n) || label == 5
  let y: CGFloat = upper ? 840 : 0
  let title = load("title\(label).png").move(0, y - 25 * (1 - enter)).fade(enter * exit)
  let cover =
    upper
    ? shade.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 1080)) : shade
  return title.composited(over: cover.fade(enter * exit).composited(over: bg)).cropped(to: frame)
}
FileHandle.standardError.write(Data("Metal device \(device.name)\n".utf8))
let samples = CommandLine.arguments.dropFirst().compactMap(Int.init)
var buffer = Data(count: 1920 * 1080 * 4)
for index in samples.isEmpty ? Array(0..<840) : samples {
  try autoreleasepool {
    let result = edit(index)
    if !samples.isEmpty {
      try ci.writePNGRepresentation(
        of: result, to: output.appendingPathComponent("check-\(index).png"),
        format: .RGBA8, colorSpace: rgb)
    } else {
      buffer.withUnsafeMutableBytes { bytes in
        ci.render(
          result, toBitmap: bytes.baseAddress!, rowBytes: 1920 * 4, bounds: frame,
          format: .BGRA8, colorSpace: rgb)
      }
      FileHandle.standardOutput.write(buffer)
    }
  }
}
