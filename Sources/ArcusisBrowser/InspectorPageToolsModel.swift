// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridge
import Foundation
import InspectorScripts
import Observation

@MainActor @Observable
final class InspectorPageToolsModel {
  enum Tool: String, CaseIterable {
    case overview = "Tech stack"
    case vitals = "Vitals"
    case network = "Network"
    case console = "Console"
    case storage = "Storage"
    case simulations = "Simulations"
    case report = "Bug report"
    var title: String { InspectorToolsL10n.string(rawValue) }
    var symbol: String {
      switch self {
      case .overview: "shippingbox"
      case .vitals: "waveform.path.ecg"
      case .network: "network"
      case .console: "terminal"
      case .storage: "externaldrive"
      case .simulations: "slider.horizontal.3"
      case .report: "ladybug"
      }
    }
  }
  struct StackSignal: Decodable, Identifiable {
    let name: String
    let version: String?
    let source: String
    var id: String { name }
  }
  struct ConsoleRow: Identifiable {
    let id = UUID()
    let level: String
    let message: String
    var time: Double
    var stack: [TabPanelEvent.Details.Frame] = []
    var occurrences = 1
    var isEvaluation = false

    var isError: Bool { ["error", "unhandledrejection"].contains(level) }
    var isWarning: Bool { ["warn", "warning"].contains(level) }
  }
  struct RequestRow: Identifiable {
    let id: Int
    let url: String
    let method: String
    var status: Int
    var duration: Double?
    var bytes: Double?
    var kind: String
    var requestID: String?
    var start: Double?
    var headers: [[String: String]] = []
    var responseHeaders: [[String: String]] = []
    var error: String?
    var recordingID: Int?
    var isError: Bool { status >= 400 || error != nil }
  }
  struct StorageRow: Decodable, Identifiable {
    let key: String
    let preview: String
    let length: Int
    var id: String { key }
  }
  struct Cookie: Identifiable {
    let raw: [String: Any]
    var name: String { raw["name"] as? String ?? "" }
    var value: String { raw["value"] as? String ?? "" }
    var domain: String { raw["domain"] as? String ?? "" }
    var path: String { raw["path"] as? String ?? "/" }
    var id: String {
      name + "|" + domain + "|" + path + "|"
        + ((try? JSONSerialization.data(
          withJSONObject: raw["partitionKey"] ?? [:], options: [.sortedKeys])).flatMap {
            String(data: $0, encoding: .utf8)
          } ?? "")
    }
    var editable: Bool { raw["partitionKeyOpaque"] as? Bool != true }
  }
  @ObservationIgnored weak var inspector: InspectorModel?
  let developer: DeveloperPageModel
  var tool = Tool.overview
  var storageArea = "local"
  private(set) var signals: [StackSignal] = []
  private(set) var console: [ConsoleRow] = []
  private(set) var requests: [RequestRow] = []
  private(set) var storage: [StorageRow] = []
  private(set) var cookies: [Cookie] = []
  private(set) var storageLimited = false
  private(set) var active = false
  private(set) var failure: String?
  private(set) var cpu: Double?
  private(set) var startedAt: Date?
  private(set) var updateRevision = 0
  @ObservationIgnored private let owner = UUID().uuidString
  private var recordingScript: String {
    InspectorDiagnosticsScript.install.replacingOccurrences(
      of: "__SHAAR_DIAGNOSTICS_OWNER__", with: owner)
  }
  @ObservationIgnored private var lease: TabPanelLeaseCenter.Lease?
  @ObservationIgnored private var consoleCleared = false
  @ObservationIgnored private var requestsCleared = false
  @ObservationIgnored private var consoleRevision = 0
  @ObservationIgnored private var nextRequestID = 0
  @ObservationIgnored private var busy = false
  @ObservationIgnored private var previousCPU: (Double, Double)?
  @ObservationIgnored private var refreshPending = false
  @ObservationIgnored private var updateWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
  @ObservationIgnored var lifecycleID = UUID()

