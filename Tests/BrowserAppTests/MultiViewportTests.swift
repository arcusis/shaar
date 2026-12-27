// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct MultiViewportTests {
  private let runtime = ViewportRuntime()
  private let target = TabPanelLeaseCenter.Target(
    tabID: UUID().uuidString, profileID: "profile", windowID: "window")

  private func start(_ selection: ViewportMatrix = .responsive) -> DeveloperViewportModel {
    let model = DeveloperViewportModel(runtime: runtime, target: target)
    model.start(selection)
    return model
  }

  @Test func bridgeRejectsUnownedTargets() async {
    let engine = ARCShaarRuntime()
    #expect(ARCPageRecordOperation.phase2Command.rawValue == 1012)
    await #expect(throws: (any Error).self) {
      _ = try await engine.pageRecordRequest(
        .phase2Command, payload: ["leaseID": 1, "commandID": 1, "params": [:]],
        tabID: "missing", profileID: "profile", windowID: "window")
    }
    let operations: [ARCViewportOperation] = [.open, .close, .add, .remove, .action, .frame]
    #expect(operations.map(\.rawValue) == Array(1013...1018))
    for operation in operations {
      await #expect(throws: (any Error).self) {
        _ = try await engine.viewportRequest(
          operation, payload: [:], tabID: "missing", profileID: "profile", windowID: "window")
      }
    }
    await #expect(throws: (any Error).self) {
      _ = try await ARCChromiumRuntime().viewportRequest(
        .open, payload: [:], tabID: "missing", profileID: "profile", windowID: "window")
    }
  }

  @Test func onlyAllowlistedDevicesInEitherOrientation() {
    let sizes = [
      "iphone15Pro": [393, 852], "ipad": [820, 1180], "pixel8": [412, 915],
      "desktop": [1280, 800], "desktop1440": [1440, 900],
    ]
    #expect(Set(ViewportDevice.allCases.map(\.rawValue)) == Set(sizes.keys))
    #expect(ViewportDevice(rawValue: "iPhone15Pro") == nil)
    let model = start()
    for device in ViewportDevice.allCases {
      for rotated in [false, true] {
        model.add(device, rotated: rotated)
        let payload = runtime.payloads(.add).last ?? [:]
        let dimensions = [payload["width"], payload["height"]].compactMap { $0 as? Int }
        #expect((rotated ? Array(dimensions.reversed()) : dimensions) == sizes[device.rawValue])
        #expect(payload["preset"] as? String == device.rawValue)
        #expect(Set(payload.keys) == ["preset", "width", "height", "leaseID"])
        #expect(model.viewports.last?.rotated == rotated)
        #expect(!device.title.isEmpty)
        model.remove(model.viewports.last?.id ?? 0)
      }
    }
  }

  @Test func trioOwnsOneLeaseAndEnforcesBounds() {
    let model = start()
    #expect(model.viewports.map(\.device) == [.iphone15Pro, .ipad, .desktop1440])
    #expect(runtime.payloads(.open).first?.isEmpty == true)
    model.add(.pixel8)
    model.add(.desktop)
    #expect(!model.canAdd)
    #expect(runtime.payloads(.add).count == 4)
    for id in [42, 4, 2, 1, 3] { model.remove(id) }
    #expect(!model.canRemove)
    #expect(model.viewports.map(\.id) == [3])
    #expect(runtime.payloads(.remove).compactMap { $0["viewportID"] as? Int } == [4, 2, 1])
    model.close()
    model.close()
    #expect(runtime.payloads(.close).count == 1)
    #expect(runtime.targets.allSatisfy { $0 == target })
    #expect(runtime.requests.dropFirst().allSatisfy { $0.1["leaseID"] as? Int == 17 })
  }

  @Test func pairsUseIdenticalMetricsAndNoUnsupportedEngineKeys() {
    let model = start(.theme)
    #expect(model.viewports.map(\.variant) == [.light, .dark])
    model.start(.bidi)
    #expect(model.viewports.map(\.variant) == [.english, .hebrew])
    #expect(runtime.payloads(.close).count == 1)
    #expect(runtime.payloads(.add).count == 4)
    for args in runtime.payloads(.add) {
      #expect(args["preset"] as? String == "desktop")
      #expect(Set(args.keys) == ["leaseID", "width", "height", "preset"])
    }
  }

  @Test func inputUsesPhysicalSourcePixelsAndOneBroadcast() {
    let model = start()
    let bounds = CGSize(width: 131, height: 284)
    for point in [CGPoint(x: -1, y: 0), CGPoint(x: 131, y: 20), CGPoint(x: 30, y: 284)] {
      model.click(1, at: point, in: bounds)
    }
    model.click(99, at: .zero, in: bounds)
    model.click(1, at: .zero, in: .zero)
    model.click(1, at: CGPoint(x: 65.5, y: 142), in: bounds)
    model.scroll(99, deltaX: 1, deltaY: 2)
    model.scroll(1, deltaX: -2001, deltaY: 0)
    model.scroll(1, deltaX: 1, deltaY: 2001)
    model.scroll(1, deltaX: -2000, deltaY: 2000)
    #expect(runtime.actions.count == 2)
    #expect(runtime.matches(0, ["kind": "click", "viewportID": 1, "x": 196, "y": 426]))
    #expect(
      runtime.matches(1, ["kind": "scroll", "viewportID": 1, "deltaX": -2000, "deltaY": 2000]))
  }

  @Test func rotateAndSafeAreaCommitOnlyOnAcknowledgement() {
    let model = start()
    let custom = ViewportInsets(top: 0, right: 12, bottom: 200, left: 8)
    model.safeArea(1, insets: ViewportInsets(top: -1))
    model.safeArea(1, insets: ViewportInsets(bottom: 201))
    model.rotate(99)
    #expect(runtime.actions.isEmpty)
    model.safeArea(1, insets: custom)
    #expect(runtime.matches(0, ["kind": "safeArea", "viewportID": 1, "insets": custom.payload]))
    model.rotate(1)
    #expect(runtime.matches(1, ["kind": "rotate", "viewportID": 1]))
    #expect(model.viewports.first?.size == CGSize(width: 852, height: 393))
    #expect(model.viewports.first?.insets == ViewportInsets(top: 8, bottom: 12, left: 200))
    #expect(model.viewports.first?.defaultInsets == ViewportInsets(right: 59, left: 34))
    runtime.reject = .action
    model.rotate(1)
    #expect(model.failed && model.viewports.first?.rotated == true)
    runtime.reject = nil
    model.rotate(1)
    #expect(model.viewports.first?.insets == custom)
    #expect(!model.failed)
  }

  @Test func navigationIsBoundedCredentialFreeAndShared() {
    let model = start()
    for invalid in [
      "javascript:void(0)", "https://a:b@example.invalid/", "http://", "data:,a",
      "https://example.invalid/" + String(repeating: "x", count: 8192),
    ] {
      model.navigate(invalid)
      #expect(model.failed)
    }
    #expect(runtime.actions.isEmpty)
    for (index, url) in ["https://example.invalid/", "http://localhost/", "file:///index.html"]
      .enumerated()
    {
      model.navigate(url)
      #expect(runtime.matches(index, ["kind": "navigate", "url": url]))
    }
  }

  @Test func capturesAreIndependentAndLateRepliesCannotPaintNewLease() throws {
    let model = start()
    model.refresh()
    #expect(runtime.frames.count == 3)
    runtime.frames.removeFirst()(runtime.frame(1), nil)
    #expect(model.viewports.first?.image != nil)
    #expect(model.viewports.first?.url == "https://example.invalid/")
    model.refresh()
    #expect(runtime.payloads(.frame).compactMap { $0["viewportID"] as? Int } == [1, 2, 3, 1])
    model.remove(2)
    runtime.frames.removeFirst()(runtime.frame(2), nil)
    #expect(model.viewports.map(\.id) == [1, 3])
    model.rotate(1)
    runtime.frames.removeFirst()(runtime.frame(3), nil)
    runtime.frames.removeFirst()(runtime.frame(1), nil)
    #expect(model.viewports.allSatisfy { $0.image == nil })
    model.refresh()
    let late = try #require(runtime.frames.first)
    model.start(.theme)
    late(runtime.frame(1), nil)
    #expect(model.viewports.first?.image == nil)
    #expect(!model.failed)
  }

  @Test func corruptMismatchedAndTransientFramesCanRetry() {
    let model = start()
    runtime.frames.removeFirst()(["viewportID": 1, "url": "", "data": "YWJj"], nil)
    runtime.frames.removeFirst()(runtime.frame(99), nil)
    runtime.frames.removeFirst()(nil, NSError(domain: "org.arcusis.shaar.engine.devtools", code: 3))
    #expect(model.viewports.allSatisfy { $0.frameFailed && $0.image == nil })
    model.refresh()
    #expect(runtime.frames.count == 3)
    runtime.frames.removeFirst()(runtime.frame(1), nil)
    #expect(model.viewports.first?.frameFailed == false)
    runtime.frames.removeFirst()(nil, NSError(domain: "org.arcusis.shaar.engine.devtools", code: 4))
    #expect(model.failed && model.viewports.isEmpty)
    model.refresh()
    #expect(runtime.payloads(.frame).count == 6)
  }

  @Test func overlappingStagesAndDelayedOpensCannotCloseReplacement() {
    runtime.delayOpen = true
    let old = start()
    old.start(.theme)
    old.add(.ipad)
    #expect(old.busy)
    let replacement = start()
    #expect(replacement.failed)
    old.close()
    replacement.start(.bidi)
    runtime.opens.removeFirst()(["leaseID": 17], nil)
    #expect(runtime.payloads(.close).isEmpty)
    runtime.opens.removeFirst()(["leaseID": 17], nil)
    #expect(replacement.viewports.count == 2)
    replacement.close()
    old.start(.responsive)
    old.close()
    runtime.opens.removeFirst()(["leaseID": 18], nil)
    #expect(runtime.payloads(.close).compactMap { $0["leaseID"] as? Int } == [17, 18])
  }

  @Test func setupAndEditingFailuresDoNotLeavePhantomChildren() {
    runtime.reject = .open
    let model = start()
    #expect(model.failed && !model.busy)
    runtime.reject = .add
    model.start(.responsive)
    #expect(model.failed && model.viewports.isEmpty)
    #expect(runtime.payloads(.close).count == 1)
    runtime.reject = nil
    model.start(.responsive)
    runtime.reject = .add
    model.add(.pixel8)
    #expect(model.failed && model.canAdd)
    runtime.reject = .remove
    model.remove(1)
    #expect(model.failed && model.viewports.count == 3)
  }

  @Test func hebrewCatalogHasDirectionalDeviceNamesAndTranslatedControls() {
    for key in ["iPhone 15 Pro", "iPad", "Pixel 8"] {
      let label = BrowserLocalization.string(key, table: "InspectorTools", language: .hebrew)
      #expect(label == "\u{200F}" + key)
    }
    let controls = ["Rotate viewport", "Scroll up", "Scroll down", "Remove viewport"]
    for key in controls + ViewportMatrix.allCases.map(\.rawValue) {
      let label = BrowserLocalization.string(key, table: "InspectorTools", language: .hebrew)
      #expect(!label.isEmpty && label != key)
    }
  }

  @Test func offscreenStageAndToolbarInBothDirections() {
    let model = start()
    for matrix in ViewportMatrix.allCases {
      model.start(matrix)
      for pane in model.viewports.reversed() {
        runtime.frames.removeLast()(runtime.frame(pane.id), nil)
      }
      for direction in [LayoutDirection.leftToRight, .rightToLeft] {
        let stage = MultiViewportStageView(model: model)
          .environment(\.layoutDirection, direction)
        let host = NSHostingView(rootView: stage)
        host.frame = NSRect(x: 0, y: 0, width: direction == .leftToRight ? 960 : 360, height: 560)
        host.layoutSubtreeIfNeeded()
        #expect(host.window == nil)
        #expect(host.fittingSize.height > 0)
        let toolbar = NSHostingView(rootView: MultiViewportToolbar(model: model))
        #expect(toolbar.fittingSize.height == 36)
      }
    }
  }
}

