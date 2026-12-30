// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import InspectorScripts
import Observation

@MainActor @Observable
final class InspectorStorageCockpitModel {
  typealias Request = InspectorStorageCockpitScript.Request

  enum Page: Equatable {
    case databases
    case stores(String)
    case records(String, String, Int)
    case services
    case entries(String, Int)

    var request: Request {
      switch self {
      case .databases: .init(operation: "databases")
      case .stores(let db): .init(operation: "stores", name: db)
      case .records(let db, let store, let offset):
        .init(operation: "records", name: db, store: store, offset: offset)
      case .services: .init(operation: "services")
      case .entries(let cache, let offset): .init(operation: "entries", name: cache, offset: offset)
      }
    }

    var parent: Page? {
      switch self {
      case .databases, .services: nil
      case .stores: .databases
      case .records(let db, _, _): .stores(db)
      case .entries: .services
      }
    }

    func shifted(forward: Bool) -> Page? {
      let size = InspectorStorageCockpitScript.pageSize
      let offset = request.offset + (forward ? size : -size)
      guard (0...Int(UInt32.max)).contains(offset) else { return nil }
      switch self {
      case .records(let db, let store, _): return .records(db, store, offset)
      case .entries(let name, _): return .entries(name, offset)
      default: return nil
      }
    }
  }

  enum Action: Equatable {
    case clearStore, deleteDatabase, deleteCache
    case deleteEntry(String)
    case clearOrigin
    case update(String)
    case skipWaiting(String)
    case unregister(String)

    var title: String {
      switch self {
      case .clearStore: InspectorToolsL10n.string("Clear Store")
      case .deleteDatabase: InspectorToolsL10n.string("Delete Database")
      case .deleteCache: InspectorToolsL10n.string("Delete Cache")
      case .deleteEntry: InspectorToolsL10n.string("Delete")
      case .clearOrigin: InspectorToolsL10n.string("Clear Origin Storage")
      case .update: InspectorToolsL10n.string("Update")
      case .skipWaiting: InspectorToolsL10n.string("Skip Waiting")
      case .unregister: InspectorToolsL10n.string("Unregister")
      }
    }

    func operation(on page: Page) -> (request: Request, destination: Page)? {
      switch (self, page) {
      case (.clearStore, .records(let db, let store, _)):
        (.init(operation: "clearStore", name: db, store: store), .records(db, store, 0))
      case (.deleteDatabase, .stores(let db)):
        (.init(operation: "deleteDatabase", name: db), .databases)
      case (.deleteCache, .entries(let name, _)):
        (.init(operation: "deleteCache", name: name), .services)
      case (.deleteEntry(let url), .entries(let name, _)):
        (.init(operation: "deleteEntry", name: name, item: url), page)
      case (.clearOrigin, .services), (.clearOrigin, .entries):
        (.init(operation: "clearOrigin"), .services)
      case (.clearOrigin, _): (.init(operation: "clearOrigin"), .databases)
      case (.update(let scope), .services): (.init(operation: "update", item: scope), page)
      case (.skipWaiting(let scope), .services):
        (.init(operation: "skipWaiting", item: scope), page)
      case (.unregister(let scope), .services): (.init(operation: "unregister", item: scope), page)
      default: nil
      }
    }
  }

  struct Worker: Decodable {
    let scope: String
    let installing: String?
    let waiting: String?
    let active: String?
  }

  struct Row: Decodable {
    let key: String
    let preview: String
    let deletable: Bool?
  }

  struct Snapshot: Decodable {
    let document: Double
    let names: [String]
    let workers: [Worker]
    let rows: [Row]
    let more: Bool
    let limited: Bool?
    let workersLimited: Bool?
    let cachesUnavailable: Bool?
    let workersUnavailable: Bool?

    static func decode(_ json: String) throws -> Self {
      let data = Data(json.utf8)
      guard data.count <= 1_048_576 else { throw Failure.limit }
      struct Response: Decodable { let error: Failure? }
      let decoder = JSONDecoder()
      if let failure = try decoder.decode(Response.self, from: data).error { throw failure }
      let value = try decoder.decode(Self.self, from: data)
      guard value.document.isFinite, value.names.count <= 200, value.workers.count <= 200,
        value.names.allSatisfy({ $0.utf16.count <= 4096 }),
        value.workers.allSatisfy({ worker in
          [worker.scope, worker.installing, worker.waiting, worker.active]
            .allSatisfy { ($0?.utf16.count ?? 0) <= 8192 }
        }),
        value.rows.count <= InspectorStorageCockpitScript.pageSize,
        value.rows.allSatisfy({ $0.key.utf16.count <= 8192 && $0.preview.utf16.count <= 2048 })
      else { throw Failure.limit }
      return value
    }
  }

