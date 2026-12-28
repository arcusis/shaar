// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ImageIO
  import ShaarAgentProtocol
  import UniformTypeIdentifiers

  enum AgentPicture {
    /// A visible element is measured in viewport coordinates after scrolling to it.
    @MainActor
    static func capture(
      _ request: AgentRequest, on page: AgentPageInput, elementBox: CGRect? = nil,
      marks: [AgentSetOfMark] = []
    ) async throws -> JSONValue {
      let facts = try await page.run(AgentPageScript.picture)
      func number(_ name: String) -> CGFloat { facts[name]?.doubleValue ?? 0 }
      if request.isSet("marks") { try page.check(facts) }
      let rect: CGRect
      if elementBox == nil && request.isSet("fullPage") {
        rect = CGRect(
          x: 0, y: 0, width: number("fullWidth"), height: min(number("fullHeight"), 16_000))
      } else {
        if elementBox != nil { try page.check(facts) }
        let viewport = CGRect(x: 0, y: 0, width: number("width"), height: number("height"))
        let part = elementBox?.intersection(viewport) ?? viewport
        if elementBox != nil && part.isEmpty {
          throw AgentError(.notVisible, "This element is not in the visible part of the page.")
        }
        rect = part.integral.offsetBy(dx: number("scrollX"), dy: number("scrollY"))
      }
      return try await capture(
        request, on: page, rect: rect, pixelRatio: facts["devicePixelRatio"]?.doubleValue ?? 1,
        viewportClip: rect.offsetBy(dx: -number("scrollX"), dy: -number("scrollY")), marks: marks)
    }

    /// The clip is in document coordinates. Scale the surface in Chromium before compression and transport.
    @MainActor
    static func capture(
      _ request: AgentRequest, on page: AgentPageInput, rect: CGRect, pixelRatio: CGFloat,
      viewportClip: CGRect? = nil, marks: [AgentSetOfMark] = []
    ) async throws -> JSONValue {
      let failure = AgentError(.pageError, "The page could not be drawn.")
      let edge = max(rect.width, rect.height)
      let width = request.number("width")
      let height = request.number("height")
      let factor: CGFloat
      if width != nil || height != nil {
        factor = min(
          width.map { CGFloat($0) / rect.width } ?? .infinity,
          height.map { CGFloat($0) / rect.height } ?? .infinity)
      } else {
        factor = request.isSet("raw") ? 1 : min(1, 1568 / edge)
      }
      let scale = factor / pixelRatio
      guard abs(rect.minX) <= 1_000_000, abs(rect.minY) <= 1_000_000,
        rect.width > 0, rect.height > 0, rect.width <= 16_384, rect.height <= 16_384,
        pixelRatio >= 0.25, scale > 0, scale <= 4, edge * factor <= 16_384, edge * scale <= 16_384
      else { throw failure }
      let format = request.text("format") ?? "png"
      var params: [String: Any] = [
        "format": format, "optimizeForSpeed": true, "captureBeyondViewport": true,
        "clip": [
          "x": rect.minX, "y": rect.minY, "width": rect.width, "height": rect.height,
          "scale": scale,
        ],
      ]
      if let quality = request.number("quality") { params["quality"] = quality }
      guard let encoded = try await page.call(.picture, params)["data"] as? String,
        let header = Data(base64Encoded: Data(encoded.utf8.prefix(32))), header.count == 24
      else { throw failure }

      let size = CGSize(
        width: max(1, (rect.width * factor).rounded()),
        height: max(1, (rect.height * factor).rounded()))
      let grid = request.isSet("grid")
      var redraw = grid || !marks.isEmpty
      switch format {
      case "png":
        guard let actual = pngSize(header) else { throw failure }
        // Older surfaces can still return a device-resolution PNG.
        redraw = redraw || actual != size
      case "jpeg":
        guard header.starts(with: [0xff, 0xd8, 0xff]) else { throw failure }
      case "webp":
        guard !redraw, header.starts(with: "RIFF".utf8), header[8..<12].elementsEqual("WEBP".utf8)
        else { throw failure }
      default: throw failure
      }
      if request.isSet("marks") { try page.check(await page.run(AgentPageScript.document)) }
      var output = encoded
      if redraw {
        guard
          let rendered = await render(
            encoded, size: size, clip: viewportClip ?? rect, marks: marks, grid: grid,
            jpeg: format == "jpeg", quality: request.number("quality"))
        else { throw failure }
        output = rendered
      }
      return try await deliver(output, format: format, inline: request.isSet("inline"))
    }

    @concurrent
    static func deliver(_ encoded: String, format: String, inline: Bool = false) async throws
      -> JSONValue
    {
      try Task.checkCancellation()
      if !inline && encoded.utf8.count >= 2 * 1024 * 1024 {
        guard let data = Data(base64Encoded: encoded) else {
          throw AgentError(.pageError, "Invalid picture data.")
        }
        let url = FileManager.default.temporaryDirectory.appending(
          path: "shaar-\(UUID()).\(format)")
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
          throw AgentError(.pageError, "Unable to create a temporary screenshot.")
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
          try file.write(contentsOf: data)
          try file.close()
        } catch {
          try? FileManager.default.removeItem(at: url)
          throw error
        }
        return ["path": .string(url.path)]
      }
      if format == "png" { return ["picture": .string(encoded)] }
      return ["picture": .string(encoded), "mimeType": .string("image/\(format)")]
    }

    /// Only the first 32 Base64 characters are needed for PNG's IHDR dimensions.
    private static func pngSize(_ data: Data) -> CGSize? {
      guard data.count >= 24, data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
        data.dropFirst(12).prefix(4).elementsEqual("IHDR".utf8)
      else { return nil }
      return data.withUnsafeBytes { bytes in
        let width = bytes.loadUnaligned(fromByteOffset: 16, as: UInt32.self).bigEndian
        let height = bytes.loadUnaligned(fromByteOffset: 20, as: UInt32.self).bigEndian
        return CGSize(width: Int(width), height: Int(height))
      }
    }

    @concurrent
    private static func render(
      _ encoded: String, size: CGSize, clip: CGRect, marks: [AgentSetOfMark], grid: Bool,
      jpeg: Bool, quality: Int?
    ) async -> String? {
      guard let data = Data(base64Encoded: encoded) else { return nil }
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: Int(max(size.width, size.height, 1)),
      ]
      let result = NSMutableData()
      guard let source = CGImageSourceCreateWithData(data as CFData, nil),
        let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
        let file = CGImageDestinationCreateWithData(
          result, (jpeg ? UTType.jpeg : UTType.png).identifier as CFString, 1, nil)
      else { return nil }
      let output: CGImage
      if grid || !marks.isEmpty {
        guard let annotated = AgentSetOfMark.render(image, clip: clip, marks: marks, grid: grid)
        else { return nil }
        output = annotated
      } else {
        output = image
      }
      var properties: [CFString: Any] = [:]
      if jpeg, let quality {
        properties[kCGImageDestinationLossyCompressionQuality] = Double(quality) / 100
      }
      CGImageDestinationAddImage(file, output, properties as CFDictionary)
      return CGImageDestinationFinalize(file) ? (result as Data).base64EncodedString() : nil
    }
  }
#endif
