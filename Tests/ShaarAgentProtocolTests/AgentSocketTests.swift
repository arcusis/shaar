// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import ShaarAgentProtocol

@Suite struct AgentSocketTests {
  private let folder = FileManager.default.temporaryDirectory
    .appending(path: "s\(UUID().uuidString.prefix(8))")
  private var path: String { folder.appending(path: "control.sock").path }

  @Test func aCallerWhoHasGoneIsNotTaken() {
    var ends: [Int32] = [-1, -1]
    #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0)
    #expect(AgentSocket(connected: ends[0]) != nil)
    close(ends[1])
    #expect(AgentSocket(connected: ends[0]) == nil)
    close(ends[0])
  }

  @Test func onlyTheUserCanEnterTheFolder() throws {
    let listener = try #require(AgentSocket.listen(at: path))
    defer { close(listener) }
    let facts = try FileManager.default.attributesOfItem(atPath: folder.path)
    #expect(facts[.posixPermissions] as? Int == 0o700)
  }

  @Test func onlyOneCanListen() throws {
    let listener = try #require(AgentSocket.listen(at: path))
    #expect(AgentSocket.listen(at: path) == nil)
    close(listener)
    // What a Shaar that ended has left behind is no obstacle.
    let next = try #require(AgentSocket.listen(at: path))
    close(next)
  }

  @Test func nobodyIsThere() {
    #expect(AgentSocket.connect(to: path) == nil)
    #expect(AgentSocket.connect(to: String(repeating: "a", count: 200)) == nil)
    #expect(AgentSocket.listen(at: "/" + String(repeating: "a", count: 200)) == nil)
  }

  @Test func saysWhyThereIsNoConnection() throws {
    #expect(throws: POSIXError(.ENOENT)) { try AgentSocket.open(path) }
    let listener = try #require(AgentSocket.listen(at: path))
    defer { close(listener) }
    try AgentSocket.open(path).close()
    // Like a sandbox, this lets nobody in.
    chmod(path, 0)
    #expect(throws: POSIXError(.EACCES)) { try AgentSocket.open(path) }
  }

  @Test func passesOnOneLineAfterTheOther() throws {
    let (here, there) = try pair()
    defer { here.close() }
    let request = AgentRequest(.fill, ["value": "two\nlines"], agent: "Test")
    #expect(here.send(request))
    let line = try #require(there.readLine())
    #expect(try JSONDecoder().decode(AgentRequest.self, from: line) == request)
    there.close()
    #expect(here.readLine() == nil)
    #expect(!here.send(request))
  }

  @Test func keepsCoalescedFramesAndDropsOnlyTheTruncatedTail() throws {
    let (here, there) = try pair()
    defer { there.close() }
    let bytes = Data("1\n22\n333".utf8)
    try #require(
      bytes.withUnsafeBytes { write(here.descriptor, $0.baseAddress, $0.count) } == bytes.count)
    here.close()
    #expect(there.readLine() == Data("1\n".utf8))
    #expect(there.readLine() == Data("22\n".utf8))
    #expect(there.readLine() == nil)
    #expect(there.readLine() == nil)
  }

  @Test func theLineLimitIncludesTheNewlineAndFailureEndsTheStream() throws {
    let (here, there) = try pair()
    defer { there.close() }
    #expect(!here.send(1234, limit: 4))
    #expect(here.send(123, limit: 4))
    #expect(here.send(1234))
    #expect(here.send(5))
    here.close()
    #expect(there.readLine(limit: 4) == Data("123\n".utf8))
    #expect(there.readLine(limit: 4) == nil)
    #expect(there.readLine() == nil)
  }

  @Test func bufferedTailCannotBypassASmallerLimit() throws {
    let (here, there) = try pair()
    defer {
      here.close()
      there.close()
    }
    let bytes = Data("1\n2222\n3\n".utf8)
    try #require(
      bytes.withUnsafeBytes { write(here.descriptor, $0.baseAddress, $0.count) } == bytes.count)
    #expect(there.readLine() == Data("1\n".utf8))
    #expect(there.hasBufferedInput)
    #expect(there.readLine(limit: 4) == nil)
    #expect(there.readLine() == nil)
  }

  @Test func framesCrossTheScratchBufferBoundary() async throws {
    let (here, there) = try pair()
    defer {
      here.close()
      there.close()
    }
    #expect(fcntl(there.descriptor, F_GETFD) & FD_CLOEXEC != 0)
    let sizes = [8188, 8189, 8190, 16382, 1]
    let sender = Task.detached {
      for size in sizes { #expect(here.send(String(repeating: "x", count: size))) }
    }
    for size in sizes {
      let line = try #require(there.readLine(limit: size + 3))
      #expect(try JSONDecoder().decode(String.self, from: line).count == size)
    }
    await sender.value
  }

  @Test func lateCancellationAndRepeatedCloseCannotTouchAReusedDescriptor() throws {
    let (here, there) = try pair()
    defer {
      here.close()
      there.close()
    }
    // Reserve a high descriptor so unrelated test activity will not take it between calls.
    let number = fcntl(here.descriptor, F_DUPFD, 128)
    try #require(number >= 0)
    let old = try #require(AgentSocket(connected: number))
    DispatchQueue.concurrentPerform(iterations: 8) { _ in old.close() }
    let replacement = fcntl(here.descriptor, F_DUPFD, number)
    defer { close(replacement) }
    try #require(replacement == number)
    old.hangUp()
    old.close()
    #expect(fcntl(replacement, F_GETFD) >= 0)
    #expect(!old.send(1))
    #expect(here.send(2))
    #expect(there.readLine() == Data("2\n".utf8))
  }

  @Test func takesLongMessages() async throws {
    let (here, there) = try pair()
    let text = String(repeating: "a", count: 3_000_000)
    async let line = Task.detached { there.readLine() }.value
    #expect(here.send(AgentResponse(.string(text))))
    let response = try JSONDecoder().decode(AgentResponse.self, from: #require(await line))
    #expect(response.result?.stringValue == text)
    here.close()
    there.close()
  }

  @Test func theTwoCopiesOfShaarHaveTheirOwnPlace() throws {
    let normal = try #require(AgentSocket.path())
    #expect(normal != AgentSocket.path(isPreview: true))
    #expect(normal.hasSuffix("/shaar/control.sock"))
  }

  private func pair() throws -> (AgentSocket, AgentSocket) {
    var ends: [Int32] = [0, 0]
    try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0)
    return (
      try #require(AgentSocket(connected: ends[0])), try #require(AgentSocket(connected: ends[1]))
    )
  }
}
