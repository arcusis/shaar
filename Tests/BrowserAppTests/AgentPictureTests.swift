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
  }
#endif
