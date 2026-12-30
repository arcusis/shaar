// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import InspectorScripts
import Observation

struct InspectorStreamFrame: Identifiable {
  let id: Int
  let raw: String
  let ms: Double
  let sent: Bool
}

@MainActor @Observable
final class InspectorStream: Identifiable {
  static let frameLimit = 500
  static let byteLimit = 2 * 1024 * 1024
  let id: Int
  let kind: String
  let url: String
  private(set) var frames: [InspectorStreamFrame] = []
  private(set) var bytes = 0
  private(set) var parser = AITokenStreamParser()
  private(set) var discarded = 0

  init(id: Int, kind: String, url: String) {
    self.id = id
    self.kind = kind
    self.url = url
  }

  func append(_ raw: String, ms: Double, sent: Bool = false) {
    guard ms.isFinite, ms >= 0 else { return }
    let size = raw.utf8.count
    guard size <= Self.byteLimit else {
      discarded += 1
      return
    }
    while bytes + size > Self.byteLimit || frames.count >= Self.frameLimit {
      bytes -= frames.removeFirst().raw.utf8.count
      discarded += 1
    }
    bytes += size
    frames.append(.init(id: discarded + frames.count, raw: raw, ms: ms, sent: sent))
    if !sent { parser.ingest(raw, elapsedMs: ms) }
  }
}

/// Serialize registration, replacement and removal, including when close races a #39 reply.
/// Keep the identifier until #40 succeeds. Each feature owns only its own registration.
@MainActor
final class InspectorScriptRegistration {
  typealias Call = @MainActor (String, [String: Any]) async throws -> [String: Any]
  private let call: Call
  private let api: String
  private var identifier: String?
  private var installed: String?
  private var desired: String?
  private var revision = 0
  private var worker: Task<Void, Never>?
  private var pause: Task<Void, Never>?
  var receive: ((Any) -> Void)?
  var failed: ((Bool) -> Void)?

  init(owner: UUID, slot: String, call: @escaping Call) {
    self.call = call
    api = "globalThis['__shaarAPI_\(owner.uuidString)']?.\(slot)API"
  }

  func update(_ source: String?) {
    revision += 1
    desired = source
    pause?.cancel()
    guard worker == nil else { return }
    worker = Task { [self] in
      var attempts = 0
      while true {
        let current = revision
        do {
          let value = try await reconcile(revision: current)
          guard current == revision else { continue }
          failed?(false)
          if let value { receive?(value) }
          attempts = 0
          if desired == nil && identifier == nil { break }
        } catch {
          guard current == revision else { continue }
          failed?(true)
          attempts += 1
          if attempts >= 3 { break }
        }
        let wait = Task<Void, Never> { try? await Task.sleep(for: .milliseconds(250)) }
        pause = wait
        await wait.value
        pause = nil
      }
      worker = nil
    }
  }

  func waitForStop() async { await worker?.value }

  private func evaluate(_ expression: String) async throws -> Any? {
    let reply = try await call(
      "Runtime.evaluate", ["expression": expression, "returnByValue": true])
    guard reply["exceptionDetails"] == nil else { throw InspectorFailure.targetUnavailable }
    return (reply["result"] as? [String: Any])?["value"]
  }

  private func reconcile(revision current: Int) async throws -> Any? {
    if let identifier, installed != desired {
      do {
        _ = try await call("Page.removeScriptToEvaluateOnNewDocument", ["identifier": identifier])
        self.identifier = nil
      } catch {
        _ = try? await evaluate("\(api)?.dispose(); true")
        throw error
      }
    }
    if installed != nil && identifier == nil {
      _ = try await evaluate("\(api)?.dispose(); true")
      installed = nil
    }
    guard current == revision, let source = desired else { return nil }
    if identifier == nil {
      let reply = try await call("Page.addScriptToEvaluateOnNewDocument", ["source": source])
      guard let id = reply["identifier"] as? String, !id.isEmpty else {
        throw InspectorFailure.targetUnavailable
      }
      identifier = id
      installed = source
    }
    guard current == revision else { return nil }
    if let value = try await evaluate("\(api)?.read()") { return value }
    guard current == revision else { return nil }
    guard try await evaluate(source) as? Bool == true else {
      throw InspectorFailure.targetUnavailable
    }
    return nil
  }
}

