// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import Foundation
import JavaScriptCore
import SwiftUI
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

  @Test func logFiltersMatchSeverityStackAndRequestMetadata() {
    typealias Console = InspectorConsoleView.Filter
    typealias Network = InspectorNetworkView.Filter
    let warning = InspectorPageToolsModel.ConsoleRow(
      level: "warning", message: "retry", time: 1,
      stack: [.init(function: "loadPage", source: "file:///Module.swift:4")])
    let error = InspectorPageToolsModel.ConsoleRow(
      level: "unhandledrejection", message: "failed", time: 2)
    #expect(Console.all.matches(error, query: ""))
    #expect(Console.errors.matches(error, query: "FAIL"))
    #expect(!Console.errors.matches(warning, query: "retry"))
    #expect(!Console.warnings.matches(error, query: ""))
    for query in ["RETRY", "module", "page"] {
      #expect(Console.warnings.matches(warning, query: query))
    }
    #expect(!Console.all.matches(warning, query: "missing"))

    var row = InspectorPageToolsModel.RequestRow(
      id: 1, url: "https://app.example/GraphQL", method: "POST", status: 399, kind: "document")
    #expect(Network.all.matches(row, query: ""))
    #expect(Network.api.matches(row, query: "graphql"))
    #expect(!Network.slow.matches(row, query: ""))
    #expect(!Network.errors.matches(row, query: ""))
    row.duration = 500
    row.status = 400
    #expect(Network.slow.matches(row, query: "post"))
    #expect(Network.errors.matches(row, query: "40"))
    #expect(Network.errors.matches(row, query: "DOC"))
    #expect(!Network.all.matches(row, query: "missing"))
    row.status = 0
    row.error = "offline"
    #expect(Network.errors.matches(row, query: ""))
  }

  @Test func consoleHistoryRestoresDraftSkipsRepeatsAndBoundsBothEnds() {
    var history = ConsoleHistory()
    #expect(history.move(.upArrow, modifiers: []) == .ignored)
    history.input = "  \n"
    #expect(history.submit() == nil)
    for i in 0...50 {
      history.input = "log(\(i))"
      #expect(history.submit() == "log(\(i))")
      #expect(history.input.isEmpty)
    }
    history.input = "log(50)"
    #expect(history.submit() == "log(50)")
    history.input = "draft"
    for modifier in [EventModifiers.command, .shift, .control, .option] {
      #expect(history.move(.upArrow, modifiers: modifier) == .ignored)
      #expect(history.input == "draft")
    }
    for i in (1...50).reversed() {
      #expect(history.move(.upArrow, modifiers: []) == .handled)
      #expect(history.input == "log(\(i))")
    }
    #expect(history.move(.upArrow, modifiers: []) == .handled)
    #expect(history.input == "log(1)")
    for _ in 0...50 { _ = history.move(.downArrow, modifiers: []) }
    #expect(history.input == "draft")
  }

  @Test func replayRequiresAnAllowedMethodAndSafeDestination() {
    typealias Format = InspectorNetworkFormatter
    let origin = "https://app.example"
    func request(_ url: String, method: String = "GET") -> InspectorPageToolsModel.RequestRow {
      .init(id: 1, url: url, method: method, status: 0, kind: "xhr")
    }
    for url in ["http://[::1]:8080", "https://api.localhost", "http://127.0.0.1", origin] {
      #expect(Format.canReplay(request(url), origin: origin))
    }
    for url in [
      "http://localhost.example", "http://user:pass@localhost", "ftp://localhost",
      "http://localhost/\\example", "https://app.example:8443", "http://app.example",
    ] {
      #expect(!Format.canReplay(request(url), origin: origin))
    }
    #expect(!Format.canReplay(request(origin), origin: nil))
    for method in ["UNKNOWN", "CONNECT", "TRACE", "GET\n"] {
      #expect(!Format.canReplay(request(origin, method: method), origin: origin))
    }
    var row = request(origin)
    row.headers = [
      ["name": "Accept", "value": "[redacted]"], ["name": "Accept", "value": "one\ntwo"],
      ["name": "Accept"], ["value": "private"], ["name": "Accept-Language", "value": "he"],
    ]
    #expect(
      Format.curl(row)
        == "curl --globoff -X 'GET' -H 'Accept-Language: he' -- 'https://app.example'")
    #expect(Format.fetch(row).contains(#"headers: [["Accept-Language", "he"]]"#))
    #expect(Format.isAPIRequest(row))
    row.kind = "application/json"
    #expect(Format.isAPIRequest(row))
    row.kind = "script"
    #expect(!Format.isAPIRequest(row))
  }

  @Test func incidentsOpenOnlyTheirOwningInspectorAndClearInPlace() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let (engine, id) = (fixture.engine, fixture.id)
    let page = InspectorPage(engine: engine, tabID: id, autofocus: false)
    let state = LocalhostErrorPillState()
    engine.localhostErrorPills[id] = state
    let warning = try event(
      1,
      [
        "level": "warn", "text": "retry",
        "stack": [["source": "http://localhost/src/main.ts:3:2", "function": "start"]],
      ])
    state.receive(warning)
    state.receive(warning)
    state.receive(
      try event(2, ["text": "oops", "stack": [["source": "anonymous", "function": "go"]]]))
    state.receive(try event(5, ["status": 599, "url": "http://localhost/api?token=secret"]))
    #expect(state.incidents.first?.details == "retry\nstart http://localhost/src/main.ts:3:2")
    #expect(state.incidents.last?.message == "http://localhost/api 599")
    #expect(state.incidents.count == 3 && state.count == 4)
    var showing = true
    let issues = LocalhostIssuesView(
      state: state, inspector: { page.inspector(for: state) },
      showing: Binding(get: { showing }, set: { showing = $0 }))
    let populated = try await InspectorPanelTests.render(issues, scheme: .light)
    #expect(engine.inspectors[id] == nil)
    issues.open(.console)
    let inspector = try #require(engine.inspectors[id])
    #expect(!showing && inspector.isOpen && inspector.panelMode == .page)
    let tools = try #require(inspector.pageTools)
    #expect(tools.tool == .console)
    showing = true
    issues.open(.network)
    #expect(!showing && engine.inspectors[id] === inspector)
    #expect(inspector.pageTools === tools && tools.tool == .network)
    engine.localhostErrorPills[id] = LocalhostErrorPillState()
    issues.open(.console)
    #expect(tools.tool == .network)
    showing = true
    issues.clear()
    #expect(!showing && state.count == 0 && state.incidents.isEmpty)
    let cleared = try await InspectorPanelTests.render(issues, scheme: .light)
    #expect(populated != cleared)
  }

  @Test func networkRowsMergeMetadataAndRejectStaleResponses() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let tools = try fixture.open(.network)
    let runtime = fixture.runtime
    let start = Date(timeIntervalSince1970: 10)
    let request = try event(
      4,
      [
        "requestID": "r", "method": "POST", "url": "https://app.example/api?key=secret",
      ])
    tools.receive(request, now: start)
    tools.receive(request, now: start)
    let headers = [["name": "Accept", "value": "application/json"]]
    tools.receive(try event(4, ["requestID": "r", "requestHeaders": headers]))
    tools.receive(try event(5, ["requestID": "r", "status": 502, "mimeType": "application/json"]))
    tools.receive(try event(5, ["requestID": "r", "status": 1000, "responseHeaders": headers]))
    tools.receive(
      try event(6, ["requestID": "r", "encodedBytes": 1024]), now: start.addingTimeInterval(0.75))
    let row = try #require(tools.requests.first)
    #expect(tools.requests.count == 1 && row.url == "https://app.example/api")
    #expect(row.headers == headers && row.responseHeaders == headers)
    #expect(row.status == 502 && row.kind == "application/json" && row.isError)
    #expect(row.bytes == 1024 && row.duration == 750 && row.error == nil)
    #expect(row.recordingID == 17)
    var stale = row
    stale.recordingID = 18
    await #expect(throws: CancellationError.self) { try await tools.responseBody(for: stale) }
    #expect(runtime.bodyRequest == nil)
    for body in [
      [:], ["body": "???", "base64Encoded": true], ["body": "/w==", "base64Encoded": true],
    ] as [[String: Any]] {
      runtime.body = body
      await #expect(throws: CocoaError.self) { try await tools.responseBody(for: row) }
    }
    runtime.body = ["body": #"{"second":2,"first":1}"#]
    let collapsed = try await InspectorPanelTests.render(
      InspectorNetworkView(model: tools), scheme: .light)
    let expanded = try await InspectorPanelTests.render(
      InspectorNetworkView(model: tools, selection: row.id), scheme: .light)
    #expect(collapsed != expanded)
    func checkResponse(_ row: InspectorPageToolsModel.RequestRow, contains text: String)
      async throws
    {
      runtime.bodyRequest = nil
      let page = UnseenPage(
        NetworkDetails(model: tools, row: row, showResponse: true),
        size: NSSize(width: 340, height: 640))
      defer { page.close() }
      let displayed = await eventually(within: .seconds(3)) {
        page.host.layoutSubtreeIfNeeded()
        return page.texts.contains { $0.contains(text) }
      }
      #expect(displayed, "Expected \(text) in \(page.texts)")
      #expect(runtime.bodyRequest?["requestID"] as? String == "r")
    }
    try await checkResponse(row, contains: "first")
    tools.receive(try event(4, ["requestID": "r", "url": "https://app.example/next"]), now: start)
    tools.receive(try event(7, ["requestID": "r"]), now: start.addingTimeInterval(-1))
    let failed = try #require(tools.requests.last)
    #expect(failed.error == "—" && failed.duration == 0 && failed.isError)
    #expect(failed.headers.isEmpty && failed.responseHeaders.isEmpty)
    let failure = try await InspectorPanelTests.render(
      NetworkDetails(model: tools, row: failed), scheme: .dark)
    #expect(!failure.isEmpty)
    await #expect(throws: CancellationError.self) { try await tools.responseBody(for: row) }
    runtime.body = [:]
    try await checkResponse(
      failed,
      contains: InspectorToolsL10n.string(
        "Response unavailable. Only text up to 1 MiB can be displayed."))
    runtime.onBody = { tools.clearRequests() }
    await #expect(throws: CancellationError.self) { try await tools.responseBody(for: failed) }
    await #expect(throws: CancellationError.self) { try await tools.replay(row) }
    #expect(tools.requests.isEmpty)
  }

  @Test func consoleSnapshotsNeverResurrectClearedEntriesOrLateEvaluations() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let tools = try fixture.open(.console)
    let inspector = try #require(tools.inspector)
    let message: [String: Any] = ["time": 123.0, "level": "warn", "message": "repeat"]
    let snapshot: [String: Any] = [
      "console": [message, message],
      "resources": [
        ["url": "https://app.example/api?secret=value", "start": 1.0, "duration": 10.0]
      ],
    ]
    tools.clearConsole()
    tools.clearRequests()
    try tools.receive(snapshot, generation: inspector.documentGeneration)
    #expect(tools.console.isEmpty && tools.requests.isEmpty)
    tools.documentChanged()
    try tools.receive(snapshot, generation: inspector.documentGeneration)
    #expect(tools.console.count == 1 && tools.console.first?.occurrences == 2)
    #expect(tools.requests.first?.url == "https://app.example/api")
    let frames = [
      ["source": "webpack:///./src/app.ts:7:3", "function": "render"],
      ["source": "anonymous", "function": "callback"],
    ]
    let exception = try event(2, ["text": "bad", "stack": frames])
    tools.receive(exception)
    tools.receive(exception)
    let row = try #require(tools.console.last)
    #expect(row.occurrences == 2 && row.isError)
    let collapsed = try await InspectorPanelTests.render(
      ConsoleMessage(row: row, inspector: inspector), scheme: .light)
    let expanded = try await InspectorPanelTests.render(
      ConsoleMessage(row: row, inspector: inspector, expanded: true), scheme: .light)
    #expect(collapsed != expanded)
    await tools.evaluateConsole(" \n ")
    #expect(tools.console.count == 2)
    fixture.runtime.evaluation = { expression in
      switch expression {
      case "fail()": return ["exceptionDetails": ["text": "broken"]]
      case "clear()": tools.clearConsole()
      case "large": return ["result": ["value": String(repeating: "x", count: 5000)]]
      default: break
      }
      return ["result": [:]]
    }
    await tools.evaluateConsole("void 0")
    #expect(tools.console.last?.message == "undefined")
    await tools.evaluateConsole("fail()")
    #expect(
      tools.console.last?.isError == true && tools.console.last?.message.contains("broken") == true)
    await tools.evaluateConsole("large")
    #expect(tools.console.last?.message.count == 4096)
    var report: [String: Any] = [:]
    tools.addRecording(to: &report, includeSensitiveHeaders: true)
    let console = try #require(report["console"] as? [[String: Any]])
    #expect(console.compactMap { $0["message"] as? String } == ["repeat", "bad"])
    await tools.evaluateConsole("clear()")
    #expect(tools.console.isEmpty)
    for i in 0...300 { tools.receive(try event(3, ["text": String(i)])) }
    #expect(tools.console.count == 300 && tools.console.first?.message == "1")
    #expect(tools.console.last?.message == "300")
  }

  @Test func stackActionsUseConfirmedRootsAndRespectEditorPreferences() throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let target = try #require(fixture.engine.siteControlTarget)
    let inspector = InspectorModel(target: target, engine: fixture.engine)
    let settings = try TemporaryDefaults()
    defer { settings.remove() }
    let actions = InspectorSourceActions(inspector: inspector, defaults: settings.defaults)
    let manager = FileManager.default
    let project = manager.temporaryDirectory.appending(path: UUID().uuidString)
      .resolvingSymlinksInPath()
    try manager.createDirectory(at: project, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: project) }
    let file = project.appending(path: "main.swift")
    try Data().write(to: file)
    var attempts = 0
    var opened: [InspectorSourceLocation] = []
    var editors: [InspectorSourceEditor] = []
    actions.chooseWorkspaceFolder = { _ in
      attempts += 1
      return attempts == 1 ? nil : project
    }
    actions.openEditor = { location, editor in
      opened.append(location)
      editors.append(editor)
      return true
    }
    let source = "http://localhost/main.swift?build=10:4:2"
    settings.defaults.set("showOnly", forKey: "inspectorSourceEditor")
    #expect(!actions.openStackSource(source))
    settings.defaults.set("xcode", forKey: "inspectorSourceEditor")
    for invalid in [
      "/bad%00name", "/bad%5Cname", "/bad\nfile", "/bad\\file", "/%ZZ", "/",
      "webpack:///./", "http://user@localhost/main.swift", "https://example.com/file.ts",
      "webpack:///app.ts:0", String(repeating: "a", count: 4097),
    ] {
      #expect(!actions.openStackSource(invalid))
    }
    #expect(attempts == 0)
    #expect(!actions.openStackSource(source))
    #expect(!actions.openStackSource("webpack:///missing.swift"))
    #expect(opened.isEmpty)
    #expect(actions.openStackSource(source))
    settings.defaults.set("unknown", forKey: "inspectorSourceEditor")
    #expect(actions.openStackSource(file.path + ":4:2"))
    #expect(attempts == 3)
    #expect(editors == [.xcode, .vscode])
    #expect(
      opened
        == Array(repeating: InspectorSourceLocation(path: file.path, line: 4, column: 2), count: 2))
    #expect(InspectorSourceEditor.xcode.label == "Xcode")
    #expect(
      InspectorSourceActions.failureMessage(for: DeveloperModeFailure("failed"))
        == InspectorL10n.display("failed"))
  }

  @Test func pageDiagnosticsFeedDetailedElementContextAndSourceActions() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let tools = try fixture.open(.console)
    let inspector = try #require(tools.inspector)
    inspector.endPoll()
    try inspector.receive(InspectorPanelTests.fixtureSelection())
    let context = try JSONSerialization.jsonObject(
      with: JSONEncoder().encode(InspectorAIFormatterTests.context()))
    let source = "https://app.example/app.ts"
    fixture.runtime.inspectorReply = { method, params in
      switch method {
      case "DOM.requestNode": return ["nodeId": 8]
      case "CSS.getMatchedStylesForNode":
        return ["inlineStyle": ["cssProperties": [["name": "color", "value": "red"]]]]
      case "CSS.getComputedStyleForNode":
        return ["computedStyle": [["name": "color", "value": "red"]]]
      case "Runtime.evaluate":
        let expression = params["expression"] as? String ?? ""
        if expression.contains("__shaarInspectorStyles.diff()") {
          let change = ["selector": ".save", "property": "color", "before": "blue", "after": "red"]
          return ["result": ["value": [change]]]
        }
        let prefix = "globalThis.__shaarInspectorCopy.sanitize("
        if expression.hasPrefix(prefix), expression.hasSuffix(")") {
          let data = Data(expression.dropFirst(prefix.count).dropLast().utf8)
          if let value = try? JSONSerialization.jsonObject(with: data) {
            return ["result": ["value": value]]
          }
        }
        switch expression {
        case "globalThis.__shaarInspectorV2.element()": return ["result": ["objectId": "element"]]
        case "globalThis.__shaarInspectorCopy.context(8)": return ["result": ["value": context]]
        case "globalThis.__shaarInspectorSource.resolve()":
          let hint: [String: Any] = [
            "source": source, "component": "App", "chain": ["App"], "kind": "file",
          ]
          return ["result": ["value": hint]]
        default: return [:]
        }
      default: return [:]
      }
    }
    tools.receive(try event(2, ["text": "exception"]))
    tools.receive(try event(1, ["level": "info", "text": "ignored"]))
    tools.receive(
      try event(
        4, ["requestID": "r", "method": "GET", "url": "https://app.example/api?token=secret"]))
    tools.receive(try event(5, ["requestID": "r", "status": 503]))
    try tools.receiveTechnologies(
      [["name": "Vue", "version": "3", "source": "fixture"]],
      generation: inspector.documentGeneration)
    let details = try await inspector.aiCopy.context(captureDetails: true).details
    #expect(inspector.styles.diff.changes.first?.after == "red")
    #expect(details.consoleErrors == ["exception"])
    #expect(details.networkErrors == ["GET https://app.example/api — status 503"])
    #expect(details.technologies == ["Vue 3"])
    await inspector.sourceActions.open()
    #expect(inspector.sourceActions.location == InspectorL10n.display(source))
    #expect(inspector.sourceActions.failure == nil)
  }

  @MainActor private struct Fixture {
    let store: BrowserStore
    let engine: BrowserEngine
    let runtime = PanelLeaseRuntime()
    let id: UUID

    init() throws {
      var session = BrowserSession.fresh()
      let url = try #require(URL(string: "https://app.example"))
      let opened = session.open(url)
      id = try #require(opened)
      store = BrowserStore(session: session)
      engine = try BrowserEngine(
        events: BrowserRuntimeEvents(runtime: runtime), windowID: "test", store: store,
        presentsNativePanels: false)
      engine.liveTabs.insert(id)
    }

    func open(_ tool: InspectorPageToolsModel.Tool) throws -> InspectorPageToolsModel {
      let target = try #require(engine.siteControlTarget)
      let inspector = InspectorModel(target: target, engine: engine)
      engine.inspectors[id] = inspector
      inspector.openPageTool(tool)
      return try #require(inspector.pageTools)
    }

    func close() {
      runtime.inspectorReply = nil
      runtime.evaluation = nil
      runtime.onBody = nil
      engine.inspectors[id]?.close()
      engine.developerModels[id]?.close()
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
    }
  }

  @Test func sharedLeaseBodyReplayAndConsole() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let runtime = fixture.runtime
    let tools = try fixture.open(.network)
    let inspector = try #require(tools.inspector)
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

  @Test func nativePopoverPresentsFromAnchorUpdatesAndResetsOnTransientClose() throws {
    let window = NSWindow(
      contentRect: NSRect(x: -20_000, y: -20_000, width: 400, height: 300),
      styleMask: [], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }

    let anchor = LocalhostIssuesPopoverAnchorView(
      frame: NSRect(x: 320, y: 12, width: 64, height: 24))
    window.contentView?.addSubview(anchor)
    #expect(anchor.hitTest(NSPoint(x: 340, y: 20)) == nil)

    var presented = true
    var closedCount = 0
    var showCalls: [(NSRect, NSView, NSRectEdge)] = []
    var closeCalls = 0
    let coordinator = LocalhostIssuesPopoverCoordinator<Text>(
      setPresented: { presented = $0 },
      onDidClose: { closedCount += 1 },
      showHandler: { _, rect, view, edge in
        showCalls.append((rect, view, edge))
      },
      closeHandler: { _ in
        closeCalls += 1
      }
    )
    coordinator.anchorView = anchor

    coordinator.sync(isPresented: true, reduceMotion: false, content: Text("one"), asyncShow: false)
    let popover = try #require(coordinator.popover)
    #expect(popover.behavior == .transient)
    #expect(popover.animates)
    #expect(popover.delegate === coordinator)
    #expect(coordinator.hostingController?.sizingOptions == .preferredContentSize)
    #expect(showCalls.count == 1)
    #expect(showCalls.first?.0 == anchor.bounds)
    #expect(showCalls.first?.1 === anchor)
    #expect(showCalls.first?.2 == .maxY)

    // Updating content while shown updates the hosting controller without re-presenting.
    coordinator.sync(isPresented: true, reduceMotion: true, content: Text("two"), asyncShow: false)
    #expect(showCalls.count == 1)
    #expect(!popover.animates)

    // Transient AppKit close resets SwiftUI state and records dismissal for reopen debounce.
    coordinator.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: popover))
    #expect(!presented)
    #expect(!coordinator.isShowingPopover)
    #expect(closedCount == 1)
    #expect(
      !LocalhostErrorPill.shouldOpenAfterTransientDismiss(
        now: 100.1, lastDismissedUptime: 100.0))
    #expect(
      LocalhostErrorPill.shouldOpenAfterTransientDismiss(
        now: 100.25, lastDismissedUptime: 100.0))

    // Programmatic dismiss (Open Console / Clear / tab switch) closes the active popover.
    presented = true
    coordinator.sync(
      isPresented: true, reduceMotion: false, content: Text("three"), asyncShow: false)
    #expect(showCalls.count == 2)
    coordinator.sync(
      isPresented: false, reduceMotion: false, content: Text("three"), asyncShow: false)
    #expect(closeCalls == 1)
    #expect(!coordinator.isShowingPopover)

    // When hosted inside a child NSPanel (PageFloatingOverlay), popover anchors to the parent window.
    let childPanel = PageFloatingOverlayPanel(allowsKeyFocus: false)
    childPanel.setFrame(NSRect(x: -19_680, y: -19_988, width: 74, height: 32), display: false)
    let panelButtonAnchor = LocalhostIssuesPopoverAnchorView(
      frame: NSRect(x: 4, y: 4, width: 38, height: 24))
    childPanel.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 74, height: 32))
    childPanel.contentView?.addSubview(panelButtonAnchor)
    let parentRef = PageFloatingOverlayAnchorReference()
    parentRef.view = anchor
    coordinator.anchorView = panelButtonAnchor
    coordinator.parentAnchorReference = parentRef
    let resolved = try #require(coordinator.resolvedPresentationTarget())
    #expect(resolved.view === anchor)
    #expect(resolved.rect == NSRect(x: 4, y: 4, width: 38, height: 24))
    coordinator.anchorView = anchor
    coordinator.parentAnchorReference = nil

    // Dismantle clears delegate and tears down popover state cleanly.
    coordinator.sync(
      isPresented: true, reduceMotion: false, content: Text("four"), asyncShow: false)
    coordinator.closeImmediately()
    #expect(closeCalls == 2)
    #expect(coordinator.popover == nil)
    #expect(coordinator.hostingController == nil)
  }

  @Test func floatingOverlayHidesForModalsFullscreenMinimizeAndHideAndNeverStealsKey() throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let (store, tabID) = (fixture.store, fixture.id)
    let state = LocalhostErrorPillState()
    #expect(!InspectorPage.showsLocalhostErrorPill(state: state, store: store, tabID: tabID))

    state.receive(try event(1, ["level": "error", "text": "boom"]))
    #expect(InspectorPage.showsLocalhostErrorPill(state: state, store: store, tabID: tabID))

    // 1. Fullscreen video hides the pill overlay immediately.
    #expect(
      !InspectorPage.showsLocalhostErrorPill(
        count: 1, htmlFullscreenFillsWindow: true, pageWindowTabID: nil, tabID: tabID,
        commandIsOpen: false, hasSheet: false))
    #expect(
      !InspectorPage.showsLocalhostErrorPill(
        count: 1, htmlFullscreenFillsWindow: false, pageWindowTabID: tabID, tabID: tabID,
        commandIsOpen: false, hasSheet: false))

    // 4. Command panel and sheets suppress the pill overlay so it never floats above them.
    store.commandIsOpen = true
    #expect(!InspectorPage.showsLocalhostErrorPill(state: state, store: store, tabID: tabID))
    store.commandIsOpen = false
    store.sheet = .downloads(profileID: UUID())
    #expect(!InspectorPage.showsLocalhostErrorPill(state: state, store: store, tabID: tabID))
    store.sheet = nil
    #expect(InspectorPage.showsLocalhostErrorPill(state: state, store: store, tabID: tabID))

    // 1, 2, 3, 4 on PageFloatingOverlayAnchorView / PageFloatingOverlayPanel (offscreen window).
    let parentWindow = NSWindow(
      contentRect: NSRect(x: -20_000, y: -20_000, width: 800, height: 600),
      styleMask: [.titled, .resizable, .miniaturizable],
      backing: .buffered,
      defer: false
    )
    parentWindow.isReleasedWhenClosed = false
    defer { parentWindow.close() }

    let anchorRef = PageFloatingOverlayAnchorReference()
    let anchorView = PageFloatingOverlayAnchorView(
      allowsKeyFocus: false,
      anchorReference: anchorRef,
      rootView: PageFloatingOverlayRoot(
        layoutDirection: .leftToRight,
        anchorReference: anchorRef,
        content: Text("2")
      )
    )
    anchorRef.view = anchorView
    defer { anchorView.teardown() }

    // 3. Panel never becomes key or main, uses nonactivatingPanel, and stays at parent window level
    // (so Share panel / popovers at popover level always sit above it).
    #expect(!anchorView.panel.canBecomeKey)
    #expect(!anchorView.panel.canBecomeMain)
    #expect(anchorView.panel.styleMask.contains(.nonactivatingPanel))

    parentWindow.contentView?.addSubview(anchorView)
    anchorView.frame = NSRect(x: 710, y: 12, width: 78, height: 32)
    anchorView.syncPanel()
    #expect(anchorView.panel.level == parentWindow.level)
    let expectedInitial = parentWindow.convertToScreen(
      anchorView.convert(anchorView.bounds, to: nil))
    #expect(anchorView.panel.frame == expectedInitial)

    // 2. Moves and resizes with the window (including across screens) and next to an open side panel.
    parentWindow.setFrameOrigin(NSPoint(x: -18_500, y: -19_400))
    anchorView.syncPanel()
    let expectedAfterMove = parentWindow.convertToScreen(
      anchorView.convert(anchorView.bounds, to: nil))
    #expect(anchorView.panel.frame == expectedAfterMove)

    // Side panel opens (320pt wide), shifting the pill left inside the browser window.
    anchorView.frame = NSRect(x: 390, y: 12, width: 78, height: 32)
    let expectedNextToSidePanel = parentWindow.convertToScreen(
      anchorView.convert(anchorView.bounds, to: nil))
    #expect(anchorView.panel.frame == expectedNextToSidePanel)

    // 1 & 4. Hidden app (Command-H), minimized window, or attached sheet prevent attachment.
    #expect(
      !PageFloatingOverlayAnchorView<Text>.shouldAttachPanel(
        to: parentWindow, appIsHidden: true, hasAttachedSheet: false))
    #expect(
      !PageFloatingOverlayAnchorView<Text>.shouldAttachPanel(
        to: parentWindow, appIsHidden: false, hasAttachedSheet: true))
  }
}

@MainActor
private final class PanelLeaseRuntime: ARCChromiumRuntime {
  var body: [String: Any] = [:]
  var bodyRequest: [String: Any]?
  var expressions: [String] = []
  var inspectorReply: ((String, [AnyHashable: Any]) -> [String: Any])?
  var evaluation: ((String) -> [String: Any])?
  var onBody: (() -> Void)?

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
    completion(inspectorReply?(method, params) ?? ["result": ["value": true]], nil)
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
      onBody?()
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
      if let evaluation {
        completion(evaluation(expression), nil)
        return
      }
    }
    completion(["result": ["value": 42]], nil)
  }
}
