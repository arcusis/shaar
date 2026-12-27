// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import JavaScriptCore
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct VitalsHUDTests {
  @Test func nativeSwitchesUseDeveloperTransportAndLeaveOtherOverlaysAlone() async throws {
    let store = BrowserStore()
    store.perform(.open(try #require(URL(string: "https://vitals.example"))))
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let profile = try #require(store.session.profileID(forTabID: tab.id))
    let target = SiteControlTarget(tabID: tab.id, profileID: profile, url: tab.url)
    let runtime = VitalsRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "vitals-window", store: store)
    defer { engine.suspensionTask?.cancel() }
    let page = DeveloperPageModel(target: target, engine: engine)
    let model = page.vitals
    model.start()
    for overlay in VitalsHUDModel.Overlay.allCases { model.set(overlay, enabled: true) }
    model.setHeatmap(true)
    await model.worker?.value
    #expect(model.failure == nil)
    #expect(!page.simulation.isActive)
    #expect(
      runtime.recorder.methods.prefix(4).elementsEqual([
        "Overlay.enable", "Overlay.setShowPaintRects", "Overlay.setShowLayoutShiftRegions",
        "Overlay.setShowFPSCounter",
      ]))
    #expect(runtime.recorder.switches == [["result": true], ["result": true], ["show": true]])
    #expect(runtime.target == [tab.id.uuidString, profile.uuidString, "vitals-window"])
    page.update(target: target, committed: true)
    #expect(model.paths.isEmpty)
    await model.worker?.value
    #expect(runtime.recorder.additions == 1)
    #expect(runtime.recorder.switches.count == 6)
    page.close()
    await model.worker?.value
    #expect(!model.active)
    #expect(
      runtime.recorder.switches.suffix(3).elementsEqual([
        ["result": false], ["result": false], ["show": false],
      ]))
    #expect(!runtime.recorder.methods.contains("Overlay.disable"))
    #expect(runtime.recorder.removed == ["script-1"])
    #expect(runtime.recorder.expressions.last == DeveloperRenderThrashScript.dispose)
  }

  @Test func toggleOffRemovesBootstrapAndDisposesOnlyOnExit() async throws {
    let recorder = VitalsRecorder()
    let model = VitalsHUDModel(call: recorder.reply)
    model.start()
    await model.worker?.value
    #expect(recorder.additions == 0)
    #expect(model.paths[.fps]?.count == 1)
    model.set(.shifts, enabled: true)
    model.setHeatmap(true)
    await model.worker?.value
    #expect(recorder.source == DeveloperRenderThrashScript.install(heatmap: true))
    #expect(recorder.expressions.contains(recorder.source))
    #expect(!recorder.source.contains("innerHTML"))
    model.set(.shifts, enabled: false)
    model.setHeatmap(false)
    await model.worker?.value
    #expect(recorder.switches == [["result": true], ["result": false]])
    #expect(recorder.removed == ["script-1"])
    #expect(model.paths[.fps]?.count == 3)
    #expect(recorder.expressions.last == DeveloperRenderThrashScript.sample)
    #expect(!recorder.expressions.contains(DeveloperRenderThrashScript.dispose))
    model.setHeatmap(true)
    await model.worker?.value
    model.stop()
    model.stop()
    await model.worker?.value
    #expect(recorder.removed == ["script-1", "script-2"])
    #expect(model.paths.isEmpty)
    #expect(model.overlays.isEmpty)
  }

  @Test func delayedRegistrationCannotOutliveStopOrRemoveTheNextRegistration() async throws {
    let recorder = VitalsRecorder()
    var pending: CheckedContinuation<Void, Never>?
    let model = VitalsHUDModel { method, params in
      if method == "Page.addScriptToEvaluateOnNewDocument", recorder.additions == 0 {
        await withCheckedContinuation { pending = $0 }
      }
      return recorder.reply(method, params)
    }
    model.start()
    model.setHeatmap(true)
    try #require(await eventually { pending != nil })
    model.stop()
    model.start()
    model.setHeatmap(true)
    pending?.resume()
    await model.worker?.value
    #expect(recorder.removed == ["script-1"])
    #expect(recorder.additions == 2)
    #expect(model.heatmap)
    model.stop()
    await model.worker?.value
    #expect(recorder.removed == ["script-1", "script-2"])
  }

  @Test func malformedRepliesAreRecoverableWithoutInventingIdentifiers() async {
    let recorder = VitalsRecorder()
    recorder.malformed = true
    let model = VitalsHUDModel(call: recorder.reply)
    model.start()
    model.setHeatmap(true)
    await model.worker?.value
    #expect(model.failure != nil)
    model.setHeatmap(false)
    await model.worker?.value
    #expect(model.failure != nil)
    #expect(recorder.removed.isEmpty)
    recorder.malformed = false
    model.documentChanged()
    await model.worker?.value
    #expect(model.failure == nil)
    #expect(model.reading.metrics.fps == 60)
    model.stop()
    await model.worker?.value
  }

  @Test func overlayFailureDoesNotBlockSamplingAndCleanupRetriesOnlyFailedCommands() async {
    let recorder = VitalsRecorder()
    var removals = 0
    let model = VitalsHUDModel { method, params in
      if method == "Overlay.setShowFPSCounter" { throw InspectorFailure.targetUnavailable }
      if method == "Page.removeScriptToEvaluateOnNewDocument" {
        removals += 1
        if removals == 1 { throw InspectorFailure.targetUnavailable }
      }
      return recorder.reply(method, params)
    }
    model.start()
    model.set(.paint, enabled: true)
    model.set(.fps, enabled: true)
    model.setHeatmap(true)
    await model.worker?.value
    #expect(model.failure != nil)
    #expect(model.reading.metrics.lcp == 1700)
    model.stop()
    await model.worker?.value
    #expect(recorder.switches == [["result": true], ["result": false]])
    #expect(removals == 2)
    #expect(recorder.removed == ["script-1"])
  }

  @Test func staleSampleCannotPopulateNextDocument() async throws {
    let recorder = VitalsRecorder()
    var pending: CheckedContinuation<Void, Never>?
    let model = VitalsHUDModel { method, params in
      if params["expression"] as? String == DeveloperRenderThrashScript.sample, pending == nil {
        await withCheckedContinuation { pending = $0 }
        return ["result": ["value": ["timeOrigin": 10, "fps": 2]]]
      }
      return recorder.reply(method, params)
    }
    model.start()
    try #require(await eventually { pending != nil })
    model.documentChanged()
    pending?.resume()
    await model.worker?.value
    #expect(model.paths[.fps]?.count == 1)
    #expect(model.paths[.fps]?[0] == 60)
    model.stop()
    await model.worker?.value
  }

  @Test func sparklineWrapsAndLeavesGapsForUnavailableReadings() throws {
    var ring = VitalsSparkline(capacity: 4)
    #expect(ring.path.isEmpty)
    for value in [0.0, 1, 2, 3, 4, 5] { ring.append(value) }
    #expect(ring.count == 4)
    #expect((0..<4).map { ring[$0] } == [2, 3, 4, 5])
    #expect(ring.path.boundingRect.width == VitalsSparkline.size.width)
    ring.append(.nan)
    ring.append(-1)
    ring.append(nil)
    #expect(ring[0] == 5)
    #expect(ring[1] == nil && ring[2] == nil && ring[3] == nil)
    ring.append(0)
    ring.append(0)
    #expect(ring.path.boundingRect.height == 0)
  }

  @Test func voiceOverSummaryUnitsQualityAndInvalidPageValues() {
    let reading = VitalsReading([
      "fps": 60, "lcp": 1250, "cls": 0.12, "inp": 512, "tasks": 7, "mutations": 55,
    ])
    let spoken = reading.summary.unicodeScalars.filter { !$0.properties.isBidiControl }
    #expect(String(spoken) == "FPS 60, LCP 1.25s, CLS 0.120, INP 512ms")
    for key in ["FPS %@, LCP %@, CLS %@, INP %@", "CLS regions", "FPS overlay"] {
      let hebrew = BrowserLocalization.string(key, table: "InspectorTools", language: .hebrew)
      #expect(hebrew.hasPrefix("\u{200F}"))
    }
    #expect(reading.quality(.fps) == .good)
    #expect(reading.quality(.lcp) == .good)
    #expect(reading.quality(.cls) == .needsImprovement)
    #expect(reading.quality(.inp) == .poor)
    #expect(reading.tasks == 7 && reading.mutations == 55)
    #expect(VitalsReading(["fps": 30]).quality(.fps) == .needsImprovement)
    #expect(VitalsReading(["fps": 29]).quality(.fps) == .poor)
    let invalid = VitalsReading([
      "fps": true, "lcp": -1, "cls": Double.nan, "inp": Double.infinity,
      "tasks": -2, "shifts": false, "mutations": 0.5, "commits": 1e100,
    ])
    #expect(invalid.tasks == nil && invalid.shifts == nil)
    #expect(invalid.mutations == nil && invalid.commits == nil)
    #expect(invalid.summary.contains(PerformanceQuality.unavailable.title))
    for metric in VitalsReading.Metric.allCases {
      #expect(invalid.display(metric) == "—")
      #expect(invalid.quality(metric) == .unavailable)
    }
  }

  @Test func offscreenCapsuleAndCardFitBothDirections() async throws {
    let recorder = VitalsRecorder()
    let model = VitalsHUDModel(call: recorder.reply)
    model.start()
    model.setHeatmap(true)
    await model.worker?.value
    for direction in [LayoutDirection.leftToRight, .rightToLeft] {
      for expanded in [false, true] {
        let view = VitalsCanvasHUD(model: model, expanded: expanded)
          .environment(\.layoutDirection, direction)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        #expect(image.width == 240)
        #expect(expanded ? image.height > 150 : image.height == 28)
      }
    }
    model.stop()
    await model.worker?.value
  }

  @Test func pageCollectorMeasuresActivityWithoutChangingReactSemantics() throws {
    let js = try #require(JSContext())
    js.evaluateScript(
      """
      const window = globalThis, top = window, location = {protocol:'https:'};
      const addEventListener = () => {}, removeEventListener = () => {};
      let now = 0, cancelled = false, disconnected = 0, painted = 0, removed = 0;
      const performance = {now:() => now, timeOrigin:10};
      let frame, mutate;
      function requestAnimationFrame(f) { frame = f; return 42; }
      function cancelAnimationFrame(id) { cancelled = id === 42; }
      const callbacks = {};
      globalThis.PerformanceObserver = class {
        static supportedEntryTypes = ['longtask','layout-shift','largest-contentful-paint','event'];
        constructor(f) { this.f = f; }
        observe({type}) { callbacks[type] = entries => this.f({getEntries:() => entries}); }
        disconnect() { disconnected++; }
      }
      class MutationObserver {
        constructor(f) { mutate = f; }
        observe() {}
        disconnect() { disconnected++; }
      }
      const innerWidth = 200, innerHeight = 100;
      const target = {nodeType:1, isConnected:true,
        getBoundingClientRect:() => ({x:1,y:2,width:3,height:4})};
      const document = {
        documentElement:{appendChild:layer => layer.isConnected = true},
        createElement:() => ({style:{},setAttribute(){},remove(){removed++;},
          getContext:() => ({clearRect(){},fillRect(){painted++;}})})
      };
      function original(id) { return this.base + id; }
      const hook = globalThis.__REACT_DEVTOOLS_GLOBAL_HOOK__ = {base:7,onCommitFiberRoot:original};
      """)
    let script = DeveloperRenderThrashScript.install(heatmap: true)
    #expect(js.evaluateScript(script)?.toBool() == true)
    #expect(js.evaluateScript(script)?.toBool() == true)
    js.evaluateScript(
      """
      callbacks.longtask([{},{}]);
      callbacks['layout-shift']([{startTime:10,value:0.125},{startTime:80,value:0.125},
        {startTime:100,value:0.9,hadRecentInput:true},{startTime:2000,value:0.1}]);
      callbacks['largest-contentful-paint']([{startTime:1500}]);
      callbacks.event([{interactionId:7,duration:100},{interactionId:7,duration:200},
        {interactionId:14,duration:160},{interactionId:0,duration:900}]);
      mutate(Array(24).fill({target,addedNodes:[],removedNodes:[]}));
      for(let i=0;i<60;i++) frame();
      now = 1000;
      """)
    #expect(js.evaluateScript("hook.onCommitFiberRoot(2,{containerInfo:target})")?.toInt32() == 9)
    let result = try #require(js.evaluateScript(DeveloperRenderThrashScript.sample)?.toDictionary())
    let reading = VitalsReading(try #require(result as? [String: Any]))
    #expect(reading.metrics.fps == 60)
    #expect(reading.metrics.cls == 0.25 && reading.shifts == 3)
    #expect(reading.metrics.inp == 200 && reading.metrics.lcp == 1500)
    #expect(reading.tasks == 2 && reading.mutations == 24 && reading.commits == 1)
    #expect(js.evaluateScript("painted")?.toInt32() == 1)
    js.evaluateScript(DeveloperRenderThrashScript.install(heatmap: false))
    #expect(
      js.evaluateScript("hook.onCommitFiberRoot === original && removed === 1")?.toBool() == true)
    js.evaluateScript(script)
    js.evaluateScript("const other = hook.onCommitFiberRoot = () => false")
    js.evaluateScript(DeveloperRenderThrashScript.dispose)
    #expect(js.evaluateScript("hook.onCommitFiberRoot === other")?.toBool() == true)
    #expect(
      js.evaluateScript("cancelled && disconnected === 5 && !globalThis.__shaarVitalsV1")?.toBool()
        == true)
    #expect(js.exception == nil)
  }
}

