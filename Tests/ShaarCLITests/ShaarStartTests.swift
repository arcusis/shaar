// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AgentTestSupport
import Foundation
import ShaarAgentProtocol
import Synchronization
import Testing

@testable import ShaarCLI

@Suite struct ShaarStartTests {
  /// An app that does not run yet. It answers from the given opening on.
  private final class ClosedApp: Sendable {
    let path = FileManager.default.temporaryDirectory
      .appending(path: "s\(UUID().uuidString.prefix(8))/control.sock").path
    private let answersFrom: Int
    private let opened = Mutex(0)

    init(answersFrom: Int = 1) { self.answersFrom = answersFrom }

    var openings: Int { opened.withLock { $0 } }

    func connection(
      letsAgentsIn: Bool = true, isLeftClosed: Bool = false,
      comesBack: @escaping @Sendable () -> Bool = { false }, canOpen: Bool = true,
      patience: Duration = .milliseconds(200), onOpen: @escaping @Sendable () -> Void = {}
    ) -> ShaarConnection {
      let app = ShaarApp(
        letsAgentsIn: { letsAgentsIn },
        isLeftClosed: { isLeftClosed },
        comesBack: comesBack,
        open: { [self] in
          let count = opened.withLock {
            $0 += 1
            return $0
          }
          onOpen()
          if canOpen, count == answersFrom { listen() }
          return canOpen
        })
      return ShaarConnection(path: path, app: app, patience: patience)
    }

    func listen() {
      guard let listener = AgentSocket.listen(at: path) else { return }
      Thread.detachNewThread {
        while let caller = AgentSocket(connected: accept(listener, nil, nil)) {
          let request = caller.readLine().flatMap {
            try? JSONDecoder().decode(AgentRequest.self, from: $0)
          }
          _ = caller.send(AgentResponse(.string(request?.method.rawValue ?? "")))
          caller.close()
        }
      }
    }
  }

  @Test func opensShaarOnceAndThenAsks() async {
    let app = ClosedApp()
    let connection = app.connection()
    #expect(await connection.answer(AgentRequest(.tabList)) == AgentResponse("tabList"))
    #expect(await connection.answer(AgentRequest(.profiles)) == AgentResponse("profiles"))
    #expect(app.openings == 1)
  }

  @Test func opensShaarAgainIfItWasJustQuitting() async {
    let app = ClosedApp(answersFrom: 2)
    #expect(await app.connection().answer(AgentRequest(.tabList)) == AgentResponse("tabList"))
    #expect(app.openings == 2)
  }

  @Test(arguments: [AgentMethod.tabList, .status])
  func opensNothingWhileAIControlIsOff(method: AgentMethod) async {
    let app = ClosedApp()
    let error = await app.connection(letsAgentsIn: false).answer(AgentRequest(method)).error
    #expect(error?.code == .switchedOff)
    #expect(error?.message.contains("Settings > AI Agents") == true)
    #expect(app.openings == 0)
  }

  @Test(arguments: [AgentMethod.tabList, .status])
  func leavesShaarClosedAfterAQuitByTheUser(method: AgentMethod) async {
    let app = ClosedApp()
    let error = await app.connection(isLeftClosed: true).answer(AgentRequest(method)).error
    #expect(error?.code == .notRunning)
    #expect(error?.message.hasPrefix("The user has quit Shaar.") == true)
    #expect(app.openings == 0)
  }

  @Test func waitsForShaarToComeBackAfterAnUpdate() async {
    let app = ClosedApp()
    let answer = Task { await app.connection(comesBack: { true }).answer(AgentRequest(.tabList)) }
    try? await Task.sleep(for: .milliseconds(50))
    app.listen()
    #expect(await answer.value == AgentResponse("tabList"))
    #expect(app.openings == 0)
  }

  @Test func opensShaarIfAnUpdateDoesNotBringItBack() async {
    let app = ClosedApp()
    let isUpdating = Mutex(true)
    let connection = app.connection(comesBack: {
      isUpdating.withLock { value in
        defer { value = false }
        return value
      }
    })
    #expect(await connection.answer(AgentRequest(.tabList)) == AgentResponse("tabList"))
    #expect(app.openings == 1)
  }

  @Test func anUpdateIsWaitedForLessThanAMinute() {
    #expect(AgentStart.comesBack(since: .now - 40))
    #expect(!AgentStart.comesBack(since: .now - 50))
    #expect(!AgentStart.comesBack(since: nil))
  }

  @Test func aNoteFromTheFutureCountsAsNone() {
    #expect(!AgentStart.isLeftClosed(since: .now + 60))
    #expect(!AgentStart.comesBack(since: .now + 60))
  }

