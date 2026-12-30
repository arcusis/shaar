// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AgentTestSupport
  import BrowserTestSupport
  import Foundation
  import ShaarAgentProtocol
  import Synchronization
  import Testing

  @testable import ArcusisBrowser
  @testable import ShaarCLI

  /// The tool and the app talk over a real socket.
  @Suite struct AgentServerTests {
    private let path = FileManager.default.temporaryDirectory
      .appending(path: "s\(UUID().uuidString.prefix(8))/control.sock").path

    @Test func legacyRequestHasNoIDAndEndsAtTheFirstAnswer() async throws {
      let server = try #require(
        AgentServer(path: path) { request in
          #expect(request.id == nil)
          return AgentResponse("ok")
        })
      defer { server.stop() }
      let socket = try #require(AgentSocket.connect(to: path))
      defer { socket.close() }
      try #require(await socket.sendAsync(AgentRequest(.status)))
      let line = try #require(await socket.readLineAsync())
      #expect(String(decoding: line, as: UTF8.self) == "{\"result\":\"ok\"}\n")
      #expect(try await socket.readLineAsync() == nil)
    }

    @Test func multiplexesLargeRepliesWhileTheFirstRequestWaits() async throws {
      let (started, ready) = AsyncStream<Void>.makeStream()
      let (release, gate) = AsyncStream<Void>.makeStream()
      let ids = Mutex<Set<UInt64>>([])
      let server = try #require(
        AgentServer(path: path, maxConnections: 1) { request in
          if let id = request.id {
            #expect(ids.withLock { $0.insert(id).inserted })
          }
          if request.method == .wait {
            ready.yield()
            for await _ in release { break }
            return AgentResponse("last")
          }
          return AgentResponse(request.params["value"] ?? .null)
        })
      defer { server.stop() }
      let session = ShaarSession(ShaarConnection(path: path))
      async let first = session.answer(AgentRequest(.wait))
      var events = started.makeAsyncIterator()
      _ = await events.next()
      await withTaskGroup(of: Void.self) { group in
        for index in 0..<32 {
          group.addTask {
            let value = JSONValue.string(
              String(repeating: "\(index)\n", count: index < 4 ? 300_000 : 1))
            let result = await session.answer(AgentRequest(.fill, ["value": value]))
            #expect(result.result == value)
            #expect(result.id == nil)
          }
        }
      }
      #expect(ids.withLock { $0.count } == 33)
      gate.finish()
      #expect(await first == AgentResponse("last"))
      await session.close()
    }

    @Test(arguments: [true, false])
    func cancellingOrTimingOutOnlyStopsOneCall(timeout: Bool) async throws {
      let (events, news) = AsyncStream<String>.makeStream()
      let server = try #require(
        AgentServer(path: path, maxConnections: 1) { request in
          if request.method == .wait {
            news.yield("started")
            try? await Task.sleep(for: .seconds(30))
            news.yield(Task.isCancelled ? "cancelled" : "done")
          }
          return AgentResponse(.string(request.method.rawValue))
        })
      defer { server.stop() }
      let session = ShaarSession(ShaarConnection(path: path), timeout: .seconds(1))
      let pending = Task { await session.answer(AgentRequest(.wait)) }
      var iterator = events.makeAsyncIterator()
      #expect(await iterator.next() == "started")
      #expect(await session.answer(AgentRequest(.status)) == AgentResponse("status"))
      if !timeout { pending.cancel() }
      #expect(await pending.value.error?.code == (timeout ? .timeout : .notRunning))
      #expect(await iterator.next() == "cancelled")
      #expect(await session.answer(AgentRequest(.profiles)) == AgentResponse("profiles"))
      await session.close()
    }

    @Test func reconnectsAfterRestartWithoutReplayingInFlightCommands() async throws {
      let (started, news) = AsyncStream<Void>.makeStream()
      let server = try #require(
        AgentServer(path: path) { _ in
          news.yield()
          try? await Task.sleep(for: .seconds(30))
          return AgentResponse(.null)
        })
      let session = ShaarSession(ShaarConnection(path: path))
      async let click = session.answer(AgentRequest(.click))
      async let upload = session.answer(AgentRequest(.upload))
      var events = started.makeAsyncIterator()
      _ = await events.next()
      _ = await events.next()
      server.stop()
      let next = try #require(
        AgentServer(path: path) { request in
          #expect(request.method == .status)
          return AgentResponse("next")
        })
      #expect(await click.error?.code == .notRunning)
      #expect(await upload.error?.code == .notRunning)
      #expect(await session.answer(AgentRequest(.status)) == AgentResponse("next"))
      next.stop()
      let last = try #require(AgentServer(path: path) { _ in AgentResponse("last") })
      defer { last.stop() }
      #expect(await session.answer(AgentRequest(.status)) == AgentResponse("last"))
      await session.close()
    }

    @Test func shutdownReportsTheReasonToEveryWaiter() async throws {
      let (started, news) = AsyncStream<Void>.makeStream()
      let server = try #require(
        AgentServer(path: path) { _ in
          news.yield()
          try? await Task.sleep(for: .seconds(30))
          return AgentResponse(.null)
        })
      let session = ShaarSession(ShaarConnection(path: path))
      async let first = session.answer(AgentRequest(.wait))
      async let second = session.answer(AgentRequest(.console))
      var events = started.makeAsyncIterator()
      _ = await events.next()
      _ = await events.next()
      server.stop(because: .isSwitchedOff)
      #expect(await first.error == .isSwitchedOff)
      #expect(await second.error == .isSwitchedOff)
      await session.close()
    }

    @Test func rejectsDuplicateInFlightIDsAndCancelsTheOriginal() async throws {
      let (events, news) = AsyncStream<String>.makeStream()
      let server = try #require(
        AgentServer(path: path) { _ in
          news.yield("started")
          try? await Task.sleep(for: .seconds(30))
          news.yield(Task.isCancelled ? "cancelled" : "done")
          return AgentResponse(.null)
        })
      defer { server.stop() }
      let socket = try #require(AgentSocket.connect(to: path))
      defer { socket.close() }
      var request = AgentRequest(.wait)
      request.id = 7
      try #require(await socket.sendAsync(request))
      var iterator = events.makeAsyncIterator()
      #expect(await iterator.next() == "started")
      try #require(await socket.sendAsync(request))
      #expect(await iterator.next() == "cancelled")
      #expect(try await socket.readLineAsync() == nil)
    }

    @Test func rejectsOnlyTheOverflowRequestOnASharedConnection() async throws {
      let (release, gate) = AsyncStream<Void>.makeStream()
      let server = try #require(
        AgentServer(path: path) { request in
          if request.id == 1 {
            for await _ in release { break }
          } else {
            try? await Task.sleep(for: .seconds(30))
          }
          return AgentResponse("done")
        })
      defer { server.stop() }
      let socket = try #require(AgentSocket.connect(to: path))
      defer { socket.close() }
      let overflow = UInt64(AgentServer.maxRequestsPerConnection + 1)
      for id in 1...overflow {
        var request = AgentRequest(.wait)
        request.id = id
        try #require(await socket.sendAsync(request))
      }
      let decoder = JSONDecoder()
      let busy = try decoder.decode(
        AgentResponse.self, from: #require(await socket.readLineAsync()))
      #expect(busy.id == overflow)
      #expect(busy.error?.code == .internalError)
      gate.finish()
      let first = try decoder.decode(
        AgentResponse.self, from: #require(await socket.readLineAsync()))
      #expect(first.id == 1)
      #expect(first.result == "done")
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellationReclaimsASlotWhileBusyRepliesAreBackpressured() async throws {
      let (release, gate) = AsyncStream<Void>.makeStream()
      let (events, news) = AsyncStream<String>.makeStream()
      let large = String(repeating: "x", count: 2_000_000)
      let server = try #require(
        AgentServer(path: path) { request in
          switch request.method {
          case .text: return AgentResponse(.string(large))
          case .status:
            news.yield("replacement")
            return AgentResponse("new")
          default:
            if request.id == 1 {
              news.yield("original")
              // Ignore cancellation until the replacement has been admitted.
              await Task.detached { for await _ in release { break } }.value
              news.yield(Task.isCancelled ? "cancelled" : "done")
            } else {
              try? await Task.sleep(for: .seconds(30))
            }
            return AgentResponse("old")
          }
        })
      defer {
        gate.finish()
        server.stop()
      }
      let socket = try #require(AgentSocket.connect(to: path))
      let receiver = AgentStream(socket)
      defer { receiver.close() }
      func send(_ method: AgentMethod, _ id: UInt64) async throws {
        var request = AgentRequest(method)
        request.id = id
        try #require(await socket.sendAsync(request))
      }
      try await send(.text, 100)
      // Wait for the large reply to fill the socket without consuming any bytes.
      let deadline = ContinuousClock.now + .seconds(10)
      var byte: UInt8 = 0
      while recv(socket.descriptor, &byte, 1, MSG_PEEK) < 0 && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(1))
      }
      try #require(byte == UInt8(ascii: "{"))
      let overflow = UInt64(AgentServer.maxRequestsPerConnection + 1)
      for id in 1...overflow { try await send(.wait, id) }
      var iterator = events.makeAsyncIterator()
      #expect(await iterator.next() == "original")
      try #require(await socket.sendAsync(AgentCancellation(1)))
      try await send(.status, 1)
      #expect(await iterator.next() == "replacement")
      gate.finish()
      #expect(await iterator.next() == "cancelled")
      let decoder = JSONDecoder()
      func response() async throws -> AgentResponse {
        let line = try #require(await receiver.readLine(initial: true))
        return try decoder.decode(AgentResponse.self, from: line)
      }
      #expect(try await response().result?.stringValue == large)
      let busy = try await response()
      #expect(busy.id == overflow && busy.error?.code == .internalError)
      let replacement = try await response()
      #expect(replacement.id == 1 && replacement.result == "new")
    }

    @Test func partialRequestsOnManyConnectionsLeaveOthersResponsive() async throws {
      let server = try #require(
        AgentServer(path: path) { request in AgentResponse(.string(request.method.rawValue)) })
      defer { server.stop() }
      var idle: [AgentSocket] = []
      defer { for socket in idle { socket.close() } }
      for _ in 0..<40 {
        let socket = try #require(AgentSocket.connect(to: path))
        idle.append(socket)
        var byte = UInt8(ascii: "{")
        try #require(write(socket.descriptor, &byte, 1) == 1)
      }
      let session = ShaarSession(ShaarConnection(path: path), timeout: .seconds(10))
      await withTaskGroup(of: Void.self) { group in
        for tab in 0..<24 {
          group.addTask {
            let request = AgentRequest(.text, ["tab": .string("tab-\(tab)")])
            #expect(await session.answer(request) == AgentResponse("text"))
          }
        }
      }
      await session.close()
    }

    @Test func parallelTabTransportBenchmark() async throws {
      let server = try #require(
        AgentServer(path: path, maxConnections: 1) { request in
          AgentResponse(request.params["tab"] ?? .null)
        })
      defer { server.stop() }
      let session = ShaarSession(ShaarConnection(path: path), timeout: .seconds(10))
      let samples = try await withThrowingTaskGroup(of: [Duration].self) { group in
        for tab in 0..<24 {
          group.addTask {
            let value = JSONValue.string("tab-\(tab)")
            let request = AgentRequest(.text, ["tab": value])
            var samples: [Duration] = []
            for i in 0..<110 {
              let start = ContinuousClock.now
              let reply = await session.answer(request)
              let elapsed = start.duration(to: .now)
              try #require(reply.result == value)
              if i >= 10 { samples.append(elapsed) }
            }
            return samples
          }
        }
        var durations: [Duration] = []
        for try await batch in group { durations += batch }
        return durations.sorted()
      }
      await session.close()
      let p99 = samples[(samples.count * 99 / 100) - 1]
      print("24 tabs, \(samples.count) round trips, p99 \(p99)")
      if ProcessInfo.processInfo.environment["SPEEDUP_BENCHMARK"] == "1" {
        #expect(p99 < .milliseconds(5))
      }
    }

    @Test func encodingFailuresLeaveOtherRequestsAlone() async throws {
      let (started, news) = AsyncStream<Void>.makeStream()
      let (release, gate) = AsyncStream<Void>.makeStream()
      let server = try #require(
        AgentServer(path: path, maxConnections: 1) { request in
          if request.method == .wait {
            news.yield()
            for await _ in release { break }
            return AgentResponse("done")
          }
          return AgentResponse(.double(.infinity))
        })
      defer { server.stop() }
      let session = ShaarSession(ShaarConnection(path: path), timeout: .seconds(5))
      async let pending = session.answer(AgentRequest(.wait))
      var events = started.makeAsyncIterator()
      _ = await events.next()
      let invalid = AgentRequest(.fill, ["value": .double(.nan)])
      #expect(await session.answer(invalid).error?.code == .invalidRequest)
      #expect(await session.answer(AgentRequest(.status)).error?.code == .internalError)
      gate.finish()
      #expect(await pending == AgentResponse("done"))
      await session.close()
    }

    @Test func invalidMethodEchoesTheID() async throws {
      let server = try #require(AgentServer(path: path) { _ in AgentResponse(.null) })
      defer { server.stop() }
      let socket = try #require(AgentSocket.connect(to: path))
      defer { socket.close() }
      let request: JSONValue = ["id": 99, "method": "dance", "params": [:]]
      try #require(await socket.sendAsync(request))
      let line = try #require(await socket.readLineAsync())
      let response = try JSONDecoder().decode(AgentResponse.self, from: line)
      #expect(response.id == 99)
      #expect(response.error?.code == .invalidRequest)
    }

    @Test func answersSeveralAtTheSameTime() async throws {
      let server = try #require(
        AgentServer(path: path) { request in
          if request.method == .wait { try? await Task.sleep(for: .seconds(600)) }
          return AgentResponse(.string(request.method.rawValue))
        })
      let connection = ShaarConnection(path: path)
      let slow = Task { await connection.answer(AgentRequest(.wait)) }
      let answers = await withTaskGroup(of: String?.self) { group in
        for method in [AgentMethod.back, .forward, .reload] {
          group.addTask { await connection.answer(AgentRequest(method)).result?.stringValue }
        }
        return await group.reduce(into: Set()) { $0.insert($1) }
      }
      #expect(answers == ["back", "forward", "reload"])
      slow.cancel()
      #expect(await slow.value.error?.code == .notRunning)
      server.stop()
    }

    @Test func cancellationRacingAnAnswerLeavesOtherConnectionsUsable() async throws {
      let (requests, received) = AsyncStream<Void>.makeStream()
      let server = try #require(
        AgentServer(path: path) { request in
          if request.method == .wait { received.yield() }
          return AgentResponse(.string(request.method.rawValue))
        })
      defer { server.stop() }
      let connection = ShaarConnection(path: path)
      var events = requests.makeAsyncIterator()
      for _ in 0..<32 {
        let pending = Task { await connection.answer(AgentRequest(.wait)) }
        _ = await events.next()
        async let other = connection.answer(AgentRequest(.status))
        pending.cancel()
        _ = await pending.value
        #expect(await other == AgentResponse("status"))
      }
    }

    @Test func stopsWorkThatNobodyWaitsFor() async throws {
      let (events, news) = AsyncStream<String>.makeStream()
      let server = try #require(
        AgentServer(path: path) { _ in
          news.yield("started")
          try? await Task.sleep(for: .seconds(600))
          news.yield(Task.isCancelled ? "cancelled" : "done")
          return AgentResponse(.null)
        })
      let caller = Task { [path] in await ShaarConnection(path: path).answer(AgentRequest(.wait)) }
      var iterator = events.makeAsyncIterator()
      #expect(await iterator.next() == "started")
      caller.cancel()
      #expect(await iterator.next() == "cancelled")
      server.stop()
    }

    @Test func theEndStopsWhatIsRunning() async throws {
      let (events, news) = AsyncStream<String>.makeStream()
      let server = try #require(
        AgentServer(path: path) { _ in
          news.yield("started")
          try? await Task.sleep(for: .seconds(600))
          news.yield(Task.isCancelled ? "cancelled" : "done")
          return AgentResponse(.null)
        })
      async let answer = ShaarConnection(path: path).answer(AgentRequest(.wait))
      var iterator = events.makeAsyncIterator()
      #expect(await iterator.next() == "started")
      server.stop()
      #expect(await iterator.next() == "cancelled")
      #expect(await answer.error?.code == .notRunning)
    }

    @Test func whoWaitsAtTheEndIsToldTheReason() async throws {
      let (events, news) = AsyncStream<Void>.makeStream()
      let server = try #require(
        AgentServer(path: path) { _ in
          news.yield()
          try? await Task.sleep(for: .seconds(600))
          return AgentResponse(.null)
        })
      async let answer = ShaarConnection(path: path).answer(AgentRequest(.wait))
      var iterator = events.makeAsyncIterator()
      _ = await iterator.next()
      server.stop(because: .isSwitchedOff)
      #expect(await answer.error == .isSwitchedOff)
    }

    @Test func theNextOneCanListenAtOnce() throws {
      for _ in 0..<50 {
        let server = try #require(AgentServer(path: path) { _ in AgentResponse(.null) })
        server.stop()
        #expect(!FileManager.default.fileExists(atPath: path))
      }
    }

    @Test func oneThatHasEndedLeavesThePlaceToTheNextOne() async throws {
      var ended = AgentServer(path: path) { _ in AgentResponse(.null) }
      ended?.stop()
      let next = try #require(AgentServer(path: path) { _ in AgentResponse(.string("next")) })
      ended?.stop()
      ended = nil
      let answer = await ShaarConnection(path: path).answer(AgentRequest(.status))
      #expect(answer.result?.stringValue == "next")
      next.stop()
    }

    @Test func whoWasThereBeforeTheEndCanAskNothingMore() async throws {
      let asked = Mutex(false)
      let server = try #require(
        AgentServer(path: path) { request in
          if request.method == .tabClose { asked.withLock { $0 = true } }
          return AgentResponse(.null)
        })
      let early = try #require(AgentSocket.connect(to: path))
      // Once this is answered, the earlier one has been taken as well.
      #expect(await ShaarConnection(path: path).answer(AgentRequest(.status)).error == nil)
      server.stop()
      _ = try await early.sendAsync(AgentRequest(.tabClose))
      #expect(try await early.readLineAsync() == nil)
      #expect(!asked.withLock { $0 })
      early.close()
    }

    @Test func refusesWhatItDoesNotUnderstand() async throws {
      let server = try #require(AgentServer(path: path) { _ in AgentResponse(.null) })
      let socket = try #require(AgentSocket.connect(to: path))
      #expect(try await socket.sendAsync(["method": "dance"]))
      let line = try #require(await socket.readLineAsync())
      let response = try JSONDecoder().decode(AgentResponse.self, from: line)
      #expect(response.error?.code == .invalidRequest)
      socket.close()
      server.stop()
    }

    @Test func closesOverflowConnectionsAtTheConnectionCap() async throws {
      #expect(AgentServer.maxConnections == 64)
      #expect(AgentServer.socketTimeoutSeconds == 60)
      let (events, news) = AsyncStream<String>.makeStream()
      let server = try #require(
        AgentServer(path: path, maxConnections: 2) { request in
          if request.method == .wait {
            news.yield("started")
            try? await Task.sleep(for: .seconds(600))
            news.yield("ended")
          }
          return AgentResponse(.string(request.method.rawValue))
        })
      defer { server.stop() }
      let first = try #require(AgentSocket.connect(to: path))
      let second = try #require(AgentSocket.connect(to: path))
      var firstClosed = false
      defer {
        if !firstClosed { first.close() }
        second.close()
      }
      #expect(try await first.sendAsync(AgentRequest(.wait)))
      #expect(try await second.sendAsync(AgentRequest(.wait)))
      var iterator = events.makeAsyncIterator()
      #expect(await iterator.next() == "started")
      #expect(await iterator.next() == "started")

      // A third connection exceeds the cap and is closed immediately by the server.
      let overflow = await ShaarConnection(path: path).answer(AgentRequest(.status))
      #expect(overflow.error?.code == .notRunning)

      // Releasing a slot allows subsequent requests to succeed.
      firstClosed = true
      first.close()
      #expect(await iterator.next() == "ended")
      var recovered: String?
      for _ in 0..<20 {
        recovered =
          await ShaarConnection(path: path).answer(AgentRequest(.status)).result?.stringValue
        if recovered != nil { break }
        try? await Task.sleep(for: .milliseconds(10))
      }
      #expect(recovered == "status")
    }
  }

  @MainActor
  @Suite struct AgentControlTests {
    private let path = FileManager.default.temporaryDirectory
      .appending(path: "s\(UUID().uuidString.prefix(8))/control.sock").path

    @Test func theSwitchDecides() async throws {
      let settings = try TemporaryDefaults()
      defer { settings.remove() }
      let defaults = settings.defaults
      let inUse = AgentTabUse()
      let control = AgentControl(path: path, defaults: defaults, inUse: inUse)
      #expect(!control.isOn)
      control.start(AgentServiceTests.service())
      #expect(!control.isListening)

      control.isOn = true
      #expect(control.isListening)
      let answer = await ShaarConnection(path: path).answer(AgentRequest(.status))
      #expect(answer.result?["app"] == "Shaar")
      let other = AgentControl(path: path, defaults: defaults, inUse: AgentTabUse())
      other.start(AgentServiceTests.service())
      #expect(other.isOn && !other.isListening)

      control.end()
      #expect(defaults.object(forKey: AgentStart.quit) == nil)
      control.start(AgentServiceTests.service())
      inUse.mark(UUID(), by: "Helper")
      control.end()
      #expect(AgentStart.isLeftClosed(since: defaults.object(forKey: AgentStart.quit) as? Date))
      #expect(!control.isListening)
      #expect(inUse.names.isEmpty)
      #expect(
        await ShaarConnection(path: path).answer(AgentRequest(.status)).error?.code == .notRunning)
      other.start(AgentServiceTests.service())
      #expect(defaults.object(forKey: AgentStart.quit) == nil)
      other.end()
    }

    @Test(arguments: [(updating: true, restarting: false), (updating: false, restarting: true)])
    func anUpdateOrARestartIsNoQuitByTheUser(updating: Bool, restarting: Bool) throws {
      let name = "AgentControlTests.\(UUID().uuidString)"
      let defaults = try #require(UserDefaults(suiteName: name))
      defer { defaults.removePersistentDomain(forName: name) }
      let inUse = AgentTabUse()
      inUse.mark(UUID(), by: "Helper")
      let control = AgentControl(path: path, defaults: defaults, inUse: inUse)
      control.end(updating: updating, restarting: restarting)
      #expect(defaults.object(forKey: AgentStart.quit) == nil)
      #expect((defaults.object(forKey: AgentStart.update) != nil) == updating)
      control.start(AgentServiceTests.service())
      #expect(defaults.object(forKey: AgentStart.update) == nil)
    }
  }
#endif
