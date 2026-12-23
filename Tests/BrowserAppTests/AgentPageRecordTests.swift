// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import Testing

  @testable import ArcusisBrowser

  @Suite struct AgentPageRecordTests {
    private static let start = Date(timeIntervalSince1970: 1_000)

    private static func event(_ id: Int, _ data: String, lease: Int = 1) throws -> AgentPageEvent {
      let json = """
        {"schemaVersion":1,"kind":"panelEvent","eventID":\(id),"leaseID":\(lease),"data":\(data)}
        """
      return try JSONDecoder().decode(AgentPageEvent.self, from: Data(json.utf8))
    }

    private static func record(_ events: [(Int, String)]) throws -> AgentPageRecord {
      var record = AgentPageRecord()
      for (offset, item) in events.enumerated() {
        record.add(
          try event(item.0, item.1), at: start.addingTimeInterval(Double(offset) / 10))
      }
      return record
    }

    private static func messages(
      _ record: AgentPageRecord, after: Int? = nil, limit: Int = 100
    ) -> AgentPageRecord.Part<AgentPageRecord.Message> {
      record.part(of: \.messages, after: after, limit: limit) { _ in true }
    }

    @Test func reportsAboutOtherThingsAreNotRead() {
      #expect(throws: DecodingError.self) { try Self.event(24, #"{"nodeId":4,"value":"x"}"#) }
      #expect(throws: DecodingError.self) { try Self.event(9, #"{"name":"load"}"#) }
    }

    @Test func messagesKeepTheirLevelTextAndPlace() throws {
      let record = try Self.record([
        (1, #"{"level":"log","text":"hello","truncated":false}"#),
        (2, #"{"text":"Uncaught","stack":[{"function":"go","source":"https://a.test/x.js:3"}]}"#),
        (3, #"{"level":"warning","text":"slow","truncated":true}"#),
      ])
      #expect(record.messages.map(\.level) == ["log", "error", "warning"])
      #expect(record.messages.map(\.text) == ["hello", "Uncaught", "slow"])
      #expect(record.messages.map(\.isProblem) == [false, true, true])
      #expect(record.messages.map(\.isCut) == [false, false, true])
      #expect(record.messages[1].stack.first?.source == "https://a.test/x.js:3")
    }

    @Test func eachReaderGetsWhatIsNewToIt() throws {
      var record = try Self.record((1...5).map { (1, #"{"level":"log","text":"\#($0)"}"#) })
      let last = Self.messages(record, limit: 2)
      #expect(last.rows.map(\.text) == ["4", "5"])
      #expect(last.leftOut == 3)
      #expect(last.next == 5)
      #expect(Self.messages(record, after: last.next).rows.isEmpty)

      let first = Self.messages(record, after: 0, limit: 2)
      #expect(first.rows.map(\.text) == ["1", "2"])
      let second = Self.messages(record, after: first.next, limit: 2)
      #expect(second.rows.map(\.text) == ["3", "4"])

      record.add(try Self.event(1, #"{"level":"log","text":"6"}"#))
      #expect(Self.messages(record, after: last.next).rows.map(\.text) == ["6"])
    }

    @Test func aRequestIsFollowedUntilItsEnd() throws {
      let record = try Self.record([
        (4, #"{"requestID":"1.1","url":"https://a.test/data","method":"POST"}"#),
        (4, #"{"requestID":"1.1","requestHeaders":[]}"#),
        (5, #"{"requestID":"1.1","url":"https://a.test/data","status":201,"mimeType":"text/css"}"#),
        (5, #"{"requestID":"1.1","responseHeaders":[]}"#),
        (6, #"{"requestID":"1.1","encodedBytes":1234.0}"#),
      ])
      let request = try #require(record.requests.first)
      #expect(record.requests.count == 1)
      #expect(request.method == "POST")
      #expect(request.status == 201)
      #expect(request.type == "text/css")
      #expect(request.size == 1_234)
      #expect(request.state == .done)
      #expect(request.end == Self.start.addingTimeInterval(0.4))
    }

    @Test func aFailedRequestSaysWhy() throws {
      let record = try Self.record([
        (4, #"{"requestID":"1","url":"https://a.test/","method":"GET"}"#),
        (7, #"{"requestID":"1","text":"net::ERR_FAILED"}"#),
      ])
      #expect(record.requests.map(\.state) == [.failed])
      #expect(record.requests.first?.failure == "net::ERR_FAILED")
    }

    @Test func aRedirectIsTwoRequests() throws {
      let record = try Self.record([
        (4, #"{"requestID":"1","url":"https://a.test/old","method":"GET"}"#),
        (4, #"{"requestID":"1","url":"https://a.test/new","method":"GET"}"#),
        (5, #"{"requestID":"1","status":200}"#),
      ])
      #expect(record.requests.map(\.state) == [.redirected, .pending])
      #expect(record.requests.map(\.status) == [nil, 200])
    }

    @Test func theRequestOfThePageIsListedOnce() throws {
      let record = try Self.record([
        (4, #"{"requestID":"1","url":"https://a.test/","method":"GET"}"#),
        (4, #"{"requestID":"1","url":"https://a.test/#top","method":"GET"}"#),
        (4, #"{"requestID":"navigation-7","url":"https://a.test/#top","method":"GET"}"#),
      ])
      #expect(record.requests.map(\.address) == ["https://a.test/"])
    }

    @Test func aSocketIsARequestToo() throws {
      let record = try Self.record([
        (31, #"{"requestID":"9","url":"wss://a.test/live"}"#),
        (32, #"{"requestID":"9","status":101}"#),
        (35, #"{"requestID":"9"}"#),
      ])
      #expect(record.requests.map(\.status) == [101])
      #expect(record.requests.map(\.state) == [.done])
    }

    @Test func whatIsMissingIsSaidToThoseWhoMissedIt() throws {
      var record = try Self.record([(1, #"{"text":"1"}"#), (11, #"{"count":4}"#)])
      #expect(record.isIncomplete(after: nil))
      #expect(record.isIncomplete(after: 1))
      #expect(!record.isIncomplete(after: record.lastNumber))

      let seen = record.lastNumber
      for number in 0..<AgentPageRecord.capacity + 5 {
        record.add(try Self.event(1, #"{"text":"\#(number)"}"#))
      }
      #expect(record.messages.count == AgentPageRecord.capacity)
      #expect(record.isIncomplete(after: seen))
    }

    @Test func aNewRecordingBringsTheMessagesAgainButNotAsNew() throws {
      var record = try Self.record([
        (1, #"{"text":"old"}"#), (4, #"{"requestID":"1","url":"https://a.test/"}"#),
      ])
      record.caughtUp()
      record.add(try Self.event(1, #"{"text":"old"}"#, lease: 2))
      record.add(try Self.event(1, #"{"text":"of the ended one"}"#, lease: 1))
      record.caughtUp()
      record.add(try Self.event(1, #"{"text":"new"}"#, lease: 2))
      #expect(record.messages.map(\.text) == ["old", "new"])
      #expect(record.messages.map { $0.time == nil } == [true, false])
      #expect(Self.messages(record, after: 2).rows.map(\.text) == ["new"])
      #expect(record.isIncomplete(after: 2))
      #expect(!record.isIncomplete(after: record.lastNumber))
      #expect(record.requests.count == 1)
    }

    @Test func numbersGoOnFromAnEarlierRecord() throws {
      var record = AgentPageRecord(after: AgentPageRecord.Numbers(last: 40, message: 7))
      record.add(try Self.event(1, #"{"text":"old"}"#))
      record.caughtUp()
      record.add(try Self.event(1, #"{"text":"a"}"#))
      #expect(Self.messages(record, after: 40).rows.map(\.number) == [42])
      // Whoever read the last message and none of the requests after it does not get it again.
      #expect(Self.messages(record, after: 7).rows.map(\.text) == ["a"])
      #expect(record.isIncomplete(after: 7))
    }
  }
#endif
