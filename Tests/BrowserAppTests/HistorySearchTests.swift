// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct HistorySearchTests {
  private typealias Reply = @MainActor (HistorySearch.Answer) -> Void
  private typealias Requests = AsyncStream<(String, Reply)>.Iterator

  private func row(_ name: String, visited: Int) -> [String: Any] {
    ["u": "https://example.com/\(name)", "t": name, "n": 1, "v": [visited]]
  }

  /// Hands out each request of the search as it arrives.
  private func requests(of search: HistorySearch) -> Requests {
    let (stream, continuation) = AsyncStream.makeStream(of: (String, Reply).self)
    search.onSearch = { _, text, reply in continuation.yield((text, reply)) }
    return stream.makeAsyncIterator()
  }

  private func next(_ requests: inout Requests) async throws -> (String, Reply) {
    let request = await requests.next(isolation: #isolation)
    return try #require(request)
  }

  @Test func searchAddsPagesThatAreNotLoadedAndListsEachPageOnce() async throws {
    let search = HistorySearch(delay: .zero)
    let profile = UUID()
    var asked = requests(of: search)
    let loaded = try LibraryHistoryRows.parse(
      profileID: profile, rows: [row("invoice-new", visited: 3000)])

    search.search("  invoice ", in: profile)
    let (text, reply) = try await next(&asked)
    #expect(text == "invoice")
    #expect(search.adding(to: loaded, in: profile, for: "invoice") == loaded)
    reply(.success([row("invoice-new", visited: 3000), row("invoice-old", visited: 1000)]))

    #expect(
      search.adding(to: loaded, in: profile, for: "invoice").map(\.title)
        == ["invoice-new", "invoice-old"])
    #expect(search.adding(to: loaded, in: UUID(), for: "invoice") == loaded)
    #expect(search.adding(to: loaded, in: profile, for: "other") == loaded)
    search.stop()
    #expect(search.matches(in: profile).isEmpty)
  }

  @Test func lateAnswerToAnEarlierSearchIsIgnored() async throws {
    let search = HistorySearch(delay: .zero)
    let profile = UUID()
    var asked = requests(of: search)
    search.search("alpha", in: profile)
    let (_, first) = try await next(&asked)
    search.search("beta", in: profile)
    let (_, second) = try await next(&asked)
    second(.success([row("beta", visited: 1000)]))
    first(.success([row("alpha", visited: 2000)]))
    #expect(search.matches(in: profile).map(\.title) == ["beta"])
    search.search("gamma", in: profile)
    #expect(search.matches(in: profile).isEmpty)
  }

  @Test func changedHistoryRepeatsTheSearchOfItsProfile() async throws {
    let model = BrowserLibraryModel()
    let profile = UUID()
    var asked = requests(of: model.historySearch)
    model.historySearch.search("page", in: profile)
    let (_, reply) = try await next(&asked)
    reply(.success([row("page", visited: 1000)]))
    #expect(model.historyEntry("https://example.com/page", profile: profile)?.title == "page")

    model.refresh(UUID(), section: .history)
    model.refresh(profile, section: .history)
    let (text, again) = try await next(&asked)
    #expect(text == "page")
    again(.failure(LibraryDataError.invalidHistory))
    #expect(model.historyEntry("https://example.com/page", profile: profile) == nil)
  }

  @Test func loadMoreEndsAtTheMostAddressesThatTheEngineLists() {
    let model = BrowserLibraryModel()
    let profile = UUID()
    var limits: [Int] = []
    model.onLoad = { _, limit, done in
      limits.append(limit)
      done(.success((0..<limit).map { self.row("\($0)", visited: 1000 + $0) }))
    }
    model.refresh(profile, section: .history)
    for _ in 0..<6 { model.loadMoreHistory(profile) }
    #expect(limits == [500, 1000, 2000, 4000, 5000])
    #expect(!model.hasMoreHistory(profile))
  }
}