  @Test func aQuitHoldsForTenMinutes() {
    #expect(AgentStart.isLeftClosed(since: .now))
    #expect(AgentStart.isLeftClosed(since: .now - 590))
    #expect(!AgentStart.isLeftClosed(since: .now - 610))
    #expect(!AgentStart.isLeftClosed(since: nil))
  }

  @Test func theStatusOnlyReports() async {
    let app = ClosedApp()
    #expect(await app.connection().answer(AgentRequest(.status)).error?.code == .notRunning)
    #expect(app.openings == 0)
  }

  @Test func saysThatShaarCouldNotBeOpened() async {
    let app = ClosedApp()
    let error = await app.connection(canOpen: false).answer(AgentRequest(.tabList)).error
    #expect(error?.code == .notRunning && error?.message.contains("could not be opened") == true)
    #expect(app.openings == 1)
  }

  @Test func givesUpOnAShaarThatNeverAnswers() async {
    let app = ClosedApp(answersFrom: 100)
    let error = await app.connection().answer(AgentRequest(.tabList)).error
    #expect(error?.code == .notRunning && error?.message.contains("does not answer yet") == true)
    #expect(app.openings == 4)
  }

  @Test func whoHangsUpOpensNothingMore() async {
    let app = ClosedApp(answersFrom: 100)
    let (openings, opened) = AsyncStream<Void>.makeStream()
    let connection = app.connection(patience: .seconds(15)) { opened.yield() }
    let caller = Task { await connection.answer(AgentRequest(.tabList)) }
    for await _ in openings { break }
    caller.cancel()
    _ = await caller.value
    #expect(app.openings == 1)
  }

  @Test func retriesAnIncompleteFrameOnAFreshSocket() async throws {
    let path = FileManager.default.temporaryDirectory
      .appending(path: "s\(UUID().uuidString.prefix(8))/control.sock").path
    let listener = try #require(AgentSocket.listen(at: path))
    defer { close(listener) }
    let session = ShaarSession(ShaarConnection(path: path), timeout: .seconds(10))
    let value = JSONValue.string(String(repeating: "a", count: 4_000_000))
    async let peer: Void = AgentSocket.runBlocking(
      timeout: .seconds(15), operation: "ShaarStartTests.retriesAnIncompleteFrameOnAFreshSocket"
    ) {
      var firstReady = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
      try #require(poll(&firstReady, 1, 10_000) == 1)
      let first = try #require(AgentSocket(connected: accept(listener, nil, nil)))
      var byte: UInt8 = 0
      var readable = pollfd(fd: first.descriptor, events: Int16(POLLIN), revents: 0)
      try #require(poll(&readable, 1, 10_000) == 1)
      let count = read(first.descriptor, &byte, 1)
      first.close()
      try #require(count == 1)
      var ready = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
      try #require(poll(&ready, 1, 10_000) == 1)
      let second = try #require(AgentSocket(connected: accept(listener, nil, nil)))
      defer { second.close() }
      let line = try #require(second.readLine())
      let request = try JSONDecoder().decode(AgentRequest.self, from: line)
      #expect(request.params["value"] == value)
      var reply = AgentResponse("done")
      reply.id = request.id
      try #require(second.send(reply))
    }
    #expect(await session.answer(AgentRequest(.fill, ["value": value])) == AgentResponse("done"))
    await session.close()
    try await peer
  }

