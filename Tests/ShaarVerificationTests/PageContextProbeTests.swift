// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Testing

@testable import ArcusisBrowser
@testable import ShaarVerification

@Suite @MainActor
struct PageContextProbeTests {
  @Test func interceptionRequiresExactFixtureAndBothLaunchFlags() throws {
    let fixture = try #require(URL(string: "http://127.0.0.1:48123/account"))
    let bundle = "com.arcusis.browser.verification"
    let flags = ["SHAAR_ENGINE_TESTING": "1", "SHAAR_PAGE_MENU_PROBE": "1"]
    @MainActor func allowed(_ url: URL, _ identifier: String?, _ environment: [String: String])
      -> Bool
    {
      PageContextProbe.permitsInterception(
        url, bundleIdentifier: identifier, environment: environment)
    }
    #expect(allowed(fixture, bundle, flags))
    #expect(!allowed(fixture, nil, flags))
    #expect(!allowed(fixture, "com.arcusis.browser", flags))
    for key in flags.keys {
      var missing = flags
      missing[key] = nil
      #expect(!allowed(fixture, bundle, missing))
      missing[key] = "0"
      #expect(!allowed(fixture, bundle, missing))
    }
    for value in [
      "http://example.org:48123/account", "http://127.0.0.1:48123/other",
      "http://test@127.0.0.1:48123/account", "http://127.0.0.1:48123/account?x=1",
      "http://127.0.0.1:48123/account#fragment",
    ] {
      let url = try #require(URL(string: value))
      #expect(!allowed(url, bundle, flags))
    }
  }

  @Test func pinsSelectOnlySupportedFallbackAndNativeEngines() throws {
    let resources = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let pin = resources.appending(path: "ChromiumEngine/pin.json")
    try FileManager.default.createDirectory(
      at: pin.deletingLastPathComponent(), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: resources) }
    @MainActor func native(_ json: String) throws -> Bool {
      try Data(json.utf8).write(to: pin)
      return try PageContextProbe.usesNativeEngine(resources: resources)
    }
    #expect(try native(#"{"releaseTag":"engine-157.0.8103.51-shaar.56"}"#) == false)
    #expect(try native(#"{"releaseTag":"engine-157.0.8103.51-shaar.68"}"#))
    for invalid in [
      "{}", "broken", #"{"releaseTag":"engine-157.0.8103.51-shaar.57"}"#,
      #"{"releaseTag":"engine-157.0.8103.51-shaar.58"}"#,
    ] {
      #expect(throws: (any Error).self) { try native(invalid) }
    }
  }

  @Test func hitPointMustBeTwoNormalizedCoordinatesForRequestedElement() throws {
    func reply(_ values: [Double]) -> [String: Any] {
      ["result": ["value": ["points": ["text": values]]]]
    }
    let point = try PageContextProbe.fixturePoint("text", in: reply([0, 1]))
    #expect(point.x == 0 && point.y == 1)
    for invalid: [Double] in [[], [0], [0, 1, 0], [-0.1, 0], [0.1, 1.1], [.nan, 0]] {
      #expect(throws: (any Error).self) {
        try PageContextProbe.fixturePoint("text", in: reply(invalid))
      }
    }
    for invalid in [[:], reply([0, 0])] {
      #expect(throws: (any Error).self) { try PageContextProbe.fixturePoint("image", in: invalid) }
    }
  }

  @Test func onlySinglePixelFixtureImagesYieldColorEvidence() throws {
    @MainActor func encoded(_ width: Int, type: NSBitmapImageRep.FileType) throws -> Data {
      let image = try #require(
        NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 1, bitsPerSample: 8,
          samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
          bytesPerRow: 0, bitsPerPixel: 0))
      let bytes = try #require(image.bitmapData)
      for offset in 0..<(width * 4) { bytes[offset] = 255 }
      return try #require(image.representation(using: type, properties: [:]))
    }
    for type in [NSBitmapImageRep.FileType.png, .tiff] {
      #expect(try PageContextProbe.pixel(in: encoded(1, type: type)) == [255, 255, 255, 255])
      #expect(try PageContextProbe.pixel(in: encoded(2, type: type)) == nil)
    }
    #expect(PageContextProbe.pixel(in: Data()) == nil)
  }

  private final class Handler: NSObject {
    @objc func action(_ item: NSMenuItem) {}
    @objc func copyImage(_ item: NSMenuItem) {}
  }

  @Test func appendedActionsRequireOrderedSuffixSeparatorAndOriginalOwner() {
    let handler = Handler()
    let selector = #selector(Handler.action(_:))
    let expected = ["Copy as Plain Text", "Copy as Markdown"]
    let actions = expected.map { title in
      let item = NSMenuItem(title: ShellL10n.string(title), action: selector, keyEquivalent: "")
      item.target = handler
      item.representedObject = handler
      return item
    }
    @MainActor func accepts(_ items: [NSMenuItem]) -> Bool {
      PageContextProbe.nativeActions(
        in: items, expected: expected, command: handler, selector: selector) != nil
    }
    let items = [NSMenuItem.separator()] + actions
    #expect(accepts(items))
    #expect(!accepts(actions))
    #expect(!accepts([.separator(), actions[1], actions[0]]))
    actions[0].isEnabled = false
    #expect(!accepts(items))
    actions[0].isEnabled = true
    actions[0].representedObject = Handler()
    #expect(!accepts(items))
    actions[0].representedObject = handler
    actions[0].action = #selector(Handler.copyImage(_:))
    #expect(!accepts(items))
    actions[0].action = selector
    actions[0].target = nil
    #expect(!accepts(items))
  }

  @Test func stockImageCopyRequiresOneEnabledIndependentChromiumCommand() {
    let controller = Handler()
    let copy = NSMenuItem(
      title: "Copy Image", action: #selector(Handler.copyImage(_:)), keyEquivalent: "")
    copy.target = controller
    let selector = #selector(Handler.action(_:))
    @MainActor func accepts(_ items: [NSMenuItem]) -> Bool {
      PageContextProbe.chromiumCopyImage(in: items[...], excluding: selector)?.item === copy
    }
    #expect(accepts([copy, .separator()]))
    #expect(!accepts([copy, copy]))
    copy.isEnabled = false
    #expect(!accepts([copy]))
    copy.isEnabled = true
    copy.action = selector
    #expect(!accepts([copy]))
    copy.action = NSSelectorFromString("missingImageAction:")
    #expect(!accepts([copy]))
  }
}
