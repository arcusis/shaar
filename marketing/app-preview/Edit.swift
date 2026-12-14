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
let hebrew = ProcessInfo.processInfo.environment["SHAAR_MARKETING_LOCALE"] == "he"
let output = URL(fileURLWithPath: hebrew ? "output-he" : "output", isDirectory: true)
var cache: [String: CIImage] = [:]

func load(_ name: String) -> CIImage {
  if let image = cache[name] { return image }
  guard let image = CIImage(contentsOf: output.appendingPathComponent(name)) else {
    fatalError("Missing capture \(name)")
  }
  if !name.hasPrefix("pip-") { cache[name] = image }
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
    x: hebrew ? image.extent.width - left - width : left, y: image.extent.height - top - width * 9 / 16, width: width, height: width * 9 / 16)
  precondition(image.extent.contains(rect) && (left + width <= 2440 || top >= 154))
  return image.move(-rect.minX, -rect.minY).transformed(
    by: CGAffineTransform(scaleX: 1920 / width, y: 1920 / width)
  ).cropped(to: frame)
}

func inset(_ image: CIImage, _ width: CGFloat, _ x: CGFloat, _ top: CGFloat, over bg: CIImage)
  -> CIImage
{
  let layer = image.sized(width)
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
  let x = hebrew && (beat == 539 || beat == 814) ? 1920 - x : x
  let ring = load("ring.png").sized(size).move(x - size / 2, 1080 - y - size / 2).fade(opacity)
  return ring.composited(over: image).cropped(to: frame)
}

func edit(_ n: Int) -> CIImage {
  let cuts = [
    0, 60, 90, 120, 150, 210, 240, 285, 330, 360, 390, 420, 450, 465, 540, 570, 585, 630, 660, 735,
    750, 780, 825, 855, 900,
  ]
  let captions = [0, 1, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 6, 7, 7, 7, 8, 9, 9, 10, 10, 11]
  let i = cuts.lastIndex(where: { $0 <= n })!
  let u = CGFloat(n - cuts[i]) / CGFloat(cuts[i + 1] - cuts[i])
  let t = 0.57 * u + 0.43 * ease(u)
  let bg: CIImage
  switch i {
  case 0: bg = shot("profile0", 2410 - 75 * t, 0, 67)
  case 1:
    let w = 1680 + 119 * t
    let scale = w / 1872
    let camera = shot("profile0", 2335 - 80 * t, 0, 67)
    let base = camera.clampedToExtent().applyingGaussianBlur(sigma: 14).cropped(to: frame)
    let cards = load(n < 75 ? "spaces0.png" : "spaces1.png")
    let page = inset(cards, w, 960 - w / 2, 75 - 32 * t, over: base)
    bg = click(n, at: 75, x: 960 - 222 * scale, y: 75 - 32 * t + 64 * scale, scale: 0.83, on: page)
  case 2, 3: bg = shot("profile\(i-1)", 2410 - 65 * t, 0, 66)
  case 4:
    let query = [159, 163, 167, 171, 175].filter { $0 <= n }.count
    let name = n >= 189 ? "selected" : "query\(query)"
    // Follow the native launcher as the result count changes. Keep the input baseline steady.
    let height: CGFloat = query == 0 ? 710 : query == 1 ? 986 : (hebrew && query == 2 ? 530 : 378)
    let box = CGRect(x: hebrew ? 501 : 901, y: 731 - height / 2, width: 1158, height: height)
    let palette = load(name + ".png").cropped(to: box).move(-box.minX, -box.minY)
    let w = 1190 + 328 * t
    let base = shot("profile2", 2260 - 235 * t, 0, 70).clampedToExtent().applyingGaussianBlur(
      sigma: 14
    ).cropped(to: frame)
    bg = inset(palette, w, 960 - w / 2, 133, over: base)
  case 5: bg = shot("before", 2410 - 105 * t, 0, 66)
  case 6, 7: bg = shot(i == 6 ? "pair" : "trio", 2540 - 70 * t, 0, 154)
  case 8, 9: bg = shot(i == 8 ? "before" : "pinned", 1515 - 112 * CGFloat(n - 330) / 60, 0, 154)
  case 10, 11: bg = shot(i == 10 ? "pinned" : "profile0", (hebrew ? 982 : 884) - 28 * t, 0, 55)
  case 12: bg = shot("profile2", 2370 - 65 * t, 0, 67)
  case 13:
    let rise = ease(u * 6)
    let w = 995 + 75 * t
    let base = shot("profile2", 2305 - 105 * t, 0, 67).clampedToExtent().applyingGaussianBlur(
      sigma: 7 * rise
    ).cropped(to: frame)
    let layer = inset(load("mini.png"), w, 960 - w / 2, 24 + 100 * (1 - rise), over: base)
    let mini = layer.fade(rise).composited(over: base)
    bg = click(n, at: 539, x: 960 + w * 0.404, y: 24 + w * 0.079, scale: 0.76, on: mini)
  case 14: bg = shot("routed", 2240 - 110 * t, 0, 67)
  case 15, 17: bg = shot(i == 15 ? "lobby" : "meeting", 2410 - 65 * t, 0, 67)
  case 16:
    let base = shot("lobby", 2275 - 85 * t, 0, 67).clampedToExtent().applyingGaussianBlur(sigma: 6)
      .cropped(to: frame)
    let w = 875 + 54 * t
    let consent = inset(load("consent.png"), w, 960 - w / 2, 33, over: base)
    bg = click(n, at: 629, x: 960 + w * 0.312, y: 33 + w * 0.671, scale: 0.78, on: consent)
  case 18:
    let travel = ease(u * 3)
    let width = 1290 - 485 * travel - 25 * t
    let base = shot("notes", 2380 - 170 * t, 0, 67)
    let video = load("pip-\(n-660).jpg")
    let controls = load("controls.png").sized(960).fade(ease((u - 0.36) * 6) * ease((0.89 - u) * 6))
    bg = inset(
      controls.composited(over: video), width, hebrew ? 1920 - width - 451 - 565 * travel : 451 + 565 * travel, 65 + 110 * travel, over: base)
  case 19: bg = shot("profile0", 2420 - 80 * t, 0, 67)
  case 20: bg = shot("inspect", 2110 - 87 * t, 425, 155)
  case 21:
    let w = 1290 - 68 * t
    let page = shot("inspect", w, 2530 - w, 155)
    bg = click(n, at: 814, x: 1920 - 567 * 1920 / w, y: 234 * 1920 / w, on: page)
  case 22: bg = shot("prompt", 1590 - 68 * t, 430, 314)
  default: bg = shot("gateway", 2220 + 190 * t, 0, 154)
  }
  let label = captions[i]
  if label == 11 { return bg }
  let first = cuts[captions.firstIndex(of: label)!]
  let last = cuts[captions.lastIndex(of: label)! + 1]
  let enter = label == 0 ? 1 : ease(CGFloat(n - first + 4) / 7)
  let exit = ease(CGFloat(last - n) / 5)
  let title = load("title\(label).png").move(0, -25 * (1 - enter)).fade(enter * exit)
  return title.composited(over: shade.fade(enter * exit).composited(over: bg)).cropped(to: frame)
}
FileHandle.standardError.write(Data("Metal device \(device.name)\n".utf8))
let samples = CommandLine.arguments.dropFirst().compactMap(Int.init)
var buffer = Data(count: 1920 * 1080 * 4)
for index in samples.isEmpty ? Array(0..<900) : samples {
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