@MainActor
private final class VitalsRecorder {
  var malformed = false
  var methods: [String] = []
  var switches: [[String: Bool]] = []
  var additions = 0
  var removed: [String] = []
  var expressions: [String] = []
  var source = ""

  func reply(_ method: String, _ params: [String: Any]) -> [String: Any] {
    methods.append(method)
    if malformed { return [:] }
    switch method {
    case "Page.addScriptToEvaluateOnNewDocument":
      #expect(Set(params.keys) == ["source"])
      source = params["source"] as? String ?? ""
      additions += 1
      return ["identifier": "script-\(additions)"]
    case "Page.removeScriptToEvaluateOnNewDocument":
      removed.append(params["identifier"] as? String ?? "")
    case "Runtime.evaluate":
      let expression = params["expression"] as? String ?? ""
      expressions.append(expression)
      if expression == DeveloperRenderThrashScript.sample {
        let sample: [String: Any] = [
          "timeOrigin": 10, "fps": 60, "lcp": 1700, "cls": 0.15, "inp": 650,
          "tasks": 5, "shifts": 2, "mutations": 16, "commits": 3,
        ]
        return ["result": ["value": sample]]
      }
      return ["result": ["value": true]]
    case "Overlay.enable": #expect(params.isEmpty)
    default: switches.append(params as? [String: Bool] ?? [:])
    }
    return [:]
  }
}

@MainActor
private final class VitalsRuntime: ARCChromiumRuntime {
  let recorder = VitalsRecorder()
  var target: [String] = []

  override func devToolsView(forTabID tabID: String) -> NSView? { nil }
  override func endDeveloperSession(forTabID tabID: String, profileID: String, windowID: String) {}

  override func developerCall(
    _ method: String, params: [AnyHashable: Any], tabID: String, profileID: String,
    windowID: String,
    completion: @escaping @MainActor @Sendable ([String: Any]?, (any Error)?) -> Void
  ) {
    target = [tabID, profileID, windowID]
    completion(recorder.reply(method, params as? [String: Any] ?? [:]), nil)
  }
}
