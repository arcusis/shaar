// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import InspectorScripts
import JavaScriptCore
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct InspectorOverlayCoverageTests {
  @Test func overlayGeometryOrderWarningsAndTeardown() throws {
    let context = try #require(JSContext())
    let setup = #"""
      globalThis.window=globalThis;
      const events={},roots=[],innerWidth=300,innerHeight=220,scrollX=0;
      class AbortController {abort(){events.stopped=true;}}
      const requestAnimationFrame=f=>{f();return 0;},cancelAnimationFrame=()=>{},CSS={escape:value=>value};
      window.addEventListener=(name,f)=>events[name]=f;
      const getComputedStyle=el=>({visibility:'visible',overflowX:'visible',transform:'none',
        opacity:'1',filter:'none',isolation:'auto',position:'static',...el.style});
      const element=(id,tabIndex,x,y,w,h)=>({
        id,tabIndex,localName:'button',isConnected:true,style:{},classList:[],
        r:{x,y,w,h},getBoundingClientRect(){return {left:x,width:w};},
        getClientRects:()=>[{}],matches:()=>false,hasAttribute:()=>false,closest:()=>null
      });
      const a=element('save',0,10,20,60,30),b=element('tab',2,110,90,40,40),
        c=element('wide',-1,270,150,45,20),p=element('parent',-1,0,0,300,220);
      p.style.transform='scale(1)';a.parentElement=p;
      const document={documentElement:{clientWidth:300},getElementsByTagName:()=>[a,b,c,p],
        elementFromPoint:()=>b,createElementNS:(ns,tag)=>({tag,style:{},children:[],
        setAttribute(k,v){this[k]=v;},append(n){this.children.push(n);},
        replaceChildren(){this.children=[];},remove(){this.removed=true;}})};
      const api=globalThis.__shaarInspectorV2={element:()=>a,rectFor:el=>el.r,
        read:()=>({selection:{locked:true}}),addOverlay:n=>roots.push(n),onStop:f=>events.stop=f};
      """#
    context.evaluateScript(setup)
    let script = InspectorOverlayScript.install
    #expect(!script.contains("innerHTML"))
    #expect(context.evaluateScript(script)?.toBool() == true)
    func check(_ predicate: String, sourceLocation: SourceLocation = #_sourceLocation) {
      let value = context.evaluateScript(predicate)
      #expect(context.exception == nil, sourceLocation: sourceLocation)
      #expect(value?.toBool() == true, sourceLocation: sourceLocation)
    }
    check("const v=__shaarVisuals; v.set('overflow',true)[0].rows[0].detail==='+15px'")
    check("v.set('focus',true)[1].rows[0].detail==='1 · tabIndex=2'")
    check("v.focusNodes()[1]===a && roots[1].children[0].d==='M130 110 L40 35'")
    check(
      "document.activeElement=b;events.keydown({key:'Tab',defaultPrevented:true});v.report()[1].rows[0].trap"
    )
    check("v.mark([1])[1].rows[1].trap")
    check("v.set('stack',true)[2].rows[0].detail==='transform'")
    check("p.style={opacity:0.4};v.set('stack',true)[2].rows[0].detail==='opacity'")
    check("p.style={isolation:'isolate'};v.set('stack',true)[2].rows[0].detail==='isolation'")
    check("p.style={filter:'blur(1px)'};v.set('stack',true)[2].rows[0].detail==='filter'")
    check("v.set('distance',true)[3].rows.length===0")
    check(
      "events.pointermove({clientX:120,clientY:110,altKey:true});v.report()[3].rows[0].detail==='70px  80px  80px  100px'"
    )
    check("events.keyup({altKey:false});v.report()[3].rows.length===0")
    check("v.set('distance',false).length===3")
    check(
      "events.stop(); events.stopped && roots.every(n=>n.removed) && !globalThis.__shaarVisuals")
  }

  @Test func rangeAccountingHandlesGapsOverlapsAndNonASCII() throws {
    typealias Row = InspectorCoverageRow
    func span(_ start: Int, _ end: Int, _ active: Bool) throws -> Row.Span {
      let data = try JSONSerialization.data(withJSONObject: [
        "startOffset": start, "endOffset": end, "used": active,
      ])
      return try JSONDecoder().decode(Row.Span.self, from: data)
    }
    let css = try [span(0, 3, true), span(1, 5, true), span(4, 6, false)]
    let row = try #require(Row(id: "sheet", name: "a", spans: css, text: "abאcd!", css: true))
    #expect(row.total == 7 && row.unused == 1 && row.percent == 14)
    #expect(Row(id: "", name: "", spans: css, text: nil, css: true) == nil)
    #expect(Row(id: "", name: "", spans: css, text: "ab", css: true) == nil)
    #expect(Row(id: "", name: "", spans: css, text: nil, css: false) == nil)
    let nested = try [span(0, 10, true), span(1, 7, false), span(2, 4, true), span(8, 10, false)]
    let js = try #require(Row(id: "", name: "", spans: nested, text: nil, css: false))
    #expect(js.estimated && js.unused == 6 && js.percent == 60)
    #expect(throws: (any Error).self) { try span(-1, 3, true) }
    #expect(throws: (any Error).self) { try span(2, 2, false) }
  }

  @Test func rejectsUntrustedSnapshotsAndListenerLocations() throws {
    #expect(throws: (any Error).self) { try InspectorOverlayModel.decode("bad") }
    let layer: [String: Any] = ["kind": "focus", "limited": true, "rows": []]
    #expect(throws: (any Error).self) { try InspectorOverlayModel.decode([layer, layer]) }
    #expect(throws: (any Error).self) {
      try InspectorOverlayModel.decode(Array(repeating: layer, count: 5))
    }
    #expect(
      InspectorOverlayModel.warning(["properties": [["name": "hidden", "value": ["value": true]]]]))
    typealias Listener = InspectorEventListenersModel.Listener
    #expect(Listener(index: 0, payload: [:]) == nil)
    var payload: [String: Any] = [
      "type": "click", "lineNumber": 0, "columnNumber": 9, "scriptId": "7",
    ]
    let item = try #require(Listener(index: 1, payload: payload))
    #expect(item.source([:]).label == "JS #7:1:10")
    #expect(
      item.source(["7": "file:///tmp/demo.js"]).local
        == .init(path: "/tmp/demo.js", line: 1, column: 10))
    #expect(
      item.source(["7": "http://localhost/@fs/dir/a%20b.js?t=42"]).local?.path == "/dir/a b.js")
    let remote = item.source(["7": "https://example.test/a.js?query=1"])
    #expect(remote.local == nil && !remote.label.contains("query"))
    payload["columnNumber"] = Int.max
    #expect(Listener(index: 2, payload: payload) == nil)
  }

  @Test func regularBridgeUsesThreeDistinctCapabilities() async throws {
    let runtime = VisualRuntime()
    let store = BrowserStore(session: .fresh())
    store.perform(.open(try #require(URL(string: "https://example.test/page"))))
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "visual", store: store)
    let inspector = InspectorModel(
      target: .init(
        tabID: tab.id, profileID: try #require(store.session.profileID(forTabID: tab.id)),
        url: tab.url), engine: engine)
    inspector.open()
    inspector.endPoll()
    defer {
      inspector.close()
      engine.suspensionTask?.cancel()
    }
    defer { withExtendedLifetime(store) {} }
    try inspector.receive(InspectorPanelTests.fixtureSelection())
    let tools = inspector.details.overlays
    await tools.toggle(.focus)
    #expect(tools.enabled(.focus))
    #expect(tools.failure == nil)
    #expect(runtime.automation == ["Accessibility.enable", "Accessibility.getFullAXTree"])
    #expect(runtime.marked)
    await tools.refresh()
    await tools.toggle(.focus)
    #expect(!tools.enabled(.focus))
    let coverage = inspector.details.coverage
    await coverage.toggle()
    #expect(coverage.recording)
    await coverage.toggle()
    #expect(!coverage.recording && coverage.failure == nil)
    #expect(
      runtime.developer == [
        "Profiler.enable", "Profiler.startPreciseCoverage", "Profiler.takePreciseCoverage",
        "Profiler.stopPreciseCoverage",
      ])
    #expect(
      runtime.inspected.filter { $0.hasPrefix("CSS.") } == [
        "CSS.enable", "CSS.startRuleUsageTracking", "CSS.stopRuleUsageTracking",
        "CSS.getStyleSheetText",
      ])
    #expect(coverage.rows?.count == 2)
    #expect(coverage.rows?.first(where: { $0.id == "css-1" })?.percent == 50)
    #expect(coverage.rows?.first(where: { $0.id == "js-7" })?.unused == 2)
    #expect(coverage.scriptURLs["7"] == "file:///project/demo.js")
    await tools.toggle(.coverage)
    #expect(tools.panel == .coverage)
    try await render(InspectorCoverageView(model: coverage, isPrivate: false))
    try await render(InspectorOverlaysPopover(inspector: inspector, model: tools, dismiss: {}))
    await coverage.toggle()
    inspector.documentChanged(url: tab.url, committed: true)
    #expect(await eventually { !coverage.busy })
    #expect(coverage.rows == nil && !coverage.recording && tools.panel == nil)
    #expect(runtime.developer.last == "Profiler.stopPreciseCoverage")
  }

  private func render(_ view: some View) async throws {
    let data = try await InspectorPanelTests.render(
      view.environment(\.layoutDirection, .rightToLeft), scheme: .dark)
    #expect(!data.isEmpty)
  }

  @Test func privateInspectorUsesPartialTreeAndReleasesGroupsOnErrors() async throws {
    let tab = UUID()
    let store = BrowserStore(
      privateSession: try .privateWindow(sourceProfileID: UUID(), firstTabID: tab))
    let runtime = VisualRuntime()
    let session = PrivatePageSession(
      runtime: runtime, contextID: "private", windowID: "visual", firstTabID: tab, store: store)
    session.tabChanged(
      tab, url: "https://example.test", title: "Fixture", loading: false, back: false,
      forward: false)
    let inspector = InspectorModel(
      target: try #require(session.inspectorTarget), privateSession: session)
    inspector.open()
    inspector.endPoll()
    defer { inspector.close() }
    let tools = inspector.details.overlays
    await tools.toggle(.distance)
    #expect(!tools.enabled(.distance))
    try inspector.receive(InspectorPanelTests.fixtureSelection())
    await tools.toggle(.focus)
    #expect(runtime.inspected.contains("Accessibility.getPartialAXTree"))
    #expect(runtime.marked)
    await tools.toggle(.listeners)
    let listeners = inspector.details.listeners
    await listeners.load()
    let listener = try #require(listeners.rows.first)
    #expect(listener.capture && listener.passive && listener.once)
    #expect(runtime.inspected.contains("DOMDebugger.getEventListeners"))
    try await render(InspectorEventListenersView(inspector: inspector, model: listeners))
    try await render(InspectorOverlayControls(inspector: inspector, model: tools))
    inspector.sourceActions.chooseWorkspaceFolder = { _ in nil }
    inspector.sourceActions.openEditor = { _, _ in
      Issue.record("An unconfirmed path reached the editor")
      return false
    }
    listeners.open(.init(path: "/missing/demo.js", line: 1, column: 1))
    runtime.fail = "DOMDebugger.getEventListeners"
    await listeners.load()
    #expect(listeners.failure != nil && listeners.rows.isEmpty)
    #expect(await eventually { runtime.groups == runtime.released })
    #expect(runtime.groups.count >= 3)
    let coverage = inspector.details.coverage
    await coverage.toggle()
    try await render(InspectorCoverageView(model: coverage, isPrivate: true))
    await coverage.toggle()
    #expect(coverage.rows?.first?.percent == 50)
    #expect(runtime.automation.isEmpty && runtime.developer.isEmpty)
    runtime.fail = "Runtime.evaluate"
    await tools.toggle(.overflow)
    #expect(tools.failure != nil)
  }

  @Test func missingSheetTextDoesNotTurnIntoZeroUnusedBytes() async throws {
    let target = SiteControlTarget(
      tabID: UUID(), profileID: UUID(), url: URL(string: "https://example.test")!)
    let inspector = InspectorModel(target: target, engine: nil)
    inspector.open()
    inspector.endPoll()
    defer { inspector.close() }
    let call: InspectorCoverageModel.Call = { method, _ in
      switch method {
      case "Profiler.takePreciseCoverage":
        let blocks = [["startOffset": 1, "endOffset": 3, "count": 1]]
        return ["result": [["scriptId": "8", "url": "", "functions": [["ranges": blocks]]]]]
      case "CSS.stopRuleUsageTracking":
        return [
          "ruleUsage": [["styleSheetId": "x", "startOffset": 0, "endOffset": 3, "used": true]]
        ]
      case "CSS.getStyleSheetText":
        throw InspectorFailure.targetUnavailable
      default: return [:]
      }
    }
    let model = InspectorCoverageModel(inspector: inspector, inspect: call, develop: call)
    await model.toggle()
    await model.toggle()
    #expect(model.rows?.count == 1)
    #expect(model.rows?.first?.estimated == true)
    #expect(model.failure != nil)
    try await render(InspectorCoverageView(model: model, isPrivate: false))
    await inspector.details.overlays.toggle(.focus)
    #expect(inspector.details.overlays.failure != nil)
    try await render(
      InspectorOverlaysPopover(inspector: inspector, model: inspector.details.overlays, dismiss: {})
    )
  }

  @Test func profilerStartFailureUnwindsTrackingAndAllowsRetry() async throws {
    let target = SiteControlTarget(
      tabID: UUID(), profileID: UUID(), url: URL(string: "https://example.test")!)
    let inspector = InspectorModel(target: target, engine: nil)
    inspector.open()
    defer { inspector.close() }
    var calls: [String] = []
    var failing = true
    let call: InspectorCoverageModel.Call = { method, _ in
      calls.append(method)
      if failing && method == "Profiler.startPreciseCoverage" {
        failing = false
        throw CancellationError()
      }
      return [:]
    }
    let model = InspectorCoverageModel(inspector: inspector, inspect: call, develop: call)
    await model.toggle()
    #expect(!model.recording && !model.busy && model.failure != nil)
    #expect(calls.suffix(2) == ["Profiler.stopPreciseCoverage", "CSS.stopRuleUsageTracking"])
    await model.toggle()
    #expect(model.recording && model.failure == nil)
    await model.toggle()
    #expect(model.failure != nil && model.rows == nil)
  }
}

@MainActor
private final class VisualRuntime: ARCChromiumRuntime {
  typealias Reply = @MainActor @Sendable ([String: Any]?, (any Error)?) -> Void
  var inspected: [String] = []
  var automation: [String] = []
  var developer: [String] = []
  var groups = Set<String>()
  var released = Set<String>()
  var marked = false
  var fail: String?
  private let page = NSView()
  private var focus = false
  override func windowID(forTabID tabID: String) -> String? { "visual" }
  override func view(forPrivateTabID tabID: String, windowID: String, contextID: String) -> NSView?
  { page }
  override func endInspector(forTabID tabID: String) {}
  override func beginDeveloperSession(forTabID tabID: String, profileID: String, windowID: String)
    -> Bool
  { true }
  override func endDeveloperSession(forTabID tabID: String, profileID: String, windowID: String) {}

  override func automationCall(
    _ method: String, params: [AnyHashable: Any], tabID: String, profileID: String,
    windowID: String, completion: @escaping Reply
  ) {
    automation.append(method)
    completion(["nodes": [["backendDOMNodeId": 9, "ignored": true]]], nil)
  }

  override func developerCall(
    _ method: String, params: [AnyHashable: Any], tabID: String, profileID: String,
    windowID: String, completion: @escaping Reply
  ) {
    if method.hasPrefix("Profiler.") { developer.append(method) }
    let ranges = [
      ["startOffset": 0, "endOffset": 6, "count": 1],
      ["startOffset": 2, "endOffset": 4, "count": 0],
    ]
    let script: [String: Any] = [
      "scriptId": "7", "url": "file:///project/demo.js", "functions": [["ranges": ranges]],
    ]
    completion(["result": [script]], nil)
  }

  override func privateInspectorCall(
    _ method: String, params: [AnyHashable: Any], tabID: String, windowID: String,
    contextID: String, completion: @escaping Reply
  ) {
    respond(method, params, completion)
  }

  override func inspectorCall(
    _ method: String, params: [AnyHashable: Any], tabID: String, profileID: String,
    windowID: String, completion: @escaping Reply
  ) {
    respond(method, params, completion)
  }

  private func respond(_ method: String, _ params: [AnyHashable: Any], _ reply: Reply) {
    inspected.append(method)
    if method == fail {
      reply(nil, InspectorFailure.targetUnavailable)
      return
    }
    let value: [String: Any]
    switch method {
    case "Runtime.evaluate":
      let expression = params["expression"] as? String ?? ""
      if let group = params["objectGroup"] as? String {
        groups.insert(group)
        value = ["result": ["objectId": "object"]]
      } else if expression == InspectorOverlayScript.install {
        value = ["result": ["value": true]]
      } else {
        if expression.contains(".set('focus',") { focus = expression.contains(",true)") }
        if expression.contains(".mark([0])") { marked = true }
        let row: [String: Any] = ["selector": "button", "detail": "1", "trap": true]
        let layer: [String: Any] = ["kind": "focus", "limited": true, "rows": [row]]
        value = ["result": ["value": focus ? [layer] : []]]
      }
    case "Runtime.releaseObjectGroup":
      released.insert(params["objectGroup"] as? String ?? "")
      value = [:]
    case "Runtime.getProperties":
      value = ["result": [["name": "0", "value": ["objectId": "candidate"]], ["name": "length"]]]
    case "DOM.describeNode": value = ["node": ["backendNodeId": 9]]
    case "Accessibility.getPartialAXTree": value = ["nodes": [["ignored": true]]]
    case "DOMDebugger.getEventListeners":
      #expect(params["objectId"] as? String == "object")
      value = [
        "listeners": [
          [
            "type": "click", "lineNumber": 9, "columnNumber": 3, "scriptId": "7",
            "passive": true, "once": true, "useCapture": true,
          ]
        ]
      ]
    case "CSS.stopRuleUsageTracking":
      value = [
        "ruleUsage": [["styleSheetId": "1", "startOffset": 0, "endOffset": 2, "used": true]]
      ]
    case "CSS.getStyleSheetText": value = ["text": "abcd"]
    case "Page.getResourceTree":
      value = [
        "frameTree": [
          "frame": ["id": "frame"],
          "resources": [["type": "Script", "url": "file:///project/demo.js"]],
        ]
      ]
    case "Page.getResourceContent": value = ["content": "abcdef", "base64Encoded": false]
    default: value = [:]
    }
    reply(value, nil)
  }
}
