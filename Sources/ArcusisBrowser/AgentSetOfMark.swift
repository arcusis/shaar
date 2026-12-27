// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import CoreText
  import Foundation
  import ShaarAgentProtocol

  struct AgentSetOfMark: Sendable {
    let ref: String
    let box: CGRect

    /// Reading a box never scrolls the page. Detached and hidden controls can disappear
    /// between the accessibility read and the measurement.
    @MainActor
    static func measure(_ controls: [(String, Int)], on page: AgentPageInput) async throws -> [Self]
    {
      // Keep a bounded number of box reads in flight, and paint in outline order.
      try await withThrowingTaskGroup(of: (Int, CGRect?).self) { group in
        var boxes = [CGRect?](repeating: nil, count: controls.count)
        for (index, control) in controls.enumerated() {
          try Task.checkCancellation()
          if index >= 8, let (slot, box) = try await group.next() { boxes[slot] = box }
          group.addTask {
            do {
              return (index, try await page.box(of: control.1))
            } catch  where [.notVisible, .pageError].contains(AgentError(error).code) {
              return (index, nil)
            }
          }
        }
        for try await (slot, box) in group { boxes[slot] = box }
        try Task.checkCancellation()
        return boxes.indices.compactMap { index in
          guard let box = boxes[index], !box.isEmpty else { return nil }
          return Self(ref: controls[index].0, box: box)
        }
      }
    }

    /// Convert top-left viewport coordinates to bottom-left bitmap pixels, including crops.
    func pixels(in clip: CGRect, size: CGSize) -> CGRect? {
      let part = box.intersection(clip)
      guard !part.isEmpty else { return nil }
      let x = size.width / clip.width
      let y = size.height / clip.height
      return CGRect(
        x: (part.minX - clip.minX) * x, y: (clip.maxY - part.maxY) * y,
        width: part.width * x, height: part.height * y)
    }

    static func render(_ image: CGImage, clip: CGRect, marks: [Self], grid: Bool) -> CGImage? {
      guard
        let context = CGContext(
          data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return nil }
      let size = CGSize(width: image.width, height: image.height)
      context.draw(image, in: CGRect(origin: .zero, size: size))
      let ink = CGColor(gray: 0, alpha: 0.8)
      let white = CGColor(gray: 1, alpha: 1)
      let accent = CGColor(red: 0.76, green: 0.04, blue: 0.22, alpha: 1)
      func label(_ text: String, at point: CGPoint, font: CTFont, fill: CGColor) {
        let attributes: [NSAttributedString.Key: Any] = [
          NSAttributedString.Key(kCTFontAttributeName as String): font,
          NSAttributedString.Key(kCTForegroundColorAttributeName as String): white,
        ]
        let line = CTLineCreateWithAttributedString(
          NSAttributedString(string: text, attributes: attributes))
        let width = ceil(CTLineGetTypographicBounds(line, nil, nil, nil)) + 6
        let height = ceil(CTFontGetAscent(font) + CTFontGetDescent(font)) + 2
        let x = max(0, min(point.x.rounded(), size.width - width))
        let y = max(0, min(point.y.rounded(), size.height) - height)
        context.setFillColor(fill)
        context.fill(CGRect(x: x, y: y, width: width, height: height))
        context.textPosition = CGPoint(x: x + 3, y: y + 1 + ceil(CTFontGetDescent(font)))
        CTLineDraw(line, context)
      }
      if grid {
        let width = size.width / 10
        let height = size.height / 10
        let font = CTFontCreateWithName(
          "Helvetica-Bold" as CFString, min(11, width / 3, height / 2), nil)
        for (column, letter) in "ABCDEFGHIJ".enumerated() {
          for row in 1...10 {
            let cell = CGRect(
              x: CGFloat(column) * width, y: CGFloat(10 - row) * height, width: width,
              height: height)
            context.setStrokeColor(ink)
            context.stroke(cell, width: 2)
            context.setStrokeColor(white)
            context.stroke(cell, width: 0.75)
            label(
              "\(letter)\(row)", at: CGPoint(x: cell.minX + 1, y: cell.maxY - 1), font: font,
              fill: ink)
          }
        }
      }
      let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 13, nil)
      for mark in marks {
        guard let rect = mark.pixels(in: clip, size: size) else { continue }
        context.setStrokeColor(white)
        context.stroke(rect, width: 4)
        context.setStrokeColor(accent)
        context.stroke(rect, width: 2)
        label(mark.ref, at: CGPoint(x: rect.minX, y: rect.maxY), font: font, fill: accent)
      }
      return context.makeImage()
    }
  }
#endif
