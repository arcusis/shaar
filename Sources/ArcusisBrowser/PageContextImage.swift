// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Only accept a cached raster from the inspected main frame. Never request its URL ourselves.
struct PageContextImage: Sendable {
  enum Action { case copy, download }
  private static let maxBytes = 16 * 1024 * 1024
  private let data: Data
  private let fileExtension: String
  private let pixels: CGImage

  static func frameID(in reply: [String: Any], page: URL, image: URL) -> String? {
    guard let tree = reply["frameTree"] as? [String: Any],
      let frame = tree["frame"] as? [String: Any],
      frame["url"] as? String
        == page.absoluteString.split(separator: "#", maxSplits: 1).first.map(String.init),
      let resources = tree["resources"] as? [[String: Any]],
      resources.contains(where: {
        $0["url"] as? String == image.absoluteString && $0["type"] as? String == "Image"
          && ($0["contentSize"] as? Int ?? 0) <= maxBytes
      })
    else { return nil }
    return frame["id"] as? String
  }

  @concurrent static func decode(_ encoded: String) async -> Self? { Self(encoded: encoded) }

  init?(encoded: String) {
    guard encoded.utf8.count <= (Self.maxBytes + 2) / 3 * 4,
      let data = Data(base64Encoded: encoded), data.count <= Self.maxBytes,
      let source = CGImageSourceCreateWithData(data as CFData, nil),
      let identifier = CGImageSourceGetType(source) as String?,
      let type = UTType(identifier),
      [
        "public.png", "public.jpeg", "com.compuserve.gif", "org.webmproject.webp", "public.heic",
        "public.avif",
      ].contains(identifier),
      let fileExtension = type.preferredFilenameExtension,
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0, width <= 24_000_000 / height,
      let pixels = CGImageSourceCreateImageAtIndex(source, 0, nil),
      CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    else { return nil }
    self.data = data
    self.fileExtension = fileExtension
    self.pixels = pixels
  }

  @MainActor func copy(to pasteboard: NSPasteboard, ifUnchangedSince count: Int) -> Bool {
    guard pasteboard.changeCount == count else { return false }
    pasteboard.clearContents()
    return pasteboard.writeObjects([NSImage(cgImage: pixels, size: .zero)])
  }

  @concurrent func save(in directory: URL, source: URL) async throws -> URL {
    guard directory.isFileURL else { throw CocoaError(.fileWriteInvalidFileName) }
    let base = source.deletingPathExtension().lastPathComponent.unicodeScalars
      .filter { CharacterSet.alphanumerics.contains($0) || "-_".unicodeScalars.contains($0) }
      .prefix(48)
    let name = base.isEmpty ? "Image" : String(String.UnicodeScalarView(base))
    for index in 1...1000 {
      try Task.checkCancellation()
      let stem = index == 1 ? name : "\(name) (\(index))"
      let url = directory.appendingPathComponent(stem).appendingPathExtension(fileExtension)
      do {
        try data.write(to: url, options: .withoutOverwriting)
        return url
      } catch CocoaError.fileWriteFileExists {
        continue
      }
    }
    throw CocoaError(.fileWriteFileExists)
  }
}
