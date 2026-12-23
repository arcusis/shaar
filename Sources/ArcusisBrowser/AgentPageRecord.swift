// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation

  /// What a page wrote to its console and what it asked the network for, oldest first. Every entry
  /// has a number that only grows, so that each agent can ask for what is new to it.
  struct AgentPageRecord {
    protocol Entry { var number: Int { get } }

    struct Message: Entry {
      let number: Int
      /// None for what the console held before the recording: the engine does not say when it was.
      let time: Date?
      let level: String
      let text: String
      let stack: [AgentPageEvent.Details.Frame]
      let isCut: Bool

      var isProblem: Bool { ["error", "assert", "warning"].contains(level) }
    }

    struct Request: Entry {
      enum State: String { case pending, done, failed, redirected }

      let number: Int
      let engineID: String
      let start: Date
      let address: String
      var method: String
      var state = State.pending
      var end: Date?
      var status: Int?
      var type: String?
      var size: Int?
      var failure: String?
    }

    /// A part of the entries, and the number to ask on from.
    struct Part<Row: Entry> {
      let rows: [Row]
      let next: Int
      let leftOut: Int
    }

    /// Where a recording ended. The next one of the same tab goes on from there.
    struct Numbers {
      var last = 0
      /// The number of the newest message.
      var message = 0
    }

    static let capacity = 1_000

    private(set) var messages: [Message] = []
    private(set) var requests: [Request] = []
    private(set) var numbers: Numbers
    /// Something with a number up to this one is missing.
    private var gap = 0
    private var leaseID = 0
    /// Whether the tab was never recorded before.
    private var isFirst: Bool
    /// The engine still reports what the console held before.
    private(set) var isCatchingUp = false
    private var earlierNumber: Int?

    var lastNumber: Int { numbers.last }

    /// Goes on from the numbers of an earlier recording of the same tab, if there was one.
    init(after earlier: Numbers? = nil) {
      numbers = earlier ?? Numbers()
      isFirst = earlier == nil
    }

    func isIncomplete(after number: Int?) -> Bool {
      (number ?? 0) < gap || isCatchingUp && !isFirst
    }

    mutating func add(_ event: AgentPageEvent, at time: Date = Date()) {
      begin(event.leaseID)
      guard event.leaseID == leaseID else { return }
      let details = event.details
      switch event.kind {
      case .consoleCall, .logEntry: addMessage(details, level: details.level ?? "log", at: time)
      case .exception: addMessage(details, level: "error", at: time)
      case .request, .socketOpened: addRequest(details, at: time)
      case .response, .socketAnswered:
        change(details.requestID) {
          $0.status = details.status.map { Int($0) } ?? $0.status
          $0.type = details.mimeType ?? $0.type
        }
      case .finished: end(details, as: .done, at: time)
      case .failed: end(details, as: .failed, at: time)
      case .socketClosed: end(details, as: .done, at: time)
      case .dropped: gap = newNumber()
      }
    }

    /// A new recording begins with everything the console of the page still holds. After an earlier
    /// one it all gets the number of the last message, so that it is not new to those who know that
    /// one. The last number of all would not do: requests go on after it.
    mutating func begin(_ leaseID: Int) {
      guard leaseID > self.leaseID else { return }
      if self.leaseID > 0 { isFirst = false }
      self.leaseID = leaseID
      isCatchingUp = true
      earlierNumber = isFirst ? nil : numbers.message
      messages = []
    }

    /// From here on everything is new. What happened between two recordings is missing.
    mutating func caughtUp() {
      guard isCatchingUp else { return }
      isCatchingUp = false
      if !isFirst { gap = newNumber() }
    }

    private mutating func newNumber() -> Int {
      numbers.last += 1
      return numbers.last
    }

    private mutating func addMessage(
      _ details: AgentPageEvent.Details, level: String, at time: Date
    ) {
      let number = isCatchingUp ? earlierNumber ?? newNumber() : newNumber()
      numbers.message = number
      messages.append(
        Message(
          number: number,
          time: isCatchingUp ? nil : time, level: level, text: details.text ?? "",
          stack: details.stack ?? [], isCut: details.truncated ?? false))
      forgetOldest(of: \.messages)
    }

    private mutating func addRequest(_ details: AgentPageEvent.Details, at time: Date) {
      // Without an address it only adds the headers of a request that is known.
      guard let id = details.requestID, let address = details.url else { return }
      if let known = requests.last(where: { $0.engineID == id }) {
        // The engine reports the request of a page a second time when the page is there.
        guard !known.isFor(address) else { return }
        change(id) {
          $0.state = .redirected
          $0.end = time
        }
      } else if id.hasPrefix("navigation-"),
        requests.suffix(50).contains(where: { $0.isFor(address) })
      {
        return
      }
      requests.append(
        Request(
          number: newNumber(), engineID: id, start: time, address: address,
          method: details.method ?? "GET"))
      forgetOldest(of: \.requests)
    }

    private mutating func end(
      _ details: AgentPageEvent.Details, as state: Request.State, at time: Date
    ) {
      change(details.requestID) {
        $0.state = state
        $0.end = time
        $0.size = details.encodedBytes.map { Int($0) } ?? $0.size
        $0.failure = details.text
      }
    }

    private mutating func change(_ engineID: String?, _ body: (inout Request) -> Void) {
      guard let index = requests.lastIndex(where: { $0.engineID == engineID }) else { return }
      body(&requests[index])
    }

    private mutating func forgetOldest<Row: Entry>(of rows: WritableKeyPath<Self, [Row]>) {
      guard self[keyPath: rows].count > Self.capacity else { return }
      gap = max(gap, self[keyPath: rows].removeFirst().number)
    }

    /// Without `after` the last ones, with it the first ones that follow.
    func part<Row: Entry>(
      of rows: KeyPath<Self, [Row]>, after: Int?, limit: Int, where matches: (Row) -> Bool
    ) -> Part<Row> {
      let found = self[keyPath: rows].filter { $0.number > after ?? -1 && matches($0) }
      let shown = after == nil ? found.suffix(limit) : found.prefix(limit)
      let leftOut = found.count - shown.count
      let next = after != nil && leftOut > 0 ? shown.last?.number : nil
      return Part(rows: Array(shown), next: next ?? max(lastNumber, after ?? 0), leftOut: leftOut)
    }
  }

  extension AgentPageRecord.Request {
    /// The part after `#` never goes to the server, and the engine does not always report it.
    static func withoutFragment(_ address: String) -> Substring {
      address.prefix { $0 != "#" }
    }

    func isFor(_ other: String) -> Bool {
      Self.withoutFragment(address) == Self.withoutFragment(other)
    }
  }
#endif