@MainActor @Observable
final class InspectorStreamModel {
  private(set) var origin: String?
  private(set) var rules: [LocalhostMockRule] = []
  private(set) var hits = 0
  private(set) var streams: [InspectorStream] = []
  private(set) var storeFailed = false
  private(set) var mocksFailed = false
  private(set) var streamsFailed = false
  var bypassAll = false { didSet { updateMocks() } }
  var recording = false {
    didSet {
      if recording && !oldValue { clear() }
      updateRecording()
    }
  }
  private let owner = UUID()
  private let store: LocalhostMockStore
  private let mocks: InspectorScriptRegistration
  private let capture: InspectorScriptRegistration

  convenience init(target: SiteControlTarget, connection: InspectorConnection) {
    let store = LocalhostMockStore(
      profileID: target.profileID, isPrivate: connection.contextID != nil)
    self.init(origin: target.origin, store: store) { method, params in
      if let context = connection.contextID {
        return try await connection.runtime.privateDeveloperCall(
          method, params: params,
          tabID: target.tabID.uuidString, windowID: connection.windowID, contextID: context)
      }
      return try await connection.runtime.developerCall(
        method, params: params,
        tabID: target.tabID.uuidString, profileID: target.profileID.uuidString,
        windowID: connection.windowID)
    }
  }

  init(origin: String?, store: LocalhostMockStore, call: @escaping InspectorScriptRegistration.Call)
  {
    self.store = store
    mocks = InspectorScriptRegistration(owner: owner, slot: "mock", call: call)
    capture = InspectorScriptRegistration(owner: owner, slot: "stream", call: call)
    mocks.receive = { [weak self] value in
      if let count = value as? Int, count > 0, count <= 1_000_000 { self?.hits += count }
    }
    capture.receive = { [weak self] value in self?.receive(value) }
    mocks.failed = { [weak self] in self?.mocksFailed = $0 }
    capture.failed = { [weak self] in self?.streamsFailed = $0 }
    documentChanged(origin: origin)
  }

  func documentChanged(origin: String?) {
    streams = []
    hits = 0
    if self.origin != origin {
      recording = false
      self.origin = origin
      rules = []
      storeFailed = false
      if let origin {
        do { rules = try store.load(origin: origin) } catch { storeFailed = true }
      }
    }
    updateMocks()
    updateRecording()
  }

  @discardableResult
  func save(_ newRules: [LocalhostMockRule]) -> Bool {
    guard let origin else { return false }
    do {
      try store.save(newRules, origin: origin)
      rules = newRules
      storeFailed = false
      updateMocks()
      return true
    } catch {
      storeFailed = true
      return false
    }
  }

  private func updateMocks() {
    guard !bypassAll, let origin, rules.contains(where: \.enabled) else {
      mocks.update(nil)
      return
    }
    do {
      mocks.update(try LocalhostMockScript.install(origin: origin, rules: rules, owner: owner))
    } catch {
      mocks.update(nil)
      mocksFailed = true
    }
  }

  private func updateRecording() {
    capture.update(
      recording ? origin.map { InspectorStreamScript.install(origin: $0, owner: owner) } : nil)
  }

  func clear() { streams = [] }

  func receive(_ value: Any) {
    guard recording, let rows = value as? [[String: Any]] else { return }
    for row in rows.prefix(6000) {
      guard let id = row["id"] as? Int, let kind = row["kind"] as? String,
        let url = row["url"] as? String, let raw = row["raw"] as? String,
        let ms = row["ms"] as? Double, ms.isFinite, ms >= 0,
        let sent = row["sent"] as? Bool, url.utf8.count <= 8192, kind.utf8.count <= 32
      else { continue }
      let stream: InspectorStream
      if let found = streams.first(where: { $0.id == id }) {
        stream = found
      } else {
        stream = InspectorStream(id: id, kind: kind, url: url)
        if streams.count == 12 { streams.removeFirst() }
        streams.append(stream)
      }
      stream.append(raw, ms: ms, sent: sent)
    }
  }

  func stop() {
    recording = false
    mocks.update(nil)
    clear()
  }

  isolated deinit {
    mocks.update(nil)
    capture.update(nil)
  }
}
