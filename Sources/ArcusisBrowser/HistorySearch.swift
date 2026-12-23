// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Observation

/// Searches the whole history of a profile in the engine, also what the Library has not loaded.
@MainActor @Observable
final class HistorySearch {
  typealias Answer = Result<[[String: Any]], Error>

  private struct Query: Equatable {
    let text: String
    let profile: UUID
  }

  private var query: Query?
  private var matches: [BrowserHistoryEntry] = []
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var pending: Task<Void, Never>?
  @ObservationIgnored private let delay: Duration
  @ObservationIgnored var onSearch: ((UUID, String, @escaping @MainActor (Answer) -> Void) -> Void)?

  init(delay: Duration = .milliseconds(150)) { self.delay = delay }

  /// Waits until typing pauses, so that a long history is not searched for every letter.
  func search(_ text: String, in profile: UUID) {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return stop() }
    let next = Query(text: text, profile: profile)
    if query != next { matches = [] }
    query = next
    start(next, after: delay)
  }

  /// Asks again after the history changed.
  func repeatSearch(in profile: UUID) {
    guard let query, query.profile == profile else { return }
    start(query, after: .zero)
  }

  func stop() {
    pending?.cancel()
    generation += 1
    query = nil
    matches = []
  }

  func matches(in profile: UUID) -> [BrowserHistoryEntry] {
    query?.profile == profile ? matches : []
  }

  /// The loaded rows that match, with the older ones that only the engine found. Newest first.
  func adding(
    to loaded: [BrowserHistoryEntry], in profile: UUID, for text: String
  ) -> [BrowserHistoryEntry] {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard query == Query(text: text, profile: profile), !matches.isEmpty else { return loaded }
    let known = Set(loaded.map(\.address))
    let older = matches.filter { !known.contains($0.address) }
    return older.isEmpty ? loaded : (loaded + older).sorted { $0.lastVisit > $1.lastVisit }
  }

  private func start(_ query: Query, after delay: Duration) {
    pending?.cancel()
    generation += 1
    let current = generation
    pending = Task { [weak self] in
      do { try await Task.sleep(for: delay) } catch { return }
      self?.onSearch?(query.profile, query.text) { [weak self] answer in
        self?.receive(answer, for: query, generation: current)
      }
    }
  }

  /// If the search fails, the loaded rows still answer it.
  private func receive(_ answer: Answer, for query: Query, generation: Int) {
    guard self.generation == generation else { return }
    let rows = (try? answer.get()) ?? []
    matches = (try? LibraryHistoryRows.parse(profileID: query.profile, rows: rows)) ?? []
  }
}
