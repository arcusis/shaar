// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridge
import Foundation
import InspectorScripts
import JavaScriptCore
import SwiftUI
import Testing

@testable import ArcusisBrowser

private let pageOrigin = "https://app.example"

@Suite struct LocalhostMockTests {
  @Test func matchingAndValidation() throws {
    let url = try #require(URL(string: "https://api.example/v1/foo?q=a+b"))
    var rule = LocalhostMockRule(urlPattern: "https://api.example/*?q=a+b", originScope: pageOrigin)
    #expect(rule.matches(url: url, method: "POST", origin: pageOrigin))
    #expect(!rule.matches(url: url, method: "POST", origin: "https://other.example"))
    rule.urlPattern = "https://api.example/v1"
    #expect(!rule.matches(url: url, method: "GET", origin: pageOrigin))
    rule.pattern = .regex
    rule.urlPattern = #"/v\d+/foo\?"#
    rule.method = .post
    #expect(rule.matches(url: url, method: "post", origin: pageOrigin))
    #expect(!rule.matches(url: url, method: "GET", origin: pageOrigin))
    rule.enabled = false
    #expect(!rule.matches(url: url, method: "POST", origin: pageOrigin))
    rule.urlPattern = "["
    #expect(!rule.valid)
    rule.urlPattern = ".*"
    rule.statusCode = 600
    #expect(!rule.valid)
    rule.statusCode = 200
    rule.latencyMs = -1
    #expect(!rule.valid)
    rule.latencyMs = 0
    rule.headers = ["x-test": "bad\nfield"]
    #expect(!rule.valid)
    rule.headers = ["bad name": "test"]
    #expect(!rule.valid)
  }

  @Test func storageIsolationAndPermissions() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let profile = UUID()
    let store = LocalhostMockStore(profileID: profile, isPrivate: false, root: root)
    let ephemeral = LocalhostMockStore(profileID: profile, isPrivate: true, root: root)
    var rule = LocalhostMockRule(originScope: pageOrigin)
    try ephemeral.save([rule], origin: pageOrigin)
    #expect(try ephemeral.load(origin: pageOrigin) == [rule])
    #expect(!FileManager.default.fileExists(atPath: root.path))
    #expect(try store.load(origin: pageOrigin).isEmpty)
    try store.save([rule], origin: pageOrigin)
    rule.statusCode = 401
    try store.save([rule], origin: pageOrigin)
    let directory = root.appending(path: "Profiles/\(profile.uuidString)/DevMocks")
    let files = try FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: nil)
    #expect(files.count == 1)
    let file = try #require(files.first)
    #expect(file.pathExtension == "json")
    #expect(file.deletingPathExtension().lastPathComponent.count == 64)
    let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
    #expect(attributes[.posixPermissions] as? Int == 0o600)
    #expect(try store.load(origin: pageOrigin) == [rule])
    #expect(try ephemeral.load(origin: pageOrigin).first?.statusCode == 200)
    #expect(try store.load(origin: "https://other.example").isEmpty)
    let other = LocalhostMockStore(profileID: UUID(), isPrivate: false, root: root)
    #expect(try other.load(origin: pageOrigin).isEmpty)
    #expect(throws: (any Error).self) { try store.save([rule, rule], origin: pageOrigin) }
    #expect(throws: (any Error).self) { try store.save([rule], origin: "https://other.example") }
    rule.bodyJSON = String(repeating: "a", count: LocalhostMockStore.maximumBytes)
    #expect(throws: (any Error).self) { try store.save([rule], origin: pageOrigin) }
    #expect(try store.load(origin: pageOrigin).first?.statusCode == 401)
    try Data("broken".utf8).write(to: file)
    #expect(throws: (any Error).self) { try store.load(origin: pageOrigin) }
  }

  @Test @MainActor func xhrAndFetchFaults() throws {
    for fault in LocalhostMockRule.Fault.allCases {
      let context = try scriptContext()
      let owner = UUID()
      var rule = LocalhostMockRule(
        urlPattern: "https://api.example/*", method: .post,
        statusCode: 500, latencyMs: 100, jitterMs: 5, fault: fault, originScope: pageOrigin)
      rule.bodyJSON = #"{"value":"'); globalThis.injected=true; //"}"#
      let source = try LocalhostMockScript.install(origin: pageOrigin, rules: [rule], owner: owner)
      #expect(context.evaluateScript(source)?.toBool() == true)
      #expect(context.evaluateScript(source)?.toBool() == true)
      context.evaluateScript(
        """
        const xhr = new XMLHttpRequest();
        xhr.open('POST','https://api.example/1');
        xhr.send();
        fetch('https://api.example/1',{method:'POST'}).then(
          r=>globalThis.result=r.body, e=>globalThis.result=e.name);
        fetch('https://api.example/1');
        """)
      #expect(context.exception == nil)
      let success = fault == .none || fault == .truncatedBody
      let body =
        fault == .none ? rule.bodyJSON : String(rule.bodyJSON.prefix(rule.bodyJSON.count / 2))
      #expect(context.evaluateScript("xhr.status")?.toInt32() == (success ? 500 : 0))
      #expect(context.evaluateScript("xhr.responseText")?.toString() == (success ? body : ""))
      let event = success ? "load" : (fault == .timeout ? "timeout" : "error")
      #expect(context.evaluateScript("xhr.events.includes('\(event)')")?.toBool() == true)
      let result = success ? body : (fault == .timeout ? "TimeoutError" : "TypeError")
      #expect(context.evaluateScript("globalThis.result")?.toString() == result)
      #expect(context.evaluateScript("delayMs >= 100 && delayMs <= 105")?.toBool() == true)
      #expect(context.evaluateScript("!globalThis.injected && forwarded === 1")?.toBool() == true)
      let api = "globalThis['__shaarAPI_\(owner.uuidString)'].mockAPI"
      #expect(context.evaluateScript("\(api).read()")?.toInt32() == 2)
      #expect(context.evaluateScript("\(api).read()")?.toInt32() == 0)
      #expect(context.evaluateScript("\(api).dispose(); fetch === original")?.toBool() == true)
      context.evaluateScript("location.origin = 'https://other.example'")
      #expect(context.evaluateScript(source)?.toBool() == false)
    }
  }
}