  @Test func cancellationSendsTheSocketIDAndDiscardsALateReply() async throws {
    let path = FileManager.default.temporaryDirectory
      .appending(path: "s\(UUID().uuidString.prefix(8))/control.sock").path
    let listener = try #require(AgentSocket.listen(at: path))
    defer { close(listener) }
    let session = ShaarSession(ShaarConnection(path: path), timeout: .seconds(5))
    let (started, news) = AsyncStream<Void>.makeStream()
    async let peer: Void = AgentSocket.runBlocking(
      timeout: .seconds(15),
      operation: "ShaarStartTests.cancellationSendsTheSocketIDAndDiscardsALateReply"
    ) {
      var ready = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
      try #require(poll(&ready, 1, 10_000) == 1)
      let socket = try #require(AgentSocket(connected: accept(listener, nil, nil)))
      defer { socket.close() }
      let decoder = JSONDecoder()
      let first = try decoder.decode(AgentRequest.self, from: #require(socket.readLine()))
      let id = try #require(first.id)
      news.yield()
      let cancel = try decoder.decode(AgentCancellation.self, from: #require(socket.readLine()))
      #expect(cancel.cancel == id)
      let next = try decoder.decode(AgentRequest.self, from: #require(socket.readLine()))
      #expect(next.id != id)
      var reply = AgentResponse("late")
      reply.id = id
      try #require(socket.send(reply))
      reply = AgentResponse("fresh")
      reply.id = next.id
      try #require(socket.send(reply))
    }
    let first = Task { await session.answer(AgentRequest(.wait)) }
    var events = started.makeAsyncIterator()
    _ = await events.next()
    first.cancel()
    #expect(await first.value.error?.code == .notRunning)
    #expect(await session.answer(AgentRequest(.status)) == AgentResponse("fresh"))
    await session.close()
    try await peer
  }

  @Test(.timeLimit(.minutes(1)))
  func cancellationOvertakesQueuedRequestsAtTheNextFrameBoundary() async throws {
    let path = ClosedApp().path
    let listener = try #require(AgentSocket.listen(at: path))
    defer { close(listener) }
    let session = ShaarSession(ShaarConnection(path: path), timeout: .seconds(10))
    let first = Task { await session.answer(AgentRequest(.wait)) }
    let descriptor: Int32 = await withCheckedContinuation { continuation in
      Thread.detachNewThread {
        var ready = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        continuation.resume(
          returning: poll(&ready, 1, 10_000) == 1 ? accept(listener, nil, nil) : -1)
      }
    }
    let socket = try #require(AgentSocket(connected: descriptor))
    let peer = AgentStream(socket, timeout: .seconds(10))
    defer { peer.close() }
    let decoder = JSONDecoder()
    func request() async throws -> AgentRequest {
      let line = try #require(await peer.readLine(initial: true))
      return try decoder.decode(AgentRequest.self, from: line)
    }
    let id = try #require(try await request().id)
    let value = JSONValue.string(String(repeating: "a", count: 2_000_000))
    async let large = session.answer(AgentRequest(.fill, ["value": value]))
    // Leave the second frame partly written, then queue more work behind it.
    let deadline = ContinuousClock.now + .seconds(10)
    var byte: UInt8 = 0
    while recv(descriptor, &byte, 1, MSG_PEEK) < 0 && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(1))
    }
    try #require(byte == UInt8(ascii: "{"))
    async let next = session.answer(AgentRequest(.status))
    try await Task.sleep(for: .milliseconds(20))
    first.cancel()
    #expect(await first.value.error?.code == .notRunning)
    let fill = try await request()
    #expect(fill.params["value"] == value)
    let line = try #require(await peer.readLine(initial: true))
    #expect(try decoder.decode(AgentCancellation.self, from: line).cancel == id)
    let status = try await request()
    #expect(status.method == .status)
    for call in [fill, status] {
      var response = AgentResponse("ok")
      response.id = call.id
      #expect(await peer.send(response) == .sent)
    }
    #expect(await large == AgentResponse("ok"))
    #expect(await next == AgentResponse("ok"))
    await session.close()
  }

  @Test func standardOutputDrainsLargeLinesInOrder() async throws {
    let pipe = Pipe()
    let writer = CLIWriter(pipe.fileHandleForWriting)
    let first = Data((String(repeating: "a", count: 1_000_000) + "\n").utf8)
    let last = Data("last\n".utf8)
    writer.send(first)
    writer.send(last)
    // A synchronous send would never reach the reader.
    let drain = Task {
      await writer.drain()
      try pipe.fileHandleForWriting.close()
    }
    let data: Data = await withCheckedContinuation { continuation in
      Thread.detachNewThread {
        continuation.resume(returning: pipe.fileHandleForReading.readDataToEndOfFile())
      }
    }
    try await drain.value
    #expect(data == first + last)
  }

  @Test func brokenOutputStopsOnceAndDiscardsLaterWrites() async throws {
    var ends: [Int32] = [-1, -1]
    try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0)
    defer { close(ends[0]) }
    var enabled: Int32 = 1
    try #require(setsockopt(ends[0], SOL_SOCKET, SO_NOSIGPIPE, &enabled, 4) == 0)
    close(ends[1])
    let errors = Mutex(0)
    let writer = CLIWriter(FileHandle(fileDescriptor: ends[0])) { errors.withLock { $0 += 1 } }
    writer.send(Data("first\n".utf8))
    writer.send(Data("last\n".utf8))
    await writer.drain()
    #expect(errors.withLock { $0 } == 1)
  }

  @Test func cancellingTheLastSharedCallStopsStartup() async {
    let app = ClosedApp(answersFrom: 100)
    let (openings, opened) = AsyncStream<Void>.makeStream()
    let connection = app.connection(patience: .seconds(15)) { opened.yield() }
    let session = ShaarSession(connection)
    let pending = Task { await session.answer(AgentRequest(.tabList)) }
    for await _ in openings { break }
    pending.cancel()
    #expect(await pending.value.error?.code == .notRunning)
    #expect(await session.answer(AgentRequest(.status)).error?.code == .notRunning)
    #expect(app.openings == 1)
    await session.close()
  }
}
