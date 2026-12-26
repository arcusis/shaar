// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import Foundation
import JavaScriptCore
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct LocalhostConsoleNetworkTests {
  private func event(_ kind: Int, _ details: [String: Any]) throws -> TabPanelEvent {
    let payload = try JSONSerialization.data(withJSONObject: [
      "eventID": kind, "leaseID": 17, "data": details,
    ])
    return try JSONDecoder().decode(TabPanelEvent.self, from: payload)
  }

  @Test func stormsKeepLatestStackAndBoundDistinctIncidents() throws {
    let state = LocalhostErrorPillState()
    let top = ["function": "load", "source": "http://localhost:5173/src/app.ts:7"]
    let other = ["function": "retry", "source": "http://localhost:5173/src/app.ts:8"]
    state.receive(try event(1, ["level": "log", "text": "ignore"]))
    state.receive(try event(2, ["text": "failed", "stack": [top]]))
    state.receive(try event(1, ["level": "warning", "text": "failed", "stack": [other]]))
    for _ in 0..<100 {
      state.receive(try event(2, ["text": "failed", "stack": [top, other]]))
    }
    #expect(state.count == 102)
    #expect(state.incidents.count == 2)
    #expect(state.incidents.first?.kind == .warning)
    #expect(state.incidents.last?.occurrences == 101)
    #expect(state.incidents.last?.stack.count == 2)
    for index in 0...30 {
      state.receive(try event(1, ["level": "error", "text": "error \(index)"]))
    }
    #expect(state.incidents.count == 30)
    #expect(state.incidents.first?.message == "error 1")
    #expect(state.incidents.last?.message == "error 30")
    state.dismiss()
    #expect(state.incidents.isEmpty && state.count == 0)
  }

  @Test func localFailuresRetainMetadataAndOmitQueryValues() throws {
    let state = LocalhostErrorPillState()
    for id in ["1", "2", "3"] {
      state.receive(
        try event(
          4,
          [
            "method": "GET", "url": "http://localhost/api?token=private", "requestID": id,
          ]))
      if id != "3" { state.receive(try event(5, ["status": 503, "requestID": id])) }
      state.receive(try event(7, ["requestID": id, "text": "net::ERR_FAILED"]))
    }
    #expect(state.count == 3)
    let server = try #require(state.incidents.first)
    #expect(server.occurrences == 2)
    #expect(server.method == "GET" && server.status == 503)
    #expect(server.url == "http://localhost/api" && server.requestID == "2")
    #expect(!server.details.contains("private"))
    #expect(state.incidents.last?.message.contains("ERR_FAILED") == true)
  }

  @Test func stackPathsRequireARealFileInsideTheConfirmedProject() throws {
    let settings = try TemporaryDefaults()
    defer { settings.remove() }
    let manager = FileManager.default
    let base = manager.temporaryDirectory.appending(path: UUID().uuidString)
      .resolvingSymlinksInPath()
    let project = base.appending(path: "project")
    let src = project.appending(path: "src")
    try manager.createDirectory(at: src, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: base) }
    let file = src.appending(path: "App View.tsx")
    try Data().write(to: file)
    let outside = base.appending(path: "outside.ts")
    try Data().write(to: outside)
    try manager.createSymbolicLink(
      at: src.appending(path: "escape.ts"), withDestinationURL: outside)
    try manager.createSymbolicLink(at: project.appending(path: "link"), withDestinationURL: base)
    var roots = InspectorWorkspaceRoots(defaults: settings.defaults)
    let target = InspectorSourceLocation(
      path: file.resolvingSymlinksInPath().path, line: 18, column: 4)
    #expect(InspectorSourceLocation.resolveStackSource(file.absoluteString, roots: roots) == nil)
    let confirmed = roots.confirm(project, containing: target)
    try #require(confirmed)
    for source in [
      file.absoluteString, file.path, "/@fs/" + file.path,
      "http://localhost:5173/@fs" + file.path + "?t=123",
      "http://localhost:3000/src/App%20View.tsx?v=1",
      "webpack-internal:///(app-pages-browser)/./src/App%20View.tsx",
      "webpack-internal:///./src/App%20View.tsx",
      "turbopack:///[project]/src/App%20View.tsx",
      "turbopack://[project]/src/App%20View.tsx",
    ] {
      let result = InspectorSourceLocation.resolveStackSource(source + ":18:4", roots: roots)
      #expect(result == target, "\(source)")
    }
    for source in [
      outside.absoluteString, "http://localhost/src/escape.ts:1",
      "webpack-internal:///./link/outside.ts", "turbopack:///[project]/%2e%2e/outside.ts",
      "https://localhost.example/src/App%20View.tsx", "http://localhost/src/missing.ts",
      "http://localhost/src", "file://remote/src/App.ts", "javascript:alert(1)",
    ] {
      #expect(InspectorSourceLocation.resolveStackSource(source, roots: roots) == nil, "\(source)")
    }
    #expect(target.editorURL(.xcode)?.isFileURL == true)
  }

  @Test func requestFormatsAreQuotedAndNeverExportCredentials() throws {
    var row = InspectorPageToolsModel.RequestRow(
      id: 1, url: "http://localhost/api/O'Brien",
      method: "GET", status: 200, duration: 500, kind: "",
      headers: [
        ["name": "Content-Type", "value": "text/plain; note='test'"],
        ["name": "AUTHORIZATION", "value": "secret"], ["name": "Cookie", "value": "secret"],
        ["name": "X-Custom-Token", "value": "secret"], ["name": "X-API-Key", "value": "secret"],
      ])
    let curl = InspectorNetworkFormatter.curl(row)
    #expect(curl.contains("O'\\''Brien"))
    #expect(curl.contains("note='\\''test'\\''"))
    #expect(!curl.contains("secret"))
    let fetch = InspectorNetworkFormatter.fetch(row)
    #expect(!fetch.contains("secret"))
    let context = try #require(JSContext())
    context.evaluateScript(
      "function fetch(url, options) { return [url, options.method, options.headers.length] }")
    let args = try #require(context.evaluateScript(fetch))
    #expect(args.atIndex(0)?.toString() == row.url)
    #expect(args.atIndex(1)?.toString() == "GET")
    #expect(args.atIndex(2)?.toInt32() == 1)
    #expect(InspectorNetworkFormatter.isAPIRequest(row))
    #expect(InspectorNetworkFormatter.isSlow(row))
    row.duration = 499.9
    #expect(!InspectorNetworkFormatter.isSlow(row))
    let pretty = InspectorNetworkFormatter.prettyJSON(#"{"key":[1,2]}"#)
    #expect(pretty.contains("\n") && pretty.contains("key"))
    #expect(InspectorNetworkFormatter.prettyJSON("plain") == "plain")
  }

  @Test func sharedLeaseBodyReplayAndConsole() async throws {
    var session = BrowserSession.fresh()
    let url = try #require(URL(string: "https://app.example"))
    let opened = session.open(url)
    let id = try #require(opened)
    let store = BrowserStore(session: session)
    let runtime = PanelLeaseRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime),
      windowID: "test", store: store)
    let target = SiteControlTarget(
      tabID: id,
      profileID: try #require(session.profileID(forTabID: id)), url: url)
    let inspector = InspectorModel(target: target, engine: engine)
    defer {
      inspector.close()
      engine.developerModels[id]?.close()
      engine.suspensionTask?.cancel()
    }
    inspector.openPageTool(.network)
    let tools = try #require(inspector.pageTools)
    #expect(tools.tool == .network && tools.active)
    func request(_ url: String) throws -> InspectorPageToolsModel.RequestRow {
      try tools.receive(event(4, ["requestID": url, "url": url, "method": "GET"]))
      return try #require(tools.requests.last)
    }
    let row = try request("https://app.example/data")
    runtime.body = ["body": Data("שלום".utf8).base64EncodedString(), "base64Encoded": true]
    #expect(try await tools.responseBody(for: row) == "שלום")
    #expect(runtime.bodyRequest?["leaseID"] as? Int == 17)
    #expect(runtime.bodyRequest?["requestID"] as? String == row.requestID)
    let limit = 1_048_576
    runtime.body = ["body": String(repeating: "x", count: limit)]
    #expect(try await tools.responseBody(for: row).utf8.count == limit)
    runtime.body = ["body": String(repeating: "x", count: limit + 1)]
    await #expect(throws: CocoaError.self) { try await tools.responseBody(for: row) }
    runtime.body = [
      "body": Data(repeating: 65, count: limit + 1).base64EncodedString(), "base64Encoded": true,
    ]
    await #expect(throws: CocoaError.self) { try await tools.responseBody(for: row) }
    try await tools.replay(row)
    try await tools.replay(request("http://localhost:8080/api"))
    #expect(runtime.expressions.filter { $0.contains("return fetch(") }.count == 2)
    for address in [
      "https://app.example:444/a", "https://localhost.example/a", "file:///etc/hosts",
      "http://192.168.1.2:3000/api", "https://other.test/api",
    ] {
      let blocked = try request(address)
      await #expect(throws: CancellationError.self) { try await tools.replay(blocked) }
    }
    #expect(runtime.expressions.filter { $0.contains("return fetch(") }.count == 2)
    tools.clearRequests()
    #expect(tools.requests.isEmpty)
    await #expect(throws: CancellationError.self) { try await tools.responseBody(for: row) }

    inspector.openPageTool(.console)
    let warning = try event(
      1,
      [
        "level": "warn", "text": "message",
        "stack": [["source": "file:///app.ts:1", "function": "render"]],
      ])
    tools.receive(warning)
    let first = tools.console.first?.id
    tools.receive(warning)
    #expect(tools.console.first?.id == first && tools.console.first?.occurrences == 2)
    #expect(tools.console.first?.stack.first?.function == "render")
    await tools.evaluateConsole("6 * 7")
    #expect(runtime.expressions.contains("6 * 7"))
    #expect(tools.console.last?.message == "42")
    tools.receive(warning)
    #expect(tools.console.last?.occurrences == 1)
    var report: [String: Any] = [:]
    tools.addRecording(to: &report, includeSensitiveHeaders: false)
    #expect((report["console"] as? [[String: Any]])?.count == 2)
    tools.clearConsole()
    #expect(tools.console.isEmpty)
  }
}

