// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  @MainActor
  @Suite struct AgentPictureTests {
    private let engine = FakeAgentEngine()
    private let rect = CGRect(x: 12, y: 320, width: 40, height: 20)

    private func capture(
      _ options: [String: JSONValue] = [:], ratio: CGFloat = 1, area: CGRect? = nil
    ) async throws -> JSONValue {
      let page = AgentPageInput(engine: engine, target: FakeAgentTabs.target)
      return try await AgentPicture.capture(
        AgentRequest(.screenshot, options), on: page, rect: area ?? rect, pixelRatio: ratio)
    }

    @Test func clipsTheScrolledViewportFullDocumentAndVisibleElement() async throws {
      let page = AgentPageInput(engine: engine, target: FakeAgentTabs.target, document: "1")
      engine.scriptResult =
        [
          "document": "1", "width": 80, "height": 60, "scrollX": 12, "scrollY": 300,
          "fullWidth": 120, "fullHeight": 20_000, "devicePixelRatio": 2,
        ] as [String: Any]
      func check(_ params: [String: JSONValue], box: CGRect? = nil, expected: CGRect) async throws {
        let encoded = FakeAgentEngine.picture(
          width: Int(expected.width), height: Int(expected.height))
        engine.replies[.picture] = ["data": encoded]
        let result = try await AgentPicture.capture(
          AgentRequest(.screenshot, params), on: page, visibleBox: box)
        #expect(result["picture"]?.stringValue == encoded)
        let clip = try #require(engine.params(of: .picture).last?["clip"] as? [String: CGFloat])
        #expect(
          clip == [
            "x": expected.minX, "y": expected.minY, "width": expected.width,
            "height": expected.height, "scale": 0.5,
          ])
      }
      try await check([:], expected: CGRect(x: 12, y: 300, width: 80, height: 60))
      try await check(["fullPage": true], expected: CGRect(x: 0, y: 0, width: 120, height: 16_000))
      try await check(
        ["fullPage": true, "ref": "e1"], box: CGRect(x: -0.5, y: 20.2, width: 40, height: 19.5),
        expected: rect)
    }

    @Test(arguments: [1.0, 1.25, 2.0])
    func keepsNativePNGAndScalesTheClip(ratio: Double) async throws {
      let encoded = FakeAgentEngine.picture(width: 40, height: 20)
      engine.replies[.picture] = ["data": encoded]
      let result = try await capture(ratio: ratio)
      #expect(result == ["picture": .string(encoded)])
      let params = try #require(engine.params(of: .picture).first)
      #expect(params["format"] as? String == "png")
      #expect(params["quality"] == nil)
      #expect(params["optimizeForSpeed"] as? Bool == true)
      #expect(params["captureBeyondViewport"] as? Bool == true)
      let clip = try #require(params["clip"] as? [String: CGFloat])
      #expect(clip == ["x": 12, "y": 320, "width": 40, "height": 20, "scale": 1 / CGFloat(ratio)])
      #expect(engine.calls.count == 1)
    }

    @Test func keepsNativeCompressedImages() async throws {
      let png = try #require(Data(base64Encoded: FakeAgentEngine.picture(width: 1, height: 1)))
      let bitmap = try #require(NSBitmapImageRep(data: png))
      let jpeg = try #require(bitmap.representation(using: .jpeg, properties: [:]))
      let webp = "UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEADsD+JaQAA3AAAAAA"
      for (format, encoded) in [("jpeg", jpeg.base64EncodedString()), ("webp", webp)] {
        engine.replies[.picture] = ["data": encoded]
        let result = try await capture(
          ["format": .string(format), "quality": 88], area: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(result["picture"]?.stringValue == encoded)
        #expect(result["mimeType"]?.stringValue == "image/\(format)")
        let params = try #require(engine.params(of: .picture).last)
        #expect(params["quality"] as? Int == 88)
        #expect(params["format"] as? String == format)
      }
    }

    @Test func reducesUnexpectedRetinaPNG() async throws {
      engine.replies[.picture] = ["data": FakeAgentEngine.picture(width: 80, height: 40)]
      let result = try await capture(ratio: 2)
      let encoded = try #require(result["picture"]?.stringValue)
      let data = try #require(Data(base64Encoded: encoded))
      let image = try #require(NSBitmapImageRep(data: data))
      #expect(image.pixelsWide == 40 && image.pixelsHigh == 20)
    }

    @Test func skipsImageIOUnlessResizingOrCropping() async throws {
      let encoded = FakeAgentEngine.picture(width: 40, height: 20)
      let data = try #require(Data(base64Encoded: encoded))
      #expect(await AgentPicture.png(data, fitting: rect.size) == data)
      let crop = CGRect(x: 2.5, y: 4, width: 10, height: 6)
      let cropped = await AgentPicture.png(data, fitting: rect.size, only: crop)
      let image = try #require(cropped.flatMap(NSBitmapImageRep.init))
      #expect(image.pixelsWide == 11 && image.pixelsHigh == 6)
      #expect(await AgentPicture.png(Data(), fitting: rect.size) == nil)
    }

    @Test func rejectsInvalidScaleAndUnexpectedData() async {
      for ratio: CGFloat in [0, -1, .nan, 0.1] {
        await #expect(throws: AgentError.self) { try await capture(ratio: ratio) }
      }
      #expect(engine.calls.isEmpty)
      for format in ["webp", "jpeg"] {
        await #expect(throws: AgentError.self) { try await capture(["format": .string(format)]) }
      }
      for text in ["", "QUJD", String(repeating: "A", count: 100)] {
        engine.replies[.picture] = ["data": text]
        await #expect(throws: AgentError.self) { try await capture() }
      }
    }
  }
#endif