  var pendingUpdateWaiterCount: Int { updateWaiters.count }

  init(inspector: InspectorModel, developer: DeveloperPageModel) {
    self.inspector = inspector
    self.developer = developer
  }

  func start() {
    guard !active else { return }
    active = true
    lifecycleID = UUID()
    subscribeIfNeeded()
    Task { [weak self] in await self?.refresh() }
  }

  private func subscribeIfNeeded() {
    guard lease?.isValid != true, let inspector, let engine = inspector.engine else { return }
    let target = TabPanelLeaseCenter.Target(
      tabID: inspector.target.tabID.uuidString, profileID: inspector.target.profileID.uuidString,
      windowID: engine.windowID)
    let lifecycle = lifecycleID
    lease = engine.events.panelLeases.subscribe(to: target, replayConsole: true) {
      [weak self] event in
      guard let self, self.isCurrent(lifecycle) else { return }
      self.receive(event)
    }
  }

  func documentChanged() {
    signals = []
    consoleRevision += 1
    consoleCleared = false
    requestsCleared = false
    console = []
    requests = []
    cookies = []
    storage = []
    cpu = nil
    previousCPU = nil
    startedAt = nil
    failure = nil
    signalUpdate()
  }

  /// Suspends until page-tools state changes after the supplied revision.
  func waitForUpdate(after revision: Int) async {
    guard updateRevision == revision else { return }
    let id = UUID()
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        guard updateRevision == revision, !Task.isCancelled else {
          continuation.resume()
          return
        }
        updateWaiters[id] = continuation
      }
    } onCancel: {
      Task { @MainActor [weak self] in self?.cancelUpdateWaiter(id) }
    }
  }

  private func cancelUpdateWaiter(_ id: UUID) {
    updateWaiters.removeValue(forKey: id)?.resume()
  }

  private func signalUpdate() {
    updateRevision &+= 1
    let waiters = Array(updateWaiters.values)
    updateWaiters.removeAll()
    for waiter in waiters { waiter.resume() }
  }

  func stop() {
    active = false
    refreshPending = false
    lifecycleID = UUID()
    lease?.cancel()
    lease = nil
    if developer.performanceEnabled { developer.setPerformanceEnabled(false) }
    if let engine = inspector?.engine {
      let destination = developer.target
      let owner = owner
      let window = engine.windowID
      Task { [weak runtime = engine.runtime] in
        _ = try? await runtime?.developerCall(
          "Runtime.evaluate",
          params: ["expression": InspectorDiagnosticsScript.dispose(owner: owner)],
          tabID: destination.tabID.uuidString, profileID: destination.profileID.uuidString,
          windowID: window)
      }
    }
    documentChanged()
  }

  func refresh() async {
    // SwiftUI can switch tools while the first snapshot is awaiting Chromium.
    // Coalesce overlapping requests, then refresh the current selection.
    if busy {
      refreshPending = true
      return
    }
    guard active, let inspector, inspector.isOpen, let engine = inspector.engine,
      engine.pages[inspector.target.tabID]?.loading == false
    else { return }
    let lifecycle = lifecycleID
    guard inspector.target.origin != nil else {
      failure = InspectorToolsL10n.string("Page tools require an HTTP or HTTPS page.")
      return
    }
    busy = true
    defer {
      busy = false
      if refreshPending {
        refreshPending = false
        // A tool change cancels the previous SwiftUI task. Start the new read independently.
        Task { [weak self] in await self?.refresh() }
      }
    }
    subscribeIfNeeded()
    let generation = inspector.documentGeneration
    let destination = inspector.target
    do {
      if startedAt == nil {
        _ = try await lease?.ready()
        guard isCurrent(lifecycle), generation == inspector.documentGeneration else { return }
        guard try await developer.evaluate(recordingScript) as? Bool == true,
          let snapshot = try await developer.evaluate("globalThis.__shaarBugReportV1.snapshot()")
            as? [String: Any]
        else {
          throw InspectorFailure(InspectorToolsL10n.string("Page diagnostics are unavailable."))
        }
        try receive(snapshot, generation: generation, lifecycle: lifecycle)
      }
      if tool == .overview {
        let value = try await developer.evaluate("globalThis.__shaarBugReportV1.tech()") ?? []
        try receiveTechnologies(value, generation: generation, lifecycle: lifecycle)
      }
      guard isCurrent(lifecycle), generation == inspector.documentGeneration else { return }
      if tool == .vitals {
        if !developer.performanceEnabled { developer.setPerformanceEnabled(true) }
        try await developer.refreshPerformance()
        let metrics =
          try await developer.call("Performance.getMetrics")["metrics"] as? [[String: Any]] ?? []
        guard isCurrent(lifecycle), generation == inspector.documentGeneration else { return }
        if let task = metrics.first(where: { $0["name"] as? String == "TaskDuration" })?["value"]
          as? Double,
          let clock = metrics.first(where: { $0["name"] as? String == "Timestamp" })?["value"]
            as? Double, task.isFinite, clock.isFinite
        {
          if let previousCPU, clock > previousCPU.1 {
            cpu = min(100, max(0, (task - previousCPU.0) / (clock - previousCPU.1) * 100))
          }
          previousCPU = (task, clock)
        }
      }
      if tool == .storage {
        try await loadStorage(lifecycle: lifecycle)
      }
      guard isCurrent(lifecycle), inspector.isOpen,
        generation == inspector.documentGeneration,
        destination == inspector.target
      else { return }
      failure = nil
      signalUpdate()
    } catch {
      if isCurrent(lifecycle), generation == inspector.documentGeneration,
        !(error is CancellationError)
      {
        failure = Self.failureMessage(for: error)
        signalUpdate()
      }
    }
  }

  /// Accept one bounded page snapshot only while its requesting document remains open.
  func receive(_ snapshot: [String: Any], generation: Int, lifecycle: UUID? = nil) throws {
    guard active, lifecycle == nil || lifecycle == lifecycleID,
      let inspector, inspector.isOpen, generation == inspector.documentGeneration
    else {
      throw CancellationError()
    }
    let encoded = try JSONSerialization.data(withJSONObject: snapshot)
    guard encoded.count <= 8_388_608 else {
      throw InspectorFailure(
        InspectorToolsL10n.string("Page diagnostics exceed the supported size."))
    }
    if let time = snapshot["startedAt"] as? Double, time.isFinite,
      (0...253_402_300_799_000).contains(time)
    {
      startedAt = Date(timeIntervalSince1970: time / 1000)
    }
    let rows = snapshot["console"] as? [[String: Any]] ?? []
    let nextConsole: [ConsoleRow] = rows.suffix(300).compactMap { row in
      guard let level = row["level"] as? String, let message = row["message"] as? String,
        let time = row["time"] as? Double, time.isFinite, (0...253_402_300_799_000).contains(time)
      else { return nil }
      return .init(
        level: String(level.prefix(32)), message: String(message.prefix(4096)), time: time)
    }
    let har = BugReportArchive.har(
      snapshot: snapshot, includeSensitiveHeaders: false, version: "diagnostics")
    let entries = (har["log"] as? [String: Any])?["entries"] as? [[String: Any]] ?? []
    let nextRequests: [RequestRow] = entries.suffix(500).enumerated().map { index, entry in
      let request = entry["request"] as? [String: Any] ?? [:]
      let response = entry["response"] as? [String: Any] ?? [:]
      let bytes = entry["_transferSize"] as? Double
      return .init(
        id: index,
        url: DeveloperPageModel.redactedReportPageURL(
          String((request["url"] as? String ?? "").prefix(8192))),
        method: String((request["method"] as? String ?? "UNKNOWN").prefix(32)),
        status: response["status"] as? Int ?? 0,
        duration: (entry["time"] as? Double).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil },
        bytes: bytes.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
        kind: String((entry["_initiator"] as? String ?? "").prefix(32)))
    }
    // The panel can deliver events while the initial resource timing snapshot is in flight.
    if !consoleCleared && console.isEmpty {
      for row in nextConsole { appendConsole(row) }
    }
    if !requestsCleared {
      let liveURLs = Set(requests.map(\.url))
      requests = Array((nextRequests.filter { !liveURLs.contains($0.url) } + requests).suffix(500))
    }
    failure = nil
    signalUpdate()
  }

  /// Push notifications have no timestamp. Use arrival time for live durations.
  func receive(_ event: TabPanelEvent, now: Date = Date()) {
    guard active, inspector?.isOpen == true, inspector?.target.origin != nil else { return }
    let time = now.timeIntervalSince1970 * 1000
    let data = event.details
    switch event.kind {
    case .consoleCall, .logEntry, .exception:
      guard let text = data.text else { return }
      let level = event.kind == .exception ? "error" : data.level ?? "log"
      appendConsole(.init(level: level, message: text, time: time, stack: data.stack ?? []))
    case .request:
      guard let id = data.requestID else { return }
      if let headers = data.requestHeaders,
        let index = requests.lastIndex(where: { $0.requestID == id }),
        data.url == nil
      {
        requests[index].headers = headers
        break
      }
      guard let url = data.url else { return }
      let address = DeveloperPageModel.redactedReportPageURL(url)
      if let last = requests.last(where: { $0.requestID == id }), last.url == address { return }
      nextRequestID += 1
      requests.append(
        .init(
          id: -nextRequestID, url: address, method: data.method ?? "UNKNOWN", status: 0,
          duration: nil, bytes: nil, kind: "", requestID: id, start: time,
          headers: data.requestHeaders ?? [], recordingID: event.leaseID))
      if requests.count > 500 { requests.removeFirst() }
    case .response, .finished, .failed:
      guard let id = data.requestID, let index = requests.lastIndex(where: { $0.requestID == id }),
        let start = requests[index].start
      else { return }
      if event.kind == .response {
        if let status = data.status, (0...999).contains(status) {
          requests[index].status = Int(status)
        }
        if let type = data.mimeType { requests[index].kind = type }
        if let headers = data.responseHeaders { requests[index].responseHeaders = headers }
      } else {
        requests[index].duration = max(0, time - start)
        requests[index].bytes = data.encodedBytes
        if event.kind == .failed { requests[index].error = data.text ?? "—" }
      }
    default: return
    }
    signalUpdate()
  }

  private func appendConsole(_ row: ConsoleRow) {
    if let last = console.last, last.message == row.message, last.level == row.level,
      last.stack == row.stack, last.isEvaluation == row.isEvaluation
    {
      let index = console.count - 1
      console[index].occurrences += 1
      console[index].time = row.time
    } else {
      console.append(row)
      if console.count > 300 { console.removeFirst() }
    }
  }

  func clearConsole() {
    consoleCleared = true
    consoleRevision += 1
    console.removeAll()
    signalUpdate()
  }

  func clearRequests() {
    requestsCleared = true
    requests.removeAll()
    signalUpdate()
  }

  func evaluateConsole(_ expression: String) async {
    guard active, let inspector, inspector.isOpen, inspector.target.origin != nil,
      inspector.target == developer.target, !Task.isCancelled,
      !expression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return }
    let revision = consoleRevision
    let generation = inspector.documentGeneration
    appendEvaluation(expression, level: ">")
    var level = "←"
    let message: String
    do {
      let result = try await developer.evaluate(expression)
      if let result,
        let data = try? JSONSerialization.data(
          withJSONObject: result,
          options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])
      {
        message = String(decoding: data, as: UTF8.self)
      } else {
        message = "undefined"
      }
    } catch {
      level = "error"
      message =
        (error as? DeveloperModeFailure)?.errorDescription
        ?? InspectorToolsL10n.string("Could not evaluate the expression.")
    }
    guard active, inspector.isOpen, generation == inspector.documentGeneration,
      revision == consoleRevision, !Task.isCancelled
    else { return }
    appendEvaluation(message, level: level)
  }

  private func appendEvaluation(_ message: String, level: String) {
    appendConsole(
      .init(
        level: level, message: String(message.prefix(4096)),
        time: Date().timeIntervalSince1970 * 1000, isEvaluation: true))
    signalUpdate()
  }

  func responseBody(for row: RequestRow) async throws -> String {
    guard active, let inspector, inspector.isOpen, let engine = inspector.engine,
      let lease, let id = row.requestID
    else { throw CancellationError() }
    let generation = inspector.documentGeneration
    let recording = try await lease.ready()
    func current() -> Bool {
      active && inspector.isOpen && generation == inspector.documentGeneration && lease.isValid
        && recording == row.recordingID && !Task.isCancelled
        && requests.last(where: { $0.requestID == id })?.id == row.id
    }
    guard current() else { throw CancellationError() }
    let target = lease.target
    let reply = try await engine.runtime.pageRecordRequest(
      .responseBody,
      payload: ["leaseID": recording, "requestID": id], tabID: target.tabID,
      profileID: target.profileID, windowID: target.windowID)
    guard current() else { throw CancellationError() }
    guard let body = reply["body"] as? String else { throw CocoaError(.fileReadUnknown) }
    let limit = InspectorNetworkFormatter.bodyLimit
    if reply["base64Encoded"] as? Bool == true {
      guard body.utf8.count <= ((limit + 2) / 3) * 4, let data = Data(base64Encoded: body),
        data.count <= limit, let text = String(data: data, encoding: .utf8)
      else { throw CocoaError(.fileReadCorruptFile) }
      return text
    }
    guard body.utf8.count <= limit else { throw CocoaError(.fileReadTooLarge) }
    return body
  }

  func replay(_ row: RequestRow) async throws {
    guard active, let inspector, inspector.isOpen, inspector.target == developer.target,
      let origin = inspector.target.origin, !Task.isCancelled,
      requests.contains(where: { $0.id == row.id && $0.url == row.url && $0.method == row.method }),
      InspectorNetworkFormatter.canReplay(row, origin: origin)
    else { throw CancellationError() }
    let script = """
      (() => {
        if (location.origin !== \(InspectorNetworkFormatter.literal(origin))) throw Error();
        return \(InspectorNetworkFormatter.fetch(row)).then(response => response.status);
      })()
      """
    _ = try await developer.evaluate(script)
  }

  // Chromium can see browser and cross-origin headers that page scripts cannot read.
  // By default export only content metadata. Chromium redactions also apply to opt-in reports.
  private func reportHeaders(_ headers: [[String: String]], includeSensitive: Bool) -> [[String:
    String]]
  {
    if includeSensitive { return headers }
    let metadata: Set<String> = ["content-type", "content-length", "content-encoding", "accept"]
    return headers.prefix(24).compactMap { header in
      guard let name = header["name"], let value = header["value"] else { return nil }
      return ["name": name, "value": metadata.contains(name.lowercased()) ? value : "[redacted]"]
    }
  }

  /// Merge in Swift. Browser diagnostics must never be sent back into page JavaScript.
  func addRecording(to snapshot: inout [String: Any], includeSensitiveHeaders: Bool) {
    guard active else { return }
    snapshot["console"] = console.filter { !$0.isEvaluation }.map {
      ["level": $0.level, "message": $0.message, "time": $0.time]
    }
    let origin = snapshot["timeOrigin"] as? Double ?? 0
    let calls = requests.filter { $0.start != nil }.suffix(200)
    // Match the same redacted addresses in the resource timing and CDP records.
    // Query values must never become identifiers in the report.
    if let resources = snapshot["resources"] as? [[String: Any]] {
      snapshot["resources"] = resources.suffix(1001).map { resource in
        var row = resource
        if let url = row["url"] as? String {
          row["url"] = DeveloperPageModel.redactedReportPageURL(url)
        }
        return row
      }
    }
    snapshot["network"] = calls.map { row -> [String: Any] in
      let start = (row.start ?? origin) - origin
      return [
        "url": row.url, "method": row.method, "status": row.status, "start": start,
        "end": start + (row.duration ?? 0), "error": row.error ?? "",
        "headers": reportHeaders(row.headers, includeSensitive: includeSensitiveHeaders),
        "responseHeaders": reportHeaders(
          row.responseHeaders, includeSensitive: includeSensitiveHeaders),
      ]
    }
  }

  func receiveTechnologies(_ value: Any, generation: Int, lifecycle: UUID? = nil) throws {
    guard active, lifecycle == nil || lifecycle == lifecycleID,
      let inspector, inspector.isOpen, generation == inspector.documentGeneration
    else {
      throw CancellationError()
    }
    let data = try JSONSerialization.data(withJSONObject: value)
    guard data.count < 65_536 else {
      throw InspectorFailure(InspectorToolsL10n.string("Page markers exceed the supported size."))
    }
    let rows = try JSONDecoder().decode([StackSignal].self, from: data)
    guard rows.count <= 20,
      rows.allSatisfy({
        !$0.name.isEmpty && $0.name.count <= 160 && ($0.version?.count ?? 0) <= 64
          && $0.source.count <= 512
      })
    else {
      throw InspectorFailure(
        InspectorToolsL10n.string("Technology markers exceed the supported size."))
    }
    var names = Set<String>()
    signals = rows.filter { names.insert($0.name).inserted }
  }

  func loadStorage(lifecycle: UUID? = nil) async throws {
    let lifecycle = lifecycle ?? lifecycleID
    guard active, lifecycle == lifecycleID,
      let inspector, inspector.isOpen
    else { throw CancellationError() }
    let generation = inspector.documentGeneration
    let area = storageArea
    if area == "cookies" {
      let result = try await developer.call(
        "Network.getCookies", params: ["urls": [developer.target.url.absoluteString]])
      guard active, lifecycle == lifecycleID, area == storageArea,
        generation == inspector.documentGeneration
      else {
        throw CancellationError()
      }
      let rows = (result["cookies"] as? [[String: Any]]) ?? []
      storageLimited = rows.count > 200
      cookies = rows.prefix(200).compactMap { row in
        guard let name = row["name"] as? String, name.count <= 4096,
          let value = row["value"] as? String, value.count <= 8192
        else { return nil }
        return Cookie(raw: row)
      }
    } else {
      let value = try await expression("storage", arguments: [storageArea])
      try receiveStorage(value, area: area, generation: generation, lifecycle: lifecycle)
    }
    guard active, lifecycle == lifecycleID else { throw CancellationError() }
  }

  func receiveStorage(
    _ value: [String: Any], area: String, generation: Int, lifecycle: UUID? = nil
  ) throws {
    guard active, lifecycle == nil || lifecycle == lifecycleID,
      let inspector, inspector.isOpen, area == storageArea, area != "cookies",
      generation == inspector.documentGeneration
    else { throw CancellationError() }
    let data = try JSONSerialization.data(withJSONObject: value["items"] ?? [])
    guard data.count < 1_048_576 else {
      throw InspectorFailure(
        InspectorToolsL10n.string("Storage snapshot exceeds its supported size."))
    }
    let rows = try JSONDecoder().decode([StorageRow].self, from: data)
    guard rows.count <= 200,
      rows.allSatisfy({
        $0.key.count <= 4096 && $0.preview.count <= 256 && (0...Int(Int32.max)).contains($0.length)
      })
    else {
      throw InspectorFailure(
        InspectorToolsL10n.string("Storage entries exceed the supported size."))
    }
    storage = rows
    storageLimited = value["truncated"] as? Bool == true
  }

  private func isCurrent(_ lifecycle: UUID) -> Bool {
    active && lifecycleID == lifecycle
  }

  func storageValue(key: String) async throws -> String {
    let result = try await expression("readStorage", arguments: [storageArea, key])
    return result["value"] as? String ?? ""
  }

  func writeStorage(key: String, value: String?) async {
    do {
      _ = try await expression(
        "writeStorage", arguments: [storageArea, key, value as Any? ?? NSNull()])
      try await loadStorage()
      failure = nil
    } catch {
      guard active, !Task.isCancelled, !(error is CancellationError) else { return }
      failure = Self.failureMessage(for: error)
    }
  }

  func writeCookie(_ cookie: Cookie?, name: String, value: String) async {
    guard name.utf8.count <= 4096, value.utf8.count <= 4096, !name.isEmpty else {
      failure = InspectorToolsL10n.string("Cookie name or value exceeds the editor limit.")
      return
    }
    do {
      var params: [String: Any] = [
        "name": name, "value": value, "url": developer.target.url.absoluteString,
      ]
      if let cookie {
        guard cookies.contains(where: { $0.id == cookie.id }), cookie.editable else {
          throw InspectorFailure(
            InspectorToolsL10n.string("This cookie cannot be edited in its current partition."))
        }
        params["path"] = cookie.path
        if cookie.domain.hasPrefix(".") { params["domain"] = cookie.domain }
        for key in ["secure", "httpOnly", "sameSite", "partitionKey"] {
          if let value = cookie.raw[key] { params[key] = value }
        }
        if let expires = cookie.raw["expires"] as? Double, expires.isFinite, expires > 0 {
          params["expires"] = expires
        }
      }
      let result = try await developer.call("Network.setCookie", params: params)
      guard result["success"] as? Bool == true else {
        throw InspectorFailure(InspectorToolsL10n.string("Chromium rejected this cookie."))
      }
      try await loadStorage()
      failure = nil
    } catch {
      guard active, !Task.isCancelled, !(error is CancellationError) else { return }
      failure = Self.failureMessage(for: error)
    }
  }

  func deleteCookie(_ cookie: Cookie) async {
    guard cookies.contains(where: { $0.id == cookie.id }), cookie.editable else { return }
    do {
      var params: [String: Any] = [
        "name": cookie.name, "domain": cookie.domain, "path": cookie.path,
      ]
      if let key = cookie.raw["partitionKey"] { params["partitionKey"] = key }
      _ = try await developer.call("Network.deleteCookies", params: params)
      try await loadStorage()
      failure = nil
    } catch {
      guard active, !Task.isCancelled, !(error is CancellationError) else { return }
      failure = Self.failureMessage(for: error)
    }
  }

  private func expression(_ method: String, arguments: [Any]) async throws -> [String: Any] {
    guard ["storage", "readStorage", "writeStorage"].contains(method) else {
      throw CancellationError()
    }
    let data = try JSONSerialization.data(withJSONObject: arguments)
    let literal = String(data: data, encoding: .utf8)!
    guard active, inspector?.isOpen == true, let origin = developer.target.origin else {
      throw CancellationError()
    }
    let expectedOrigin = String(
      data: try JSONSerialization.data(withJSONObject: [origin]), encoding: .utf8)!
    let expectedGeneration = inspector?.documentGeneration
    guard
      let value = try await developer.evaluate(
        "(()=>{if(location.origin!==\(expectedOrigin)[0])throw Error('The page changed.');return globalThis.__shaarBugReportV1.\(method)(...\(literal));})()"
      ) as? [String: Any]
    else { throw InspectorFailure(InspectorToolsL10n.string("Page storage is unavailable.")) }
    guard active, expectedGeneration == inspector?.documentGeneration else {
      throw CancellationError()
    }
    if let error = value["error"] as? String {
      let bounded = String(error.prefix(256))
      throw InspectorFailure(InspectorToolsL10n.backendError(bounded))
    }
    return value
  }

  static func failureMessage(for error: Error) -> String {
    if let message = (error as? InspectorFailure)?.errorDescription
      ?? (error as? DeveloperModeFailure)?.errorDescription
    {
      return message
    }
    return InspectorToolsL10n.string("The page-tools request could not be completed. Try again.")
  }

  isolated deinit { lease?.cancel() }
}