  enum Failure: String, Decodable, LocalizedError {
    case changed, blocked, partial, limit, failed

    var errorDescription: String? {
      switch self {
      case .changed: InspectorToolsL10n.string("The page changed. Try again.")
      case .blocked:
        InspectorToolsL10n.string(
          "Database deletion is pending. Close open connections, then refresh.")
      case .partial:
        InspectorToolsL10n.string("Some storage could not be cleared. Refresh to check.")
      case .limit: InspectorToolsL10n.string("Storage snapshot exceeds its supported size.")
      case .failed:
        InspectorToolsL10n.string("The page-tools request could not be completed. Try again.")
      }
    }
  }

  private(set) var page: Page
  private(set) var snapshot: Snapshot?
  private(set) var busy = false
  private(set) var message: String?
  private(set) var pending: Action?
  let origin: String?
  private let current: () -> Bool
  private let evaluate: (String) async throws -> Any?
  private let reload: () async throws -> Void

  init(
    tools: InspectorPageToolsModel, page: Page,
    evaluate: ((String) async throws -> Any?)? = nil,
    reload: (() async throws -> Void)? = nil
  ) {
    self.page = page
    let target = tools.developer.target
    origin = target.origin
    let generation = tools.inspector?.documentGeneration
    let revision = tools.developer.documentGeneration
    let lifecycle = tools.lifecycleID
    current = { [weak tools] in
      guard let tools, tools.active, tools.lifecycleID == lifecycle, tools.tool == .storage,
        let inspector = tools.inspector, inspector.isOpen, inspector.target == target,
        tools.developer.target == target, inspector.documentGeneration == generation,
        tools.developer.documentGeneration == revision
      else { return false }
      return !Task.isCancelled
    }
    self.evaluate = evaluate ?? tools.developer.evaluate
    self.reload =
      reload ?? { [weak tools] in
        guard let engine = tools?.inspector?.engine else { throw Failure.failed }
        // Engine-73 exposes a force reload, not a persistent CDP bypass switch.
        try await engine.perform(.hardReload, for: target)
      }
  }

  func load(_ destination: Page) async {
    await run(destination: destination)
  }

  func request(_ action: Action) {
    guard !busy, snapshot != nil, current(), action.operation(on: page) != nil else { return }
    pending = action
  }

  func cancel() { pending = nil }

  func confirm() async {
    guard let pending else { return }
    cancel()
    await execute(pending)
  }

  func performWorkerAction(_ action: Action) async {
    switch action {
    case .update, .skipWaiting, .unregister: await execute(action)
    default: return
    }
  }

  private func execute(_ action: Action) async {
    guard snapshot != nil, let operation = action.operation(on: page) else { return }
    await run(destination: operation.destination, mutation: operation.request)
  }

  func bypass() async {
    guard current(), !busy, origin != nil, page == .services else { return }
    busy = true
    defer { busy = false }
    do { try await reload() } catch { if current() { message = Failure.failed.errorDescription } }
  }

  private func fetch(_ request: Request) async throws -> Snapshot {
    guard current() else { throw CancellationError() }
    guard let origin else { throw Failure.failed }
    let script = try InspectorStorageCockpitScript.expression(
      request, origin: origin, document: snapshot?.document)
    let value = try await evaluate(script)
    guard current() else { throw CancellationError() }
    guard let json = value as? String else { throw Failure.failed }
    let response = try Snapshot.decode(json)
    if let snapshot, snapshot.document != response.document { throw Failure.changed }
    return response
  }

  private func run(destination: Page, mutation: Request? = nil) async {
    guard !busy, current() else { return }
    busy = true
    cancel()
    message = nil
    defer { busy = false }
    do {
      if let mutation { _ = try await fetch(mutation) }
      let response = try await fetch(destination.request)
      snapshot = response
      page = destination
      if mutation?.operation == "skipWaiting" {
        message = InspectorToolsL10n.string("Request sent. The worker must handle SKIP_WAITING.")
      }
    } catch {
      guard current(), !(error is CancellationError) else { return }
      if mutation != nil || error as? Failure == .changed { snapshot = nil }
      message = ((error as? Failure) ?? .failed).errorDescription
    }
  }
}