@MainActor
private final class PanelLeaseRuntime: ARCChromiumRuntime {
  var body: [String: Any] = [:]
  var bodyRequest: [String: Any]?
  var expressions: [String] = []

  override func windowID(forTabID tabID: String) -> String? { "test" }

  override func devToolsView(forTabID tabID: String) -> NSView? { nil }

  override func beginDeveloperSession(
    forTabID tabID: String, profileID: String, windowID: String
  ) -> Bool { true }

  override func endDeveloperSession(forTabID tabID: String, profileID: String, windowID: String) {}

  override func beginInspector(forTabID tabID: String, profileID: String, windowID: String) -> Bool
  {
    true
  }

  override func endInspector(forTabID tabID: String) {}

  override func inspectorCall(
    _ method: String, params: [AnyHashable: Any], tabID: String, profileID: String,
    windowID: String,
    completion: @escaping @MainActor @Sendable ([String: Any]?, (any Error)?) -> Void
  ) {
    completion(["result": ["value": true]], nil)
  }

  override func pageRecordRequest(
    _ operation: ARCPageRecordOperation, payload: [String: Any], tabID: String,
    profileID: String, windowID: String,
    completion: @escaping @MainActor @Sendable ([String: Any]?, (any Error)?) -> Void
  ) {
    switch operation {
    case .open: completion(["leaseID": 17], nil)
    case .responseBody:
      bodyRequest = payload
      completion(body, nil)
    default: completion([:], nil)
    }
  }

  override func developerCall(
    _ method: String, params: [AnyHashable: Any], tabID: String, profileID: String,
    windowID: String,
    completion: @escaping @MainActor @Sendable ([String: Any]?, (any Error)?) -> Void
  ) {
    if method == "Runtime.evaluate", let expression = params["expression"] as? String {
      expressions.append(expression)
    }
    completion(["result": ["value": 42]], nil)
  }
}