@Suite struct AITokenStreamTests {
  @Test func openAIUsageAndTiming() {
    var parser = AITokenStreamParser()
    parser.ingest(": heartbeat", elapsedMs: 10)
    parser.ingest(#"data: {"choices":[{"delta":{"role":"assistant"}}]}"#, elapsedMs: 20)
    #expect(parser.ttftMs == nil)
    parser.ingest(#"data: {"choices":[{"delta":{"content":"**Hi"}}]}"#, elapsedMs: 100)
    #expect(parser.tokensPerSecond == nil)
    parser.ingest(#"data: {"choices":[{"delta":{"content":"**"}}]}"#, elapsedMs: 600)
    #expect(parser.tokensPerSecond == 2)
    parser.ingest(#"data: {"choices":[],"usage":{"completion_tokens":6}}"#, elapsedMs: 1100)
    parser.ingest("data: [DONE]", elapsedMs: 1100)
    #expect(parser.provider == .openAI)
    #expect(parser.elapsedMs == 1100)
    #expect(parser.ttftMs == 100)
    #expect(parser.preview == "**Hi**")
    #expect(parser.tokensPerSecond == 5)
    #expect(parser.chunkCount == 4)
    parser.ingest("bad", elapsedMs: .nan)
    parser.ingest("{}", elapsedMs: 0)
    #expect(parser.elapsedMs == 1100)
  }

  @Test func anthropicAndGemini() {
    var parser = AITokenStreamParser()
    parser.ingest(
      "event: content_block_delta\r\ndata: {\"type\":\"content_block_delta\",\r\ndata: \"delta\":{\"text\":\"שלום\"}}",
      elapsedMs: 30)
    parser.ingest(#"{"type":"message_delta","usage":{"output_tokens":3}}"#, elapsedMs: 1030)
    #expect(parser.provider == .anthropic)
    #expect(parser.ttftMs == 30)
    #expect(parser.preview == "שלום")
    #expect(parser.tokensPerSecond == 2)
    parser = AITokenStreamParser()
    parser.ingest(
      #"data: {"candidates":[{"content":{"parts":[{"text":"a"},{"thought":true,"text":"skip"},{"text":"b"}]}}]}"#,
      elapsedMs: 80)
    parser.ingest(#"{"usageMetadata":{"candidatesTokenCount":5}}"#, elapsedMs: 580)
    #expect(parser.provider == .gemini)
    #expect(parser.preview == "ab")
    #expect(parser.tokensPerSecond == 8)
    #expect(parser.chunkCount == 2)
  }

  @Test func responsesAndBoundedUnicodePreview() {
    var parser = AITokenStreamParser()
    let text = "a" + String(repeating: "😊", count: 70000)
    parser.ingest(#"{"type":"response.output_text.delta","delta":"\#(text)"}"#, elapsedMs: 1)
    #expect(parser.previewTruncated)
    #expect(parser.preview.utf8.count <= AITokenStreamParser.previewLimit)
    #expect(parser.preview.last == "😊")
    parser.ingest(
      #"{"type":"response.completed","response":{"usage":{"output_tokens":7}}}"#, elapsedMs: 1001)
    #expect(parser.tokensPerSecond == 6)
  }
}

@MainActor private func scriptContext() throws -> JSContext {
  let context = try #require(JSContext())
  context.evaluateScript(
    """
    var top = globalThis, location = {origin:'https://app.example'}, document = {baseURI:location.origin};
    var performance = {now:()=>10}, delayMs, forwarded = 0;
    var original = globalThis.fetch = () => { forwarded++; return Promise.resolve({}); };
    function setTimeout(fn,delay) { delayMs=delay; fn(); }
    function clearTimeout() {}
    class Request {}
    class Response { constructor(body,options) { this.body=body; this.status=options.status; } }
    class URL { constructor(url) { this.href=url; } }
    class Headers { constructor(fields) {Object.assign(this,fields)} }
    class DOMException { constructor(_,name) {this.name=name} }
    class ProgressEvent { constructor(type) {this.type=type} }
    class XMLHttpRequest {
      constructor(){this.events=[]}
      open(){} send(){} abort(){}
      dispatchEvent(e) {this.events.push(e.type)}
    }
    class TextEncoder { encode(s){ return {length:s.length}; } }
    class TextDecoder { decode(s){ return s || ''; } }
    globalThis.EventSource = class {
      constructor(url){this.url=url;this.events={}}
      addEventListener(type,fn) { (this.events[type] ??= []).push(fn); }
      removeEventListener(type,fn){ this.events[type]=this.events[type].filter(f=>f!==fn); }
      emit(type,data){for(const fn of this.events[type])fn({data});}
    };
    globalThis.WebSocket = class extends EventSource {send(data){this.last=data}};
    """)
  return context
}

@Suite @MainActor struct InspectorStreamTests {
  @Test func ringBounds() {
    let stream = InspectorStream(id: 1, kind: "SSE", url: pageOrigin)
    for i in 0..<505 { stream.append(String(i), ms: Double(i)) }
    #expect(stream.frames.count == 500)
    #expect(stream.frames.first?.raw == "5")
    #expect(stream.discarded == 5)
    let large = String(repeating: "א", count: 1024 * 1024)
    stream.append(large, ms: 600, sent: true)
    #expect(stream.bytes == 2 * 1024 * 1024)
    #expect(stream.frames.count == 1)
    #expect(stream.parser.elapsedMs == 504)
    stream.append(large + "x", ms: 601)
    #expect(stream.discarded == 506)
    stream.append("ok", ms: 602)
    #expect(stream.bytes == 2)
    #expect(stream.frames.count == 1)
  }

  @Test func hooksAndIndependentDisposal() throws {
    let context = try scriptContext()
    let owner = UUID()
    let script = InspectorStreamScript.install(origin: pageOrigin, owner: owner)
    let hub = "globalThis['__shaarAPI_\(owner.uuidString)']"
    #expect(context.evaluateScript(script)?.toBool() == true)
    let mock = try LocalhostMockScript.install(origin: pageOrigin, rules: [], owner: owner)
    #expect(context.evaluateScript(mock)?.toBool() == true)
    context.evaluateScript(
      """
      const ws = new WebSocket('wss://app.example');
      ws.send('out');
      ws.emit('message','in');
      const es = new EventSource('https://app.example/sse');
      es.addEventListener('delta',()=>{});
      es.emit('delta','named');
      \(hub).mockAPI.dispose();
      """)
    #expect(context.exception == nil)
    #expect(context.evaluateScript("fetch !== original && ws.last === 'out'")?.toBool() == true)
    #expect(
      context.evaluateScript("\(hub).streamAPI.read().map(x=>x.raw).join(',')")?.toString()
        == "out,in,named")
    context.evaluateScript(
      #"""
      function chunks(type,values) {
        const reader = {read:async()=>values.length ? {value:values.shift()} : {done:true},releaseLock(){}};
        return \#(hub).stream({url:'test',headers:{get:()=>type},body:{getReader:()=>reader},clone(){return this}},0);
      }
      chunks('text/event-stream; charset=UTF-8',['data: a\r','\n\r\n','data: b\n\n']);
      chunks('application/x-ndjson',['one\nt','wo']);
      """#)
    #expect(
      context.evaluateScript("\(hub).streamAPI.read().map(x=>x.raw).join(',')")?.toString()
        == "data: a,data: b,one,two")
    context.evaluateScript("for(let i=0;i<525;i++) ws.emit('message',String(i))")
    // A poll shares its byte budget across streams. Drain all batches before checking eviction.
    context.evaluateScript(
      """
      const retained = [];
      for (let batch; (batch = \(hub).streamAPI.read()).length; ) retained.push(...batch);
      """)
    #expect(context.evaluateScript("retained.length")?.toInt32() == 500)
    #expect(context.evaluateScript("retained[0].raw")?.toString() == "25")
    #expect(context.evaluateScript("retained[499].raw")?.toString() == "524")
    #expect(
      context.evaluateScript("\(hub).streamAPI.dispose(); fetch === original")?.toBool() == true)
  }

  @Test func closeDuringRegistrationRemovesOnlyOwnedIdentifier() async {
    var removed = [String]()
    var expressions = [String]()
    @MainActor final class Owner {
      weak var registration: InspectorScriptRegistration?
    }
    let owner = Owner()
    let registration = InspectorScriptRegistration(owner: UUID(), slot: "stream") {
      method, params in
      switch method {
      case "Page.addScriptToEvaluateOnNewDocument":
        #expect(params.count == 1 && params["source"] as? String == "install")
        owner.registration?.update(nil)
        return ["identifier": "ours"]
      case "Page.removeScriptToEvaluateOnNewDocument":
        removed.append(params["identifier"] as? String ?? "")
      default: expressions.append(params["expression"] as? String ?? "")
      }
      return [:]
    }
    owner.registration = registration
    registration.update("install")
    await registration.waitForStop()
    #expect(removed == ["ours"])
    #expect(expressions.count == 1 && expressions.first?.contains("dispose()") == true)
  }

  @Test func modelLifecycleAndBounds() async throws {
    let store = LocalhostMockStore(profileID: UUID(), isPrivate: true)
    var added = [String]()
    var removed = [String]()
    let model = InspectorStreamModel(origin: pageOrigin, store: store) { method, params in
      if method == "Page.addScriptToEvaluateOnNewDocument" {
        let id =
          (params["source"] as? String)?.contains("XMLHttpRequest") == true ? "mock" : "capture"
        added.append(id)
        return ["identifier": id]
      }
      if let id = params["identifier"] as? String { removed.append(id) }
      let script = params["expression"] as? String ?? ""
      if script.contains("mockAPI?.read") { return ["result": ["value": 3]] }
      return ["result": ["value": true]]
    }
    #expect(model.save([LocalhostMockRule(originScope: pageOrigin)]))
    model.recording = true
    for _ in 0..<100 where model.hits == 0 || added.count < 2 { await Task.yield() }
    #expect(model.hits == 3)
    #expect(Set(added) == ["mock", "capture"])
    model.bypassAll = true
    for _ in 0..<100 where removed.isEmpty { await Task.yield() }
    #expect(removed == ["mock"])
    model.receive(
      (1...15).map { i -> [String: Any] in
        [
          "id": i, "kind": "SSE", "url": pageOrigin, "raw": "data: [DONE]", "ms": 10.0,
          "sent": false,
        ]
      })
    #expect(model.streams.count == 12 && model.streams.first?.id == 4)
    model.documentChanged(origin: "https://other.example")
    #expect(model.rules.isEmpty && model.streams.isEmpty && !model.recording)
    model.documentChanged(origin: pageOrigin)
    #expect(model.rules.count == 1)
    model.stop()
    for _ in 0..<100 where removed.count < 2 { await Task.yield() }
    #expect(removed == ["mock", "capture"])
  }
}

@Suite @MainActor struct InspectorStreamPresentationTests {
  @Test func mockEditorAndLiveStreamFitOffscreen() throws {
    let store = LocalhostMockStore(profileID: UUID(), isPrivate: true)
    var rule = LocalhostMockRule(originScope: pageOrigin)
    rule.bodyJSON = #"{"text":"שלום"}"#
    try store.save([rule], origin: pageOrigin)
    let model = InspectorStreamModel(origin: pageOrigin, store: store) { _, _ in [:] }
    defer { model.stop() }
    model.bypassAll = true
    model.recording = true
    model.receive([
      [
        "id": 1, "kind": "SSE", "url": pageOrigin, "sent": false, "ms": 1.5,
        "raw": #"data: {"choices":[{"delta":{"content":"שלום"}}]}"#,
      ]
    ])
    for direction in [LayoutDirection.leftToRight, .rightToLeft] {
      for view in [
        AnyView(InspectorAPIView(model: model)),
        AnyView(InspectorMocksView(model: model, editing: rule)),
        AnyView(InspectorStreamView(model: model)),
      ] {
        let host = NSHostingView(
          rootView: view.environment(\.layoutDirection, direction).frame(width: 320, height: 700))
        host.frame = NSRect(x: 0, y: 0, width: 320, height: 700)
        host.layoutSubtreeIfNeeded()
        #expect(host.window == nil)
        #expect(host.fittingSize.width <= 320)
      }
    }
    #expect(model.streams.first?.parser.preview == "שלום")
  }

  @Test func privateInspectorRoutesScopedRegistrationAndRemoval() async throws {
    let tab = UUID()
    let profile = UUID()
    let store = BrowserStore(
      privateSession: try .privateWindow(sourceProfileID: profile, firstTabID: tab))
    let runtime = StreamTestRuntime()
    let session = PrivatePageSession(
      runtime: runtime, contextID: "p", windowID: "w", firstTabID: tab, store: store)
    let target = SiteControlTarget(
      tabID: tab, profileID: profile, url: try #require(URL(string: pageOrigin)))
    let model = InspectorStreamModel(
      target: target, connection: InspectorConnection(session: session))
    #expect(model.save([LocalhostMockRule(originScope: pageOrigin)]))
    for _ in 0..<100 where runtime.expressions.isEmpty { await Task.yield() }
    #expect(runtime.expressions.contains(where: { $0.contains("XMLHttpRequest") }))
    model.stop()
    for _ in 0..<100 where !runtime.removed { await Task.yield() }
    #expect(runtime.removed)
  }
}

private final class StreamTestRuntime: ARCChromiumRuntime {
  var expressions: [String] = []
  var removed = false

  @MainActor override func privateDeveloperCall(
    _ method: String, params: [AnyHashable: Any], tabID: String, windowID: String,
    contextID: String,
    completion: @escaping @MainActor @Sendable ([String: Any]?, Error?) -> Void
  ) {
    #expect(contextID == "p" && windowID == "w")
    if let expression = params["expression"] as? String { expressions.append(expression) }
    if params["identifier"] as? String == "private-hook" { removed = true }
    if method == "Page.addScriptToEvaluateOnNewDocument" {
      #expect(params["worldName"] == nil)
      completion(["identifier": "private-hook"], nil)
    } else if (params["expression"] as? String)?.contains("read()") == true {
      completion([:], nil)
    } else {
      completion(["result": ["value": true]], nil)
    }
  }
}
