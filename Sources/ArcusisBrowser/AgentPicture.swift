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
      _ request: AgentRequest, on page: AgentPageInput, visibleBox: CGRect? = nil
    ) async throws -> JSONValue {
      let facts = try await page.run("({...\(AgentPageScript.facts), devicePixelRatio})")
      func number(_ name: String) -> CGFloat { facts[name]?.doubleValue ?? 0 }
      let rect: CGRect
      if visibleBox == nil && request.isSet("fullPage") {
        rect = CGRect(
          x: 0, y: 0, width: number("fullWidth"), height: min(number("fullHeight"), 16_000))
      } else {
        if visibleBox != nil { try page.check(facts) }
        let viewport = CGRect(x: 0, y: 0, width: number("width"), height: number("height"))
        let part = visibleBox?.integral.intersection(viewport) ?? viewport
        rect = part.offsetBy(dx: number("scrollX"), dy: number("scrollY"))
      }
      return try await capture(
        request, on: page, rect: rect, pixelRatio: facts["devicePixelRatio"]?.doubleValue ?? 1)
    }

    /// The clip is in document coordinates. One output pixel should cover one CSS pixel.
    @MainActor
    static func capture(
      _ request: AgentRequest, on page: AgentPageInput, rect: CGRect, pixelRatio: CGFloat
    ) async throws -> JSONValue {
      let failure = AgentError(.pageError, "The page could not be drawn.")
      let scale = 1 / pixelRatio
      guard abs(rect.minX) <= 1_000_000, abs(rect.minY) <= 1_000_000,
        rect.width > 0, rect.height > 0, rect.width <= 16_384, rect.height <= 16_384,
        scale > 0, scale <= 4, max(rect.width, rect.height) * scale <= 16_384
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

      switch format {
      case "png":
        guard let size = pngSize(header) else { throw failure }
        if size == rect.size { return ["picture": .string(encoded)] }
        // Older surfaces can still return a device-resolution PNG despite the requested scale.
        guard let resized = await resize(encoded, fitting: rect.size) else { throw failure }
        return ["picture": .string(resized)]
      case "jpeg":
        guard header.starts(with: [0xff, 0xd8, 0xff]) else { throw failure }
      case "webp":
        guard header.starts(with: "RIFF".utf8), header[8..<12].elementsEqual("WEBP".utf8)
        else { throw failure }
      default: throw failure
      }
      return ["picture": .string(encoded), "mimeType": .string("image/\(format)")]
    }

    @concurrent
    private static func resize(_ encoded: String, fitting size: CGSize) async -> String? {
      guard let data = Data(base64Encoded: encoded) else { return nil }
      return await png(data, fitting: size)?.base64EncodedString()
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

    /// Makes a picture smaller if the screen draws a point with several dots, and cuts out a part.
    @concurrent
    static func png(_ data: Data, fitting size: CGSize, only box: CGRect? = nil) async -> Data? {
      if box == nil, pngSize(data) == size,
        data.suffix(8).elementsEqual([73, 69, 78, 68, 174, 66, 96, 130])
      {
        return data
      }
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: Int(max(size.width, size.height, 1)),
      ]
      let result = NSMutableData()
      guard let source = CGImageSourceCreateWithData(data as CFData, nil),
        let whole = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
        let image = box.map({ whole.cropping(to: $0.integral) }) ?? whole,
        let file = CGImageDestinationCreateWithData(
          result, UTType.png.identifier as CFString, 1, nil)
      else { return nil }
      CGImageDestinationAddImage(file, image, nil)
      return CGImageDestinationFinalize(file) ? result as Data : nil
    }
  }
#endif
