// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridge
import Foundation

/// Chromium has one recording per target. Keep the callback and the last close in one place.
@MainActor
final class TabPanelLeaseCenter {
  struct Target: Hashable {
    let tabID: String
    let profileID: String
    let windowID: String
  }

  @MainActor
  final class Lease {
    let target: Target
    fileprivate let id = UUID()
    private let center: TabPanelLeaseCenter

    fileprivate init(_ center: TabPanelLeaseCenter, target: Target) {
      self.center = center
      self.target = target
    }

    /// An explicit agent command can revalidate a recording after a tab moved away and back.
    func ready(revalidate: Bool = false) async throws -> Int {
      try await center.ready(self, revalidate: revalidate)
    }

    var isValid: Bool { center.entries[target]?.receivers[id] != nil }

    func cancel() { center.release(self) }
    isolated deinit { cancel() }
  }

  typealias Receiver = @MainActor (TabPanelEvent) -> Void

  @MainActor private final class Entry {
    var engineID: Int?
    var opening: Task<Void, any Error>?
    var receivers: [UUID: Receiver] = [:]
    // Chromium may replay the console before the open reply supplies the lease ID.
    var pending: [TabPanelEvent] = []
    var console: [TabPanelEvent] = []

    func deliver(_ event: TabPanelEvent) {
      switch event.kind {
      case .consoleCall, .exception, .logEntry:
        if console.count == 300 { console.removeFirst() }
        console.append(event)
      default: break
      }
      for receiver in receivers.values { receiver(event) }
    }
  }

  private let runtime: ARCChromiumRuntime
  private var entries: [Target: Entry] = [:]

  init(runtime: ARCChromiumRuntime) {
    self.runtime = runtime
    runtime.onDevToolsPanelEvent = { [weak self] tabID, profileID, windowID, payload, _ in
      self?.receive(payload, target: Target(tabID: tabID, profileID: profileID, windowID: windowID))
    }
  }

  func subscribe(to target: Target, replayConsole: Bool = false, receive: @escaping Receiver)
    -> Lease
  {
    let lease = Lease(self, target: target)
    let entry = entries[target] ?? Entry()
    entries[target] = entry
    entry.receivers[lease.id] = receive
    if replayConsole {
      for event in entry.console { receive(event) }
    }
    if entry.engineID == nil { open(entry, for: target) }
    return lease
  }

  func documentChanged(tabID: String, profileID: String) {
    for (target, entry) in entries where target.tabID == tabID && target.profileID == profileID {
      entry.console.removeAll()
      entry.pending.removeAll()
    }
  }

  /// A renderer or tab can disappear before the Swift owners release their tokens.
  func invalidate(where matches: (Target) -> Bool) {
    for (target, entry) in entries where matches(target) {
      entries[target] = nil
      entry.receivers.removeAll()
      entry.pending.removeAll()
      if entry.opening == nil { close(entry, for: target) }
    }
  }

  private func ready(_ lease: Lease, revalidate: Bool) async throws -> Int {
    guard let entry = entries[lease.target], entry.receivers[lease.id] != nil else {
      throw CancellationError()
    }
    if revalidate || entry.engineID == nil { open(entry, for: lease.target) }
    try await entry.opening?.value
    guard entry.receivers[lease.id] != nil, let id = entry.engineID else {
      throw CancellationError()
    }
    return id
  }

  private func open(_ entry: Entry, for target: Target) {
    guard entry.opening == nil else { return }
    entry.opening = Task {
      defer {
        entry.opening = nil
        entry.pending.removeAll()
        if entry.receivers.isEmpty { close(entry, for: target) }
      }
      let reply = try await runtime.pageRecordRequest(
        .open, payload: [:], tabID: target.tabID, profileID: target.profileID,
        windowID: target.windowID)
      guard let id = reply["leaseID"] as? Int, id > 0 else {
        throw CocoaError(.coderInvalidValue)
      }
      if entry.engineID != id { entry.console.removeAll() }
      entry.engineID = id
      for event in entry.pending where event.leaseID == id {
        entry.deliver(event)
      }
    }
  }

  private func release(_ lease: Lease) {
    guard let entry = entries[lease.target],
      entry.receivers.removeValue(forKey: lease.id) != nil,
      entry.receivers.isEmpty, entry.opening == nil
    else { return }
    close(entry, for: lease.target)
  }

  private func close(_ entry: Entry, for target: Target) {
    // A late reply after invalidation must never close the replacement recording.
    guard entries[target] == nil || entries[target] === entry else { return }
    entries[target] = nil
    guard let id = entry.engineID else { return }
    runtime.pageRecordRequest(
      .close, payload: ["leaseID": id], tabID: target.tabID,
      profileID: target.profileID, windowID: target.windowID
    ) { _, _ in }
  }

  private func receive(_ payload: Data, target: Target) {
    guard let entry = entries[target], !entry.receivers.isEmpty,
      let event = try? JSONDecoder().decode(TabPanelEvent.self, from: payload)
    else { return }
    if event.leaseID == entry.engineID {
      entry.deliver(event)
    } else if entry.opening != nil {
      if entry.pending.count == 256 { entry.pending.removeFirst() }
      entry.pending.append(event)
    }
  }
}
