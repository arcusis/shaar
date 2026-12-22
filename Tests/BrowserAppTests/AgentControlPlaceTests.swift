// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Foundation
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  @Suite struct AgentControlPlaceTests {
    /// A new folder with a short name, because the path of a socket has to be short.
    private final class Folder {
      let url: URL

      init() throws {
        let name = "sh-" + UUID().uuidString.prefix(8).lowercased()
        url = URL(fileURLWithPath: "/private/tmp/\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
      }

      deinit { try? FileManager.default.removeItem(at: url) }

      subscript(_ path: String) -> URL { url.appendingPathComponent(path) }

      func kind(of path: String) -> mode_t? {
        var file = stat()
        return lstat(self[path].path, &file) == 0 ? file.st_mode & S_IFMT : nil
      }

      func permissions(of path: String) -> mode_t? {
        var file = stat()
        return lstat(self[path].path, &file) == 0 ? file.st_mode & 0o777 : nil
      }

      func open(_ socket: String, endpoint: String? = nil) throws -> AgentControlPlace {
        try AgentControlPlace.open(
          socketURL: self[socket], endpointFileURL: endpoint.map { self[$0] }, channel: .stable,
          backlog: 1)
      }
    }

    private func leave(_ place: AgentControlPlace) {
      Darwin.close(place.listener)
      place.leave()
    }

    // MARK: - Opening and leaving

    @Test func onlyTheUserCanOpenThePlace() throws {
      let folder = try Folder()
      let place = try folder.open("a/sock/ctl.sock", endpoint: "b/ai/endpoint.json")
      #expect(folder.permissions(of: "a/sock") == 0o700)
      #expect(folder.permissions(of: "b/ai") == 0o700)
      #expect(folder.permissions(of: "a/sock/ctl.sock") == 0o600)
      #expect(folder.permissions(of: "a/sock/ipc.lock") == 0o600)
      #expect(folder.permissions(of: "b/ai/endpoint.json") == 0o600)
      #expect(place.socketPath == folder["a/sock/ctl.sock"].path)

      let descriptor = try AgentEndpointDiscovery.readDescriptor(at: folder["b/ai/endpoint.json"])
      #expect(descriptor.pid == getpid())
      #expect(descriptor.socketPath == place.socketPath)
      #expect(descriptor.channel == AgentReleaseChannel.stable.rawValue)

      leave(place)
      #expect(folder.kind(of: "a/sock/ctl.sock") == nil)
      #expect(folder.kind(of: "b/ai/endpoint.json") == nil)
    }

    @Test func aSecondShaarIsRefusedAndChangesNothing() throws {
      let folder = try Folder()
      let place = try folder.open("s/ctl.sock", endpoint: "e/endpoint.json")
      let before = try Data(contentsOf: folder["e/endpoint.json"])
      #expect(throws: AgentControlPlaceError.lockFileBusy) {
        try folder.open("s/ctl.sock", endpoint: "e/endpoint.json")
      }
      #expect(folder.kind(of: "s/ctl.sock") == S_IFSOCK)
      #expect(try Data(contentsOf: folder["e/endpoint.json"]) == before)
      leave(place)
      leave(try folder.open("s/ctl.sock"))
    }

    /// A child process that is just being started has a copy of every open file for a moment.
    @Test func thePlaceIsFreeAlthoughAChildStillHasACopy() throws {
      let folder = try Folder()
      let place = try folder.open("s/ctl.sock")
      let copy = fcntl(place.lock, F_DUPFD_CLOEXEC, 0)
      try #require(copy >= 0)
      defer { Darwin.close(copy) }
      leave(place)
      leave(try folder.open("s/ctl.sock"))
    }

    @Test func aFailedStartLeavesNothingBehind() throws {
      let folder = try Folder()
      try FileManager.default.createDirectory(
        at: folder["e/endpoint.json/full"], withIntermediateDirectories: true)
      #expect(throws: AgentControlPlaceError.self) {
        try folder.open("s/ctl.sock", endpoint: "e/endpoint.json")
      }
      let left = try FileManager.default.contentsOfDirectory(atPath: folder["s"].path)
      #expect(left == ["ipc.lock"])
      #expect(
        try FileManager.default.contentsOfDirectory(atPath: folder["e"].path) == ["endpoint.json"])
      leave(try folder.open("s/ctl.sock"))
    }

    @Test func leavingTouchesNoFileOfAnotherProgram() throws {
      let folder = try Folder()
      let place = try folder.open("s/ctl.sock", endpoint: "e/endpoint.json")
      try FileManager.default.removeItem(at: folder["s/ctl.sock"])
      try Data("other".utf8).write(to: folder["s/ctl.sock"])
      try FileManager.default.removeItem(at: folder["e/endpoint.json"])
      #expect(mkfifo(folder["e/endpoint.json"].path, 0o600) == 0)
      leave(place)
      #expect(folder.kind(of: "s/ctl.sock") == S_IFREG)
      #expect(folder.kind(of: "e/endpoint.json") == S_IFIFO)
    }

    /// Written again by somebody else, even with the same text, it is not ours any more.
    @Test func leavingTouchesNoCopyOfTheFileWithTheAddress() throws {
      let folder = try Folder()
      let place = try folder.open("s/ctl.sock", endpoint: "e/endpoint.json")
      let file = folder["e/endpoint.json"]
      let text = try Data(contentsOf: file)
      try FileManager.default.moveItem(at: file, to: folder["old"])
      try text.write(to: file)
      leave(place)
      #expect(try Data(contentsOf: file) == text)
    }

    // MARK: - Places somebody prepared

    @Test(arguments: ["link/ctl.sock", "link/s/ctl.sock", "link/../s/ctl.sock"])
    func aFolderBehindALinkIsRefused(socket: String) throws {
      let folder = try Folder()
      try FileManager.default.createDirectory(
        at: folder["real/deep"], withIntermediateDirectories: true)
      try FileManager.default.createSymbolicLink(
        at: folder["link"], withDestinationURL: folder["real/deep"])
      #expect {
        try AgentControlPlace.open(
          socketURL: URL(fileURLWithPath: "\(folder.url.path)/\(socket)"), endpointFileURL: nil,
          channel: .stable, backlog: 1)
      } throws: { error in
        guard case AgentControlPlaceError.directorySymlinkOrNotDirectory = error else {
          return false
        }
        return true
      }
      #expect(
        try FileManager.default.contentsOfDirectory(atPath: folder["real/deep"].path).isEmpty)
      #expect(folder.kind(of: "real/s") == nil)
    }

    @Test func aLinkInThePlaceOfTheSocketIsReplacedAndNotFollowed() throws {
      let folder = try Folder()
      try FileManager.default.createDirectory(at: folder["s"], withIntermediateDirectories: true)
      try Data("text".utf8).write(to: folder["text"])
      try FileManager.default.createSymbolicLink(
        at: folder["s/ctl.sock"], withDestinationURL: folder["text"])
      let place = try folder.open("s/ctl.sock")
      #expect(folder.kind(of: "s/ctl.sock") == S_IFSOCK)
      #expect(try Data(contentsOf: folder["text"]) == Data("text".utf8))
      leave(place)
    }

    @Test func aLinkInThePlaceOfTheLockIsRefused() throws {
      let folder = try Folder()
      try FileManager.default.createDirectory(at: folder["s"], withIntermediateDirectories: true)
      try Data("text".utf8).write(to: folder["text"])
      try FileManager.default.createSymbolicLink(
        at: folder["s/ipc.lock"], withDestinationURL: folder["text"])
      #expect(throws: AgentControlPlaceError.lockFileOpenFailed(errno: ELOOP)) {
        try folder.open("s/ctl.sock")
      }
    }

    @Test func aPathThatIsTooLongIsRefused() {
      let path = "/private/tmp/".padding(toLength: 104, withPad: "a", startingAt: 0)
      #expect(throws: AgentControlPlaceError.socketPathTooLong(byteCount: 104, maxBytes: 103)) {
        try AgentControlPlace.open(
          socketURL: URL(fileURLWithPath: path), endpointFileURL: nil, channel: .stable, backlog: 1)
      }
    }

    // MARK: - Connections from the program that started Shaar

    @Test func inheritedConnectionsAreLetGoAndFilesStay() throws {
      var pair: [Int32] = [-1, -1]
      var other: [Int32] = [-1, -1]
      var pipe: [Int32] = [-1, -1]
      try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
      try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &other) == 0)
      try #require(Darwin.pipe(&pipe) == 0)
      defer { for descriptor in pair + [other[1]] + pipe { Darwin.close(descriptor) } }
      let open = try #require(InheritedConnections.openDescriptors())
      #expect(Set(pair + other + pipe).isSubset(of: open))

      #expect(InheritedConnections.letGo(of: [pair[0], other[0], pipe[0]], standard: [pair[0]]))

      var file = stat()
      #expect(fstat(pair[0], &file) == 0)
      #expect(file.st_mode & S_IFMT == S_IFCHR)
      var byte: UInt8 = 0
      #expect(
        recv(pair[1], &byte, 1, MSG_DONTWAIT) == 0, "the other end is told that nobody is there")
      #expect(recv(other[1], &byte, 1, MSG_DONTWAIT) == 0)
      #expect(fstat(pipe[0], &file) == 0)
      #expect(file.st_mode & S_IFMT == S_IFIFO)
    }

    /// Answers like the system, but with these open files and nothing else.
    private func calls(listing descriptors: [Int32]) -> InheritedConnections.SystemCalls {
      var calls = InheritedConnections.SystemCalls()
      calls.listOpenFiles = { list, size in
        let entry = MemoryLayout<proc_fdinfo>.stride
        guard let list else { return Int32(descriptors.count * entry) }
        let files = descriptors.map { proc_fdinfo(proc_fd: $0, proc_fdtype: 0) }
          .prefix(Int(size) / entry)
        files.withUnsafeBytes { list.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        return Int32(files.count * entry)
      }
      return calls
    }

    /// Two connections that Shaar has to let go of. The other ends show whether it did.
    private func withTwoConnections(
      _ body: (_ ours: [Int32], _ others: [Int32]) throws -> Void
    ) throws {
      var first: [Int32] = [-1, -1]
      var second: [Int32] = [-1, -1]
      try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &first) == 0)
      defer { Darwin.close(first[1]) }
      try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &second) == 0)
      defer { Darwin.close(second[1]) }
      try body([first[0], second[0]], [first[1], second[1]])
    }

    private func isLetGo(_ otherEnd: Int32) -> Bool {
      var byte: UInt8 = 0
      return recv(otherEnd, &byte, 1, MSG_DONTWAIT) == 0
    }

    @MainActor @Test func shaarKnowsThatAllConnectionsAreGone() throws {
      try withTwoConnections { ours, others in
        InheritedConnections.letGo(calls: calls(listing: ours))
        #expect(InheritedConnections.areGone)
        #expect(others.allSatisfy(isLetGo))
      }
    }

    @MainActor @Test func aListThatFailsIsNotAnEmptyOne() {
      var calls = InheritedConnections.SystemCalls()
      calls.listOpenFiles = { _, _ in -1 }
      InheritedConnections.letGo(calls: calls)
      #expect(!InheritedConnections.areGone)

      calls.listOpenFiles = { list, _ in list == nil ? 64 : 0 }
      #expect(InheritedConnections.openDescriptors(calls: calls) == nil)
      calls.listOpenFiles = { list, size in list == nil ? 64 : size }
      #expect(InheritedConnections.openDescriptors(calls: calls) == nil, "some may be missing")
    }

    @MainActor @Test func aFileShaarCannotLookAtMayBeAConnection() throws {
      try withTwoConnections { ours, others in
        defer { Darwin.close(ours[0]) }
        var calls = calls(listing: ours)
        calls.look = { descriptor, file in
          guard descriptor == ours[0] else { return fstat(descriptor, &file) }
          errno = EIO
          return -1
        }
        InheritedConnections.letGo(calls: calls)
        #expect(!InheritedConnections.areGone)
        #expect(others.map(isLetGo) == [false, true], "the second one is let go of all the same")
      }
    }

    @Test func aNumberThatIsNotInUseIsNoConnection() {
      #expect(InheritedConnections.letGo(of: [Int32.max]))
    }

    @Test func aStandardConnectionThatCannotBeReplacedIsReported() throws {
      try withTwoConnections { ours, others in
        defer { Darwin.close(ours[0]) }
        var calls = InheritedConnections.SystemCalls()
        calls.openNothing = { -1 }
        #expect(!InheritedConnections.letGo(of: ours, standard: [ours[0]], calls: calls))
        #expect(others.map(isLetGo) == [false, true], "the second one is let go of all the same")
      }
    }

    /// Nothing in Shaar may write to such a connection before.
    @Test func shaarLetsGoOfThemBeforeAnythingElse() throws {
      let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../Sources/ArcusisBrowser/ArcusisBrowser.swift")
        .standardizedFileURL
      let lines = try String(contentsOf: source, encoding: .utf8).split(separator: "\n").map {
        $0.trimmingCharacters(in: .whitespaces)
      }
      let start = try #require(lines.firstIndex { $0.contains("static func run()") })
      #expect(
        Array(lines[start...].dropFirst().prefix(2)) == [
          "#if !SHAAR_APPSTORE", "InheritedConnections.letGo()",
        ])
    }
  }
#endif
