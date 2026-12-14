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
  var image = load(name + ".png")
  if name.hasPrefix("query") || name == "selected" {
    // Follow the two measured launcher bounds as the result list narrows.
    let height: CGFloat = name == "query0" ? 982 : 450
    let bounds = CGRect(x: 902, y: 731 - height / 2, width: 1156, height: height)
    let matte = CIFilter(
      name: "CIRoundedRectangleGenerator",
      parameters: [
        "inputExtent": CIVector(cgRect: bounds), "inputRadius": 34,
      ])!.outputImage!.cropped(to: bounds)
    let focus = ease((2400 - width) / 780)
    let background = load("sky.png").clampedToExtent().applyingGaussianBlur(sigma: 2 + focus * 18)
      .applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: -0.08])
    image = image.applyingFilter(
      "CIBlendWithAlphaMask",
      parameters: [
        kCIInputMaskImageKey: matte, kCIInputBackgroundImageKey: background,
      ]
    ).cropped(to: image.extent)
  }
  let rect = CGRect(
    x: left, y: image.extent.height - top - width * 9 / 16, width: width, height: width * 9 / 16)
  precondition(image.extent.contains(rect))
  precondition(name == "private" || (name == "he" ? left >= 120 : rect.maxX <= 2440))
  if name == "private" { precondition(top + rect.height < 985) }
  return image.move(-rect.minX, -rect.minY).transformed(
    by: CGAffineTransform(scaleX: 1920 / width, y: 1920 / width)
  ).cropped(to: frame)
}

func player(_ n: Int) -> CIImage {
  let entry = ease(CGFloat(n - 45) / 13)
  let width = 1498 - 728 * entry
  let box = CGRect(x: 0, y: 0, width: width, height: width * 9 / 16)
  let mask = CIFilter(
    name: "CIRoundedRectangleGenerator",
    parameters: [
      "inputExtent": CIVector(cgRect: box), "inputRadius": 24,
    ])!.outputImage!.cropped(to: box)
  let sourceFrame = Int((Double(n) * 209 / 149).rounded())
  let video = load("pip-\(sourceFrame).jpg").sized(width)
  let alpha = ease(CGFloat(n - 92) / 8) * ease(CGFloat(141 - n) / 9)
  let controls = load("controls.png").sized(width).fade(alpha)
  let clip = controls.composited(over: video).applyingFilter(
    "CIBlendWithAlphaMask",
    parameters: [kCIInputMaskImageKey: mask, kCIInputBackgroundImageKey: CIImage.empty()])
  let shadow = mask.applyingFilter("CIColorMonochrome", parameters: ["inputColor": CIColor.black])
    .applyingFilter(
      "CIColorMatrix",
      parameters: [
        "inputRVector": CIVector(), "inputGVector": CIVector(),
        "inputBVector": CIVector(),
      ]
    ).applyingGaussianBlur(sigma: 24).move(0, -14).fade(0.55)
  let image = n < 45 ? video : clip.composited(over: shadow)
  return image.move(435 + 645 * entry, 69 + 181 * entry)
}

let shade = CIFilter(
  name: "CISmoothLinearGradient",
  parameters: [
    "inputPoint0": CIVector(x: 0, y: 115), "inputPoint1": CIVector(x: 0, y: 332),
    "inputColor0": CIColor(red: 0.016, green: 0.105, blue: 0.077, alpha: 1),
    "inputColor1": CIColor(red: 0.016, green: 0.105, blue: 0.077, alpha: 0),
  ])!.outputImage!.cropped(to: frame)

func edit(_ n: Int) -> CIImage {
  let cuts = [0, 60, 120, 195, 240, 315, 465, 540, 600]
  let i = cuts.lastIndex(where: { $0 <= n })!
  let u = CGFloat(n - cuts[i]) / CGFloat(cuts[i + 1] - cuts[i])
  let bg: CIImage
  // A linear component keeps each move travelling through the cut.
  let travel = 0.52 * u + 0.48 * ease(u)
  switch i {
  case 0:
    let pull = ease((u - 0.62) / 0.38)
    bg = shot("home", 2430 - 144 * travel - 1200 * pull, 0, 154 - 96 * ease((u - 0.87) / 0.13))
  case 1:
    bg = shot(
      "sky", 1086 + 200 * u + 1114 * ease((u - 0.16) / 0.67), 0, 58 + 96 * ease((u - 0.08) / 0.22))
  case 2:
    let k = [125, 129, 134, 139].filter { $0 <= n }.count
    let push = 0.84 * ease(u * 1.85) + 0.16 * u
    bg = shot(n >= 157 ? "selected" : "query\(k)", 2400 - 830 * push, 678 * push, 154 + 350 * push)
  case 3: bg = shot("found", 2280 + 150 * travel, 0, 154)
  case 4: bg = shot("private", 1450 - 185 * travel, 730 + 98 * travel, 158 + 46 * travel)
  case 5:
    if n < 360 {
      let full = player(n - 315).composited(over: shot("film", 2400, 0, 154))
      let z = 1 + 0.054 * (1 - CGFloat(n - 315) / 45)
      bg = full.move(0, -1080).transformed(by: CGAffineTransform(scaleX: z, y: z)).move(0, 1080)
    } else {
      let glide = CGFloat(n - 360) / 105
      bg = player(n - 315).composited(over: shot("sky", 2400 - 150 * glide, 0, 154))
    }
  case 6:
    let w = 2250 + 170 * travel
    bg = shot("he", w, 2560 - w, 154)
  default: bg = shot("home", 2220 + 210 * travel, 0, 154)
  }
  if i == 0 || i == 7 { return bg }
  let enter = ease(CGFloat(n - cuts[i]) / 7)
  let exit = ease(CGFloat(cuts[i + 1] - n) / 6)
  let title = load("title\(i).png").move(0, -27 * (1 - enter)).fade(enter * exit)
  let cover = i == 1 ? shade.fade(enter) : i == 6 ? shade.fade(exit) : shade
  return title.composited(over: cover.composited(over: bg)).cropped(to: frame)
}

FileHandle.standardError.write(Data("Metal device \(device.name)\n".utf8))
let samples = CommandLine.arguments.dropFirst().compactMap(Int.init)
var buffer = Data(count: 1920 * 1080 * 4)
for index in samples.isEmpty ? Array(0..<600) : samples {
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
