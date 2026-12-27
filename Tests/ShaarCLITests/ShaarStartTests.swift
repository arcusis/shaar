// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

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
      comesBack: @escaping @Sendable () -> Bool = { false }, canOpen: Bool = true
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
          if canOpen, count == answersFrom { listen() }
          return canOpen
        })
      return ShaarConnection(path: path, app: app, patience: .milliseconds(200))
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
    let connection = app.connection()
    let caller = Task { await connection.answer(AgentRequest(.tabList)) }
    while app.openings == 0 { try? await Task.sleep(for: .milliseconds(5)) }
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
    let peer = Task.detached {
      let first = try #require(AgentSocket(connected: accept(listener, nil, nil)))
      var byte: UInt8 = 0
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
    try await peer.value
  }

  @Test func cancellationSendsTheSocketIDAndDiscardsALateReply() async throws {
    let path = FileManager.default.temporaryDirectory
      .appending(path: "s\(UUID().uuidString.prefix(8))/control.sock").path
    let listener = try #require(AgentSocket.listen(at: path))
    defer { close(listener) }
    let session = ShaarSession(ShaarConnection(path: path), timeout: .seconds(5))
    let (started, news) = AsyncStream<Void>.makeStream()
    let peer = Task.detached {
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
    try await peer.value
  }

  @Test func cancellingTheLastSharedCallStopsStartup() async {
    let app = ClosedApp(answersFrom: 100)
    let session = ShaarSession(app.connection())
    let pending = Task { await session.answer(AgentRequest(.tabList)) }
    while app.openings == 0 { try? await Task.sleep(for: .milliseconds(5)) }
    pending.cancel()
    #expect(await pending.value.error?.code == .notRunning)
    #expect(await session.answer(AgentRequest(.status)).error?.code == .notRunning)
    #expect(app.openings == 1)
    await session.close()
  }
}
