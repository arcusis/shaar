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
      _ options: [String: JSONValue] = [:], ratio: CGFloat = 1
    ) async throws -> JSONValue {
      let page = AgentPageInput(engine: engine, target: FakeAgentTabs.target)
      return try await AgentPicture.capture(
        AgentRequest(.screenshot, options), on: page, rect: rect, pixelRatio: ratio)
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

    @Test func rejectsUndecodableOversizedPNG() async throws {
      let png = FakeAgentEngine.picture(width: 80, height: 40)
      engine.replies[.picture] = ["data": String(png.prefix(32))]
      await #expect(throws: AgentError.self) { try await capture() }
    }

    @Test func rejectsInvalidScaleAndUnexpectedData() async {
      for ratio: CGFloat in [0, -1, .nan, 0.1] {
        await #expect(throws: AgentError.self) { try await capture(ratio: ratio) }
      }
      #expect(engine.calls.isEmpty)
      engine.replies[.picture] = ["data": FakeAgentEngine.picture(width: 40, height: 20)]
      for format in ["webp", "jpeg"] {
        await #expect(throws: AgentError.self) { try await capture(["format": .string(format)]) }
      }
      for text in ["", "QUJD", String(repeating: "A", count: 100)] {
        engine.replies[.picture] = ["data": text]
        await #expect(throws: AgentError.self) { try await capture() }
      }
    }

    @Test func capsLongEdgeBeforeCompressionAndHonorsBounds() async throws {
      let page = AgentPageInput(engine: engine, target: FakeAgentTabs.target)
      let large = CGRect(x: 1, y: 2, width: 2400, height: 1200)
      func check(_ options: [String: JSONValue], width: Int) async throws {
        let encoded = FakeAgentEngine.picture(width: width, height: width / 2)
        engine.replies[.picture] = ["data": encoded]
        let answer = try await AgentPicture.capture(
          AgentRequest(.screenshot, options), on: page, rect: large, pixelRatio: 2)
        #expect(answer["picture"]?.stringValue == encoded)
        let clip = try #require(engine.params(of: .picture).last?["clip"] as? [String: CGFloat])
        #expect(clip["width"] == 2400)
        #expect(clip["scale"] == CGFloat(width) / 4800)
      }
      try await check([:], width: 1568)
      try await check(["raw": true], width: 2400)
      try await check(["width": 2048], width: 2048)
      try await check(["height": 1000], width: 2000)
      try await check(["width": 1200, "height": 400], width: 800)
      engine.replies[.picture] = ["data": FakeAgentEngine.picture(width: 1200, height: 2400)]
      let result = try await AgentPicture.capture(
        AgentRequest(.screenshot), on: page, rect: CGRect(x: 0, y: 0, width: 1200, height: 2400),
        pixelRatio: 1)
      let data = try #require(result["picture"]?.stringValue.flatMap { Data(base64Encoded: $0) })
      let image = try #require(NSBitmapImageRep(data: data))
      #expect(image.pixelsHigh == 1568 && image.pixelsWide == 784)
    }

    @Test func spillsAtTheEncodedBoundaryOnly() async throws {
      let bytes = Data(repeating: 42, count: 3 * 512 * 1024)
      let encoded = bytes.base64EncodedString()
      let small = bytes.dropLast(3).base64EncodedString()
      #expect(try await AgentPicture.deliver(small, format: "png") == ["picture": .string(small)])
      #expect(
        try await AgentPicture.deliver(encoded, format: "png", inline: true)["picture"] != nil)
      let response = try await AgentPicture.deliver(encoded, format: "jpeg")
      let path = try #require(response["path"]?.stringValue)
      defer { try? FileManager.default.removeItem(atPath: path) }
      #expect(path.hasSuffix(".jpeg"))
      let attributes = try FileManager.default.attributesOfItem(atPath: path)
      #expect(attributes[.posixPermissions] as? Int == 0o600)
      #expect(response["picture"] == nil)
      #expect(try Data(contentsOf: URL(filePath: path)) == bytes)
      await #expect(throws: AgentError.self) {
        try await AgentPicture.deliver(encoded + "!", format: "png")
      }
    }

    @Test func paintsBadgesAndGridInBitmapCoordinates() throws {
      let clip = CGRect(x: 10, y: -100, width: 800, height: 600)
      let size = CGSize(width: 400, height: 300)
      let mark = AgentSetOfMark(ref: "e37", box: CGRect(x: 0, y: 0, width: 90, height: 60))
      let hidden = AgentSetOfMark(ref: "e38", box: CGRect(x: 0, y: 900, width: 10, height: 10))
      #expect(mark.pixels(in: clip, size: size) == CGRect(x: 0, y: 220, width: 40, height: 30))
      #expect(hidden.pixels(in: clip, size: size) == nil)
      let data = try #require(Data(base64Encoded: FakeAgentEngine.picture(width: 400, height: 300)))
      let image = try #require(NSBitmapImageRep(data: data)?.cgImage)
      func bitmap(_ marks: [AgentSetOfMark], grid: Bool = false) throws -> NSBitmapImageRep {
        let result = try #require(
          AgentSetOfMark.render(image, clip: clip, marks: marks, grid: grid))
        return NSBitmapImageRep(cgImage: result)
      }
      let badge = try bitmap([mark, hidden])
      #expect(badge.colorAt(x: 2, y: 53)?.alphaComponent == 1)
      #expect(badge.colorAt(x: 2, y: 247)?.alphaComponent == 0)
      let other = try bitmap([AgentSetOfMark(ref: "e12", box: mark.box)])
      #expect(
        badge.representation(using: .png, properties: [:])
          != other.representation(using: .png, properties: [:]))
      let grid = try bitmap([], grid: true)
      for x in 0..<10 {
        for y in 0..<10 {
          #expect((grid.colorAt(x: x * 40 + 2, y: y * 30 + 2)?.alphaComponent ?? 0) > 0)
        }
      }
      #expect(grid.colorAt(x: 35, y: 25)?.alphaComponent == 0)
    }

    @Test func overlaysJPEGWithQuality() async throws {
      let png = try #require(Data(base64Encoded: FakeAgentEngine.picture(width: 40, height: 20)))
      let bitmap = try #require(NSBitmapImageRep(data: png))
      let jpeg = try #require(bitmap.representation(using: .jpeg, properties: [:]))
      engine.replies[.picture] = ["data": jpeg.base64EncodedString()]
      let answer = try await capture(["format": "jpeg", "quality": 82, "grid": true])
      #expect(answer["mimeType"] == "image/jpeg")
      let bytes = try #require(answer["picture"]?.stringValue.flatMap { Data(base64Encoded: $0) })
      #expect(bytes.starts(with: [0xff, 0xd8, 0xff]))
      #expect(bytes != jpeg)
    }
  }
#endif