@MainActor
private final class ViewportRuntime: ARCChromiumRuntime {
  typealias Reply = @MainActor @Sendable ([String: Any]?, (any Error)?) -> Void
  var requests: [(ARCViewportOperation, [String: Any])] = []
  var targets: [TabPanelLeaseCenter.Target] = []
  var frames: [Reply] = []
  var opens: [Reply] = []
  var delayOpen = false
  var reject: ARCViewportOperation?
  private var lastID = 0

  func payloads(_ operation: ARCViewportOperation) -> [[String: Any]] {
    requests.filter { $0.0 == operation }.map(\.1)
  }

  var actions: [[String: Any]] { payloads(.action) }

  func matches(_ index: Int, _ args: [String: Any]) -> Bool {
    guard actions.indices.contains(index) else { return false }
    var expected = args
    expected["leaseID"] = 17
    return NSDictionary(dictionary: actions[index]).isEqual(to: expected)
  }

  func frame(_ id: Int) -> [String: Any] {
    [
      "viewportID": id, "url": "https://example.invalid/",
      "data":
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=",
    ]
  }

  override func viewportRequest(
    _ operation: ARCViewportOperation, payload: [String: Any], tabID: String,
    profileID: String, windowID: String, completion: @escaping Reply
  ) {
    requests.append((operation, payload))
    targets.append(.init(tabID: tabID, profileID: profileID, windowID: windowID))
    if reject == operation { return completion(nil, CocoaError(.featureUnsupported)) }
    switch operation {
    case .open:
      lastID = 0
      if delayOpen { opens.append(completion) } else { completion(["leaseID": 17], nil) }
    case .add:
      lastID += 1
      completion(["viewportID": lastID], nil)
    case .frame: frames.append(completion)
    default: completion([:], nil)
    }
  }
}
