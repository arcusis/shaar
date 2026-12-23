// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation

  /// One thing after the other for each key. Different keys do not wait for each other.
  @MainActor
  final class AgentTurns<Key: Hashable & Sendable> {
    private struct Waiter {
      let id: UUID
      let begin: CheckedContinuation<Void, any Error>
    }

    /// Who waits. A key without an entry is free.
    private var waiting: [Key: [Waiter]] = [:]

    func run<Value: Sendable>(
      _ key: Key, _ work: @MainActor () async throws -> Value
    ) async throws -> Value {
      try await waitForTurn(key)
      defer { passOn(key) }
      try Task.checkCancellation()
      return try await work()
    }

    /// Fails at once if the caller gives up.
    private func waitForTurn(_ key: Key) async throws {
      guard waiting[key] != nil else {
        waiting[key] = []
        return
      }
      let id = UUID()
      try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { begin in
          waiting[key, default: []].append(Waiter(id: id, begin: begin))
        }
      } onCancel: {
        Task { @MainActor in self.leave(key, id) }
      }
    }

    private func passOn(_ key: Key) {
      guard var line = waiting[key], !line.isEmpty else {
        waiting[key] = nil
        return
      }
      let next = line.removeFirst()
      waiting[key] = line
      next.begin.resume()
    }

    private func leave(_ key: Key, _ id: UUID) {
      guard let place = waiting[key]?.firstIndex(where: { $0.id == id }) else { return }
      waiting[key]?.remove(at: place).begin.resume(throwing: CancellationError())
    }
  }
#endif
