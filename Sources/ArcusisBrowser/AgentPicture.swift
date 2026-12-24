// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ImageIO
  import UniformTypeIdentifiers

  enum AgentPicture {
    /// Makes a picture smaller if the screen draws a point with several dots, and cuts out a part.
    @concurrent
    static func png(_ data: Data, fitting size: CGSize, only box: CGRect? = nil) async -> Data? {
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
