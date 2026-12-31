// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Dispatch
  import Foundation
  import Testing

  @testable import ArcusisBrowser

  @MainActor
  private final class FakeZermLinkHost: ZermLinkHost {
    var currentPageValue: ZermLinkPage?
    var spaces: [ZermLinkSpace] = []
    var switchedSpaceIDs: [UUID] = []
    var openedURLs: [URL] = []
    var newTabCount = 0
    var validSpaceIDs: Set<UUID> = []
    var dictationStarts: [Int] = []
    var dictationPings: [Int] = []
    var dictationEnds: [Int] = []
    var dictationDisconnects: [Int] = []

    func zermCurrentPage() -> ZermLinkPage? { currentPageValue }

    func zermListSpaces() throws -> [ZermLinkSpace] { spaces }

    func zermSwitchSpace(_ id: UUID) throws {
      guard validSpaceIDs.contains(id) else { throw ZermLinkServiceError.spaceNotFound }
      switchedSpaceIDs.append(id)
    }

    func zermOpenURL(_ url: URL) throws -> UUID {
      openedURLs.append(url)
      return UUID()
    }

    func zermNewTab() throws {
      newTabCount += 1
    }

    func zermDictationStart(connectionID: Int) throws {
      dictationStarts.append(connectionID)
    }

    func zermDictationPing(connectionID: Int) throws {
      dictationPings.append(connectionID)
    }

    func zermDictationEnd(connectionID: Int) throws {
      dictationEnds.append(connectionID)
    }

    func zermDictationDisconnect(connectionID: Int) {
      dictationDisconnects.append(connectionID)
    }
  }

  private struct ZermTestClient: Sendable {
    enum ReadLineResult: Equatable, Sendable {
      case line(String)
      case timedOut
      case closed(partial: String)
    }

    private static let ioQueue = DispatchQueue(
      label: "com.arcusis.shaar.zerm-link.test-client",
      qos: .userInitiated,
      attributes: .concurrent
    )

    let fd: Int32

    private static func runBlocking<T: Sendable>(
      _ body: @escaping @Sendable () -> T
    ) async -> T {
      await withCheckedContinuation { continuation in
        ioQueue.async {
          continuation.resume(returning: body())
        }
      }
    }

    static func connect(to path: String) async -> ZermTestClient? {
      await runBlocking {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var noSigPipe: Int32 = 1
        _ = setsockopt(
          fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8) + [0]
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let ok = withUnsafePointer(to: &address) { ptr in
          ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
          }
        }
        guard ok else {
          close(fd)
          return nil
        }
        return ZermTestClient(fd: fd)
      }
    }

    func closeSocket() { close(fd) }

    func writeRaw(_ text: String) async -> Bool {
      let fd = self.fd
      return await Self.runBlocking {
        let data = Data(text.utf8)
        return data.withUnsafeBytes { raw in
          guard let base = raw.baseAddress else { return false }
          var offset = 0
          while offset < data.count {
            let n = Darwin.write(fd, base.advanced(by: offset), data.count - offset)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return false }
            offset += n
          }
          return true
        }
      }
    }

    func readLine(timeoutMs: Int32 = 30_000) async -> ReadLineResult {
      let fd = self.fd
      return await Self.runBlocking {
        var data = Data()
        var byte: UInt8 = 0
        let deadlineNs =
          clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + UInt64(max(0, timeoutMs)) * 1_000_000
        while true {
          let nowNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
          guard nowNs < deadlineNs else { return .timedOut }
          let remainingMs = Int32(
            min(Int64(Int32.max), Int64((deadlineNs - nowNs + 999_999) / 1_000_000)))
          var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
          let ready = poll(&pfd, 1, max(1, remainingMs))
          if ready < 0 {
            if errno == EINTR { continue }
            return .closed(partial: String(decoding: data, as: UTF8.self))
          }
          if ready == 0 { return .timedOut }
          let n = Darwin.read(fd, &byte, 1)
          if n < 0 && errno == EINTR { continue }
          if n <= 0 {
            return .closed(partial: String(decoding: data, as: UTF8.self))
          }
          if byte == UInt8(ascii: "\n") {
            return .line(String(decoding: data, as: UTF8.self))
          }
          data.append(byte)
        }
      }
    }

    func readAllUntilEOF(timeoutMs: Int32 = 5_000) async -> Data {
      let fd = self.fd
      return await Self.runBlocking {
        var result = Data()
        var buf = [UInt8](repeating: 0, count: 1024)
        let deadlineNs =
          clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + UInt64(max(0, timeoutMs)) * 1_000_000
        while true {
          let nowNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
          guard nowNs < deadlineNs else { break }
          let remainingMs = Int32(
            min(Int64(Int32.max), Int64((deadlineNs - nowNs + 999_999) / 1_000_000)))
          var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
          let ready = poll(&pfd, 1, max(1, remainingMs))
          if ready < 0 && errno == EINTR { continue }
          if ready <= 0 { break }
          let n = Darwin.read(fd, &buf, buf.count)
          if n < 0 && errno == EINTR { continue }
          if n <= 0 { break }
          result.append(contentsOf: buf.prefix(n))
        }
        return result
      }
    }
  }

  struct ZermLinkTests {
    private enum ReadLineFailure: Error, CustomStringConvertible {
      case unexpected(ZermTestClient.ReadLineResult)

      var description: String {
        switch self {
        case .unexpected(let result):
          "Expected .line from ZermLinkServer, got \(result)"
        }
      }
    }

    private func requireLine(
      _ result: ZermTestClient.ReadLineResult,
      sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> String {
      guard case .line(let line) = result else {
        Issue.record(
          "Expected .line from ZermLinkServer, got \(result)", sourceLocation: sourceLocation)
        throw ReadLineFailure.unexpected(result)
      }
      return line
    }

    private func makeTempSocketPath() throws -> (URL, String) {
      let dir = FileManager.default.temporaryDirectory.appending(
        path: "zl-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      return (dir, dir.appending(path: "zerm-link.sock").path)
    }

    @Test func urlPolicyAllowsOnlyHTTPAndHTTPSAndStripsSensitiveParts() throws {
      let dirty = try #require(
        URL(string: "HTTPS://user:secret@Example.COM:8443/docs/page?token=abc&x=1#section"))
      #expect(ZermLinkURLPolicy.sanitizedPageURL(dirty) == "https://Example.COM:8443/docs/page")

      let rejected = [
        "file:///tmp/fixture/secret.txt",
        "chrome-extension://abcdef/popup.html",
        "devtools://devtools/bundled/inspector.html",
        "data:text/html,<h1>hi</h1>",
        "blob:https://example.com/1234",
        "about:blank",
        "shaar://settings",
        "javascript:alert(1)",
      ]
      for raw in rejected {
        let url = try #require(URL(string: raw))
        #expect(ZermLinkURLPolicy.sanitizedPageURL(url) == nil)
        #expect(ZermLinkURLPolicy.validatedOpenURL(raw) == nil)
      }

      let huge = "https://example.com/" + String(repeating: "a", count: 9000)
      #expect(ZermLinkURLPolicy.validatedOpenURL(huge) == nil)
      #expect(ZermLinkURLPolicy.validatedOpenURL("https://example.com/ok?a=1") != nil)
    }

    @Test func unauthorizedPeerClosedSilentlyWithZeroBytes() async throws {
      let (dir, socketPath) = try makeTempSocketPath()
      defer { try? FileManager.default.removeItem(at: dir) }

      let server = try #require(
        ZermLinkServer(
          path: socketPath,
          verifier: ZermPeerVerifier(debugCheck: { _ in .denied(.invalidSignature(-67050)) })
        ) { _ in
          Issue.record("Handler must not be called for unauthorized peer")
          return .failure(id: nil, code: .unavailable, message: "denied")
        })
      defer { server.stop() }

      let client = try #require(await ZermTestClient.connect(to: socketPath))
      defer { client.closeSocket() }
      let bytes = await client.readAllUntilEOF()
      #expect(bytes.isEmpty)
    }

    @Test func socketPermissionsAndShutdownUnlink() throws {
      let (dir, socketPath) = try makeTempSocketPath()
      defer { try? FileManager.default.removeItem(at: dir) }

      let server = try #require(
        ZermLinkServer(
          path: socketPath,
          verifier: ZermPeerVerifier(debugCheck: { _ in .allowed })
        ) { req in .success(id: req.id, result: .currentPage(nil)) })

      var dirStat = stat()
      #expect(lstat(dir.path, &dirStat) == 0)
      #expect((dirStat.st_mode & 0o777) == 0o700)

      var sockStat = stat()
      #expect(lstat(socketPath, &sockStat) == 0)
      #expect((sockStat.st_mode & 0o777) == 0o600)

      server.stop()
      #expect(!FileManager.default.fileExists(atPath: socketPath))
    }

    @Test func persistentConnectionReuseAndAllProtocolOperations() async throws {
      let (dir, socketPath) = try makeTempSocketPath()
      defer { try? FileManager.default.removeItem(at: dir) }

      let workSpaceA = UUID()
      let workSpaceB = UUID()
      let (host, control) = await MainActor.run {
        let host = FakeZermLinkHost()
        host.validSpaceIDs = [workSpaceA, workSpaceB]
        host.spaces = [
          ZermLinkSpace(
            id: workSpaceA.uuidString, name: "Work", profileName: "Personal", isSelected: true),
          ZermLinkSpace(
            id: workSpaceB.uuidString, name: "Work", profileName: "Company", isSelected: false),
        ]
        host.currentPageValue = nil

        let control = ZermLinkControl(
          path: socketPath, verifier: ZermPeerVerifier(debugCheck: { _ in .allowed }))
        control.start(host: host)
        return (host, control)
      }
      defer { Task { @MainActor in control.stop() } }
      #expect(await MainActor.run { control.isListening })

      let client = try #require(await ZermTestClient.connect(to: socketPath))
      defer { client.closeSocket() }

      func roundTrip(_ jsonLine: String) async throws -> [String: Any] {
        #expect(await client.writeRaw(jsonLine + "\n"))
        let reply = try requireLine(await client.readLine(timeoutMs: 30_000))
        let obj = try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any]
        return try #require(obj)
      }

      // 1. current_page when private/inactive/no-page -> explicit {"page": null}
      let r1 = try await roundTrip(#"{"version":1,"id":1,"op":"current_page"}"#)
      #expect(r1["ok"] as? Bool == true)
      #expect(r1["id"] as? Int == 1)
      let res1 = try #require(r1["result"] as? [String: Any])
      #expect(res1["page"] is NSNull)

      // 2. Live state updates without caching on the SAME reused connection
      let tabID = UUID().uuidString
      await MainActor.run {
        host.currentPageValue = ZermLinkPage(tabID: tabID, url: "https://example.org/live")
      }
      let r2 = try await roundTrip(#"{"version":1,"id":"req-2","op":"current_page"}"#)
      let res2 = try #require(r2["result"] as? [String: Any])
      let page2 = try #require(res2["page"] as? [String: Any])
      #expect(page2["tab_id"] as? String == tabID)
      #expect(page2["url"] as? String == "https://example.org/live")

      // 3. list_spaces includes profile_name for disambiguation
      let r3 = try await roundTrip(#"{"version":1,"id":3,"op":"list_spaces"}"#)
      let res3 = try #require(r3["result"] as? [String: Any])
      let spaces = try #require(res3["spaces"] as? [[String: Any]])
      #expect(spaces.count == 2)
      #expect(spaces[0]["profile_name"] as? String == "Personal")
      #expect(spaces[1]["profile_name"] as? String == "Company")
      #expect(spaces[0]["is_selected"] as? Bool == true)
      #expect(spaces[1]["is_selected"] as? Bool == false)

      // 4. switch_space valid & missing
      let r4 = try await roundTrip(
        #"{"version":1,"id":4,"op":"switch_space","params":{"space_id":"\#(workSpaceB.uuidString)"}}"#
      )
      #expect(r4["ok"] as? Bool == true)
      #expect(await MainActor.run { host.switchedSpaceIDs } == [workSpaceB])

      let r4Missing = try await roundTrip(
        #"{"version":1,"id":5,"op":"switch_space","params":{"space_id":"\#(UUID().uuidString)"}}"#)
      #expect(r4Missing["ok"] as? Bool == false)
      #expect((r4Missing["error"] as? [String: Any])?["code"] as? String == "space_not_found")

      // 5. open_url valid & invalid scheme
      let r5 = try await roundTrip(
        #"{"version":1,"id":6,"op":"open_url","params":{"url":"https://arcusis.com/docs"}}"#)
      #expect(r5["ok"] as? Bool == true)
      #expect(
        await MainActor.run { host.openedURLs.last?.absoluteString } == "https://arcusis.com/docs")

      let r5Bad = try await roundTrip(
        #"{"version":1,"id":7,"op":"open_url","params":{"url":"file:///etc/passwd"}}"#)
      #expect(r5Bad["ok"] as? Bool == false)
      #expect((r5Bad["error"] as? [String: Any])?["code"] as? String == "invalid_url")

      // 6. new_tab
      let r6 = try await roundTrip(#"{"version":1,"id":8,"op":"new_tab"}"#)
      #expect(r6["ok"] as? Bool == true)
      #expect(await MainActor.run { host.newTabCount } == 1)

      // 7. Dictation ducking ops succeed and track connection ID
      for op in ["dictation_start", "dictation_ping", "dictation_end"] {
        let r = try await roundTrip(#"{"version":1,"id":"d","op":"\#(op)"}"#)
        #expect(r["ok"] as? Bool == true)
      }
      #expect(await MainActor.run { host.dictationStarts.count } == 1)
      #expect(await MainActor.run { host.dictationPings.count } == 1)
      #expect(await MainActor.run { host.dictationEnds.count } == 1)

      // 8. Unsupported version, unknown op, malformed JSON
      let rVer = try await roundTrip(#"{"version":2,"id":9,"op":"list_spaces"}"#)
      #expect((rVer["error"] as? [String: Any])?["code"] as? String == "unsupported_version")

      let rUnknown = try await roundTrip(#"{"version":1,"id":10,"op":"delete_everything"}"#)
      #expect((rUnknown["error"] as? [String: Any])?["code"] as? String == "unknown_op")

      let rBadJSON = try await roundTrip(#"{"id":11,"broken":true}"#)
      #expect(rBadJSON["id"] as? Int == 11)
      #expect((rBadJSON["error"] as? [String: Any])?["code"] as? String == "invalid_json")
    }

    @Test func oversizeFrameReturnsFrameTooLargeAndCloses() async throws {
      let (dir, socketPath) = try makeTempSocketPath()
      defer { try? FileManager.default.removeItem(at: dir) }

      let server = try #require(
        ZermLinkServer(
          path: socketPath,
          verifier: ZermPeerVerifier(debugCheck: { _ in .allowed }),
          maxLineBytes: 256
        ) { req in .success(id: req.id, result: .currentPage(nil)) })
      defer { server.stop() }

      let client = try #require(await ZermTestClient.connect(to: socketPath))
      defer { client.closeSocket() }

      let huge = String(repeating: "x", count: 512) + "\n"
      #expect(await client.writeRaw(huge))
      let reply = try requireLine(await client.readLine(timeoutMs: 30_000))
      let obj = try #require(
        try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
      #expect(obj["ok"] as? Bool == false)
      #expect((obj["error"] as? [String: Any])?["code"] as? String == "frame_too_large")
    }

    @Test @MainActor func goldenFixtureSamplesMatchProtocolV1() throws {
      struct FixtureFile: Decodable {
        let version: Int
        let samples: [Sample]
      }
      struct Sample: Decodable {
        let name: String
        let request: String
        let response: String
      }

      let fixtureURL = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .appending(path: "Fixtures/zerm-link-v1-samples.json")
      let fixtureData = try Data(contentsOf: fixtureURL)
      let fixture = try JSONDecoder().decode(FixtureFile.self, from: fixtureData)
      #expect(fixture.version == ZermLinkProtocol.version)
      #expect(fixture.samples.count == 18)

      let decoder = JSONDecoder()
      let encoder = JSONEncoder()
      let host = FakeZermLinkHost()
      let spaceWorkPersonal = try #require(UUID(uuidString: "22222222-2222-4222-8222-222222222222"))
      let spaceWorkCompany = try #require(UUID(uuidString: "33333333-3333-4333-8333-333333333333"))
      host.validSpaceIDs = [spaceWorkPersonal, spaceWorkCompany]
      host.spaces = [
        ZermLinkSpace(
          id: spaceWorkPersonal.uuidString, name: "Work", profileName: "Personal", isSelected: true),
        ZermLinkSpace(
          id: spaceWorkCompany.uuidString, name: "Work", profileName: "Company", isSelected: false),
      ]
      let service = ZermLinkService(host: host)

      func canonicalObject(_ data: Data) throws -> NSDictionary {
        try #require(try JSONSerialization.jsonObject(with: data) as? NSDictionary)
      }

      var seenErrorCodes = Set<String>()
      for sample in fixture.samples {
        let expectedObj = try canonicalObject(Data(sample.response.utf8))
        #expect(expectedObj["version"] as? Int == ZermLinkProtocol.version)
        if let err = expectedObj["error"] as? [String: Any], let code = err["code"] as? String {
          seenErrorCodes.insert(code)
          #expect(ZermLinkErrorCode(rawValue: code) != nil)
        }

        switch sample.name {
        case "current_page_active":
          host.currentPageValue = ZermLinkPage(
            tabID: "11111111-1111-4111-8111-111111111111", url: "https://example.org/docs/guide")
          let req = try decoder.decode(ZermLinkRequest.self, from: Data(sample.request.utf8))
          let actual = try canonicalObject(try encoder.encode(service.handle(req)))
          #expect(actual == expectedObj)
        case "current_page_null":
          host.currentPageValue = nil
          let req = try decoder.decode(ZermLinkRequest.self, from: Data(sample.request.utf8))
          let actual = try canonicalObject(try encoder.encode(service.handle(req)))
          #expect(actual == expectedObj)
        case "list_spaces", "switch_space", "new_tab",
          "dictation_start", "dictation_ping", "dictation_end",
          "error_unsupported_version", "error_unknown_op",
          "error_invalid_params", "error_invalid_url", "error_space_not_found":
          let req = try decoder.decode(ZermLinkRequest.self, from: Data(sample.request.utf8))
          let actual = try canonicalObject(try encoder.encode(service.handle(req)))
          #expect(actual == expectedObj)
        case "open_url":
          let req = try decoder.decode(ZermLinkRequest.self, from: Data(sample.request.utf8))
          let resp = service.handle(req)
          #expect(resp.ok)
          let expectedRes = try #require(expectedObj["result"] as? [String: Any])
          #expect(expectedRes["tab_id"] as? String != nil)
        case "error_invalid_json":
          #expect(
            (try? decoder.decode(ZermLinkRequest.self, from: Data(sample.request.utf8))) == nil)
          let header = try decoder.decode(
            ZermLinkRequestHeader.self, from: Data(sample.request.utf8))
          let resp = ZermLinkResponse.failure(
            id: header.id, code: .invalidJSON, message: "Malformed JSON request.")
          #expect(try canonicalObject(try encoder.encode(resp)) == expectedObj)
        case "error_frame_too_large":
          let resp = ZermLinkResponse.failure(
            id: nil, code: .frameTooLarge, message: "Request exceeds maximum line size.")
          #expect(try canonicalObject(try encoder.encode(resp)) == expectedObj)
        case "error_busy":
          let req = try decoder.decode(ZermLinkRequest.self, from: Data(sample.request.utf8))
          let resp = ZermLinkResponse.failure(
            id: req.id, code: .busy, message: "Too many concurrent connections.")
          #expect(try canonicalObject(try encoder.encode(resp)) == expectedObj)
        case "error_unavailable":
          let req = try decoder.decode(ZermLinkRequest.self, from: Data(sample.request.utf8))
          let resp = ZermLinkResponse.failure(
            id: req.id, code: .unavailable, message: "Shaar is unavailable.")
          #expect(try canonicalObject(try encoder.encode(resp)) == expectedObj)
        default:
          Issue.record("Unhandled golden fixture sample: \(sample.name)")
        }
      }

      let allErrorCodes = Set([
        "unsupported_version", "unknown_op", "invalid_json", "invalid_params",
        "invalid_url", "space_not_found", "frame_too_large", "busy", "unavailable",
      ])
      #expect(seenErrorCodes == allErrorCodes)
    }

    @Test func verifiedOverflowConnectionReceivesBusyAndUnauthorizedGetsZeroBytes() async throws {
      let (dir, socketPath) = try makeTempSocketPath()
      defer { try? FileManager.default.removeItem(at: dir) }

      let server = try #require(
        ZermLinkServer(
          path: socketPath,
          verifier: ZermPeerVerifier(debugCheck: { _ in .allowed }),
          maxConnections: 1
        ) { req in .success(id: req.id, result: .currentPage(nil)) })
      defer { server.stop() }

      let first = try #require(await ZermTestClient.connect(to: socketPath))
      defer { first.closeSocket() }
      #expect(await first.writeRaw(#"{"version":1,"id":1,"op":"current_page"}"# + "\n"))
      _ = try requireLine(await first.readLine(timeoutMs: 30_000))

      let second = try #require(await ZermTestClient.connect(to: socketPath))
      defer { second.closeSocket() }
      let reply = try requireLine(await second.readLine(timeoutMs: 30_000))
      let obj = try #require(
        try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
      #expect(obj["ok"] as? Bool == false)
      #expect((obj["error"] as? [String: Any])?["code"] as? String == "busy")

      // Unauthorized overflow peer still gets closed silently with 0 bytes.
      let (dir2, socketPath2) = try makeTempSocketPath()
      defer { try? FileManager.default.removeItem(at: dir2) }
      let deniedServer = try #require(
        ZermLinkServer(
          path: socketPath2,
          verifier: ZermPeerVerifier(debugCheck: { _ in .denied(.invalidSignature(-67050)) }),
          maxConnections: 0
        ) { req in .success(id: req.id, result: .currentPage(nil)) })
      defer { deniedServer.stop() }

      let deniedClient = try #require(await ZermTestClient.connect(to: socketPath2))
      defer { deniedClient.closeSocket() }
      #expect(await deniedClient.readAllUntilEOF().isEmpty)
    }

    @Test func twentySequentialRequestsOverReusedConnectionNeverTrapOnBufferStartIndex()
      async throws
    {
      let (dir, socketPath) = try makeTempSocketPath()
      defer { try? FileManager.default.removeItem(at: dir) }

      let server = try #require(
        ZermLinkServer(
          path: socketPath,
          verifier: ZermPeerVerifier(debugCheck: { _ in .allowed })
        ) { req in .success(id: req.id, result: .currentPage(nil)) })
      defer { server.stop() }

      let client = try #require(await ZermTestClient.connect(to: socketPath))
      defer { client.closeSocket() }

      // First 15 sequential one-at-a-time requests on the same persistent connection.
      for i in 1...15 {
        #expect(await client.writeRaw(#"{"version":1,"id":\#(i),"op":"current_page"}"# + "\n"))
        let reply = try requireLine(await client.readLine(timeoutMs: 30_000))
        #expect(reply.contains(#""id":\#(i)"#))
        #expect(reply.contains(#""ok":true"#))
      }

      // Next 5 requests coalesced in a single write so buffered.startIndex advances with a non-empty tail.
      let batch =
        (16...20).map { #"{"version":1,"id":\#($0),"op":"current_page"}"# }
        .joined(separator: "\n") + "\n"
      #expect(await client.writeRaw(batch))
      for i in 16...20 {
        let reply = try requireLine(await client.readLine(timeoutMs: 30_000))
        #expect(reply.contains(#""id":\#(i)"#))
        #expect(reply.contains(#""ok":true"#))
      }
    }

    @Test func idleConnectionSurvivesPastPartialReadTimeout() async throws {
      let (dir, socketPath) = try makeTempSocketPath()
      defer { try? FileManager.default.removeItem(at: dir) }

      let server = try #require(
        ZermLinkServer(
          path: socketPath,
          verifier: ZermPeerVerifier(debugCheck: { _ in .allowed }),
          partialReadTimeout: .milliseconds(80)
        ) { req in .success(id: req.id, result: .currentPage(nil)) })
      defer { server.stop() }

      let client = try #require(await ZermTestClient.connect(to: socketPath))
      defer { client.closeSocket() }

      #expect(await client.writeRaw(#"{"version":1,"id":1,"op":"current_page"}"# + "\n"))
      _ = try requireLine(await client.readLine(timeoutMs: 30_000))

      // Idle longer than partialReadTimeout between sequential requests — connection must stay alive.
      try await Task.sleep(for: .milliseconds(160))

      #expect(await client.writeRaw(#"{"version":1,"id":2,"op":"current_page"}"# + "\n"))
      let second = try requireLine(await client.readLine(timeoutMs: 30_000))
      #expect(second.contains(#""id":2"#))
    }

    @Test func partialFrameTimesOutAndOversizeWithoutNewlineReturnsFrameTooLarge() async throws {
      let (dir, socketPath) = try makeTempSocketPath()
      defer { try? FileManager.default.removeItem(at: dir) }

      let server = try #require(
        ZermLinkServer(
          path: socketPath,
          verifier: ZermPeerVerifier(debugCheck: { _ in .allowed }),
          partialReadTimeout: .milliseconds(60)
        ) { req in .success(id: req.id, result: .currentPage(nil)) })
      defer { server.stop() }

      // Partial frame without newline must time out and close the connection.
      let slowClient = try #require(await ZermTestClient.connect(to: socketPath))
      defer { slowClient.closeSocket() }
      #expect(await slowClient.writeRaw(#"{"version":1,"id":1"#))
      try await Task.sleep(for: .milliseconds(140))
      #expect(await slowClient.readAllUntilEOF().isEmpty)

      // Oversized payload with no newline at all must return frame_too_large and close.
      // Server may reject and close once it reads maxLineBytes, so the tail write can hit EPIPE.
      let bigClient = try #require(await ZermTestClient.connect(to: socketPath))
      defer { bigClient.closeSocket() }
      let payload = String(repeating: "a", count: ZermLinkProtocol.maxLineBytes + 64)
      _ = await bigClient.writeRaw(payload)
      let reply = try requireLine(await bigClient.readLine(timeoutMs: 30_000))
      #expect(reply.contains(#""code":"frame_too_large""#))
      #expect(await bigClient.readAllUntilEOF().isEmpty)

      // Invalid JSON and invalid request ID type return invalid_json.
      let badClient = try #require(await ZermTestClient.connect(to: socketPath))
      defer { badClient.closeSocket() }
      #expect(await badClient.writeRaw("not-json\n"))
      let badReply = try requireLine(await badClient.readLine(timeoutMs: 30_000))
      #expect(badReply.contains(#""code":"invalid_json""#))

      #expect(await badClient.writeRaw(#"{"version":1,"id":true,"op":"current_page"}"# + "\n"))
      let badIDReply = try requireLine(await badClient.readLine(timeoutMs: 30_000))
      #expect(badIDReply.contains(#""code":"invalid_json""#))
    }

    @MainActor @Test func serviceErrorMappingAndControlFailurePaths() throws {
      @MainActor final class FailingHost: ZermLinkHost {
        var nextError: any Error = ZermLinkServiceError.unavailable
        func zermCurrentPage() -> ZermLinkPage? { nil }
        func zermListSpaces() throws -> [ZermLinkSpace] { throw nextError }
        func zermSwitchSpace(_ id: UUID) throws { throw nextError }
        func zermOpenURL(_ url: URL) throws -> UUID { throw nextError }
        func zermNewTab() throws { throw nextError }
        func zermDictationStart(connectionID: Int) throws { throw nextError }
        func zermDictationPing(connectionID: Int) throws { throw nextError }
        func zermDictationEnd(connectionID: Int) throws { throw nextError }
        func zermDictationDisconnect(connectionID: Int) {}
      }

      enum UnexpectedFailure: Error { case boom }

      // Deallocated host returns unavailable.
      var ephemeralHost: FailingHost? = FailingHost()
      let serviceWithReleasedHost = ZermLinkService(host: ephemeralHost!)
      ephemeralHost = nil
      let releasedResp = serviceWithReleasedHost.handle(
        ZermLinkRequest(version: 1, id: .integer(1), op: "current_page", params: nil))
      #expect(!releasedResp.ok)
      #expect(releasedResp.error?.code == .unavailable)

      let host = FailingHost()
      let service = ZermLinkService(host: host)

      // Missing url param returns invalid_params.
      let missingURL = service.handle(
        ZermLinkRequest(version: 1, id: .integer(2), op: "open_url", params: nil))
      #expect(missingURL.error?.code == .invalidParams)

      // Control character in URL is rejected by validatedOpenURL.
      #expect(ZermLinkURLPolicy.validatedOpenURL("https://example.com/a\u{07}b") == nil)
      #expect(ZermLinkURLPolicy.validatedOpenURL("https://example.com/a\u{7F}b") == nil)

      // Host-thrown ZermLinkServiceError.invalidURL, .unavailable, and generic Error.
      host.nextError = ZermLinkServiceError.invalidURL
      let invalidURLResp = service.handle(
        ZermLinkRequest(
          version: 1, id: .integer(3), op: "open_url",
          params: ZermLinkParams(spaceID: nil, url: "https://example.com")))
      #expect(invalidURLResp.error?.code == .invalidURL)

      host.nextError = ZermLinkServiceError.unavailable
      let unavailableResp = service.handle(
        ZermLinkRequest(version: 1, id: .integer(4), op: "new_tab", params: nil))
      #expect(unavailableResp.error?.code == .unavailable)

      host.nextError = UnexpectedFailure.boom
      let genericResp = service.handle(
        ZermLinkRequest(version: 1, id: .integer(5), op: "list_spaces", params: nil))
      #expect(genericResp.error?.code == .unavailable)

      // Default socket path ends with shaar/zerm-link.sock; invalid paths leave control stopped.
      let defaultPath = try #require(ZermLinkServer.defaultSocketPath())
      #expect(defaultPath.hasSuffix("/shaar/zerm-link.sock"))

      let nilControl = ZermLinkControl(path: nil)
      nilControl.start(host: host)
      #expect(!nilControl.isListening)

      let tooLongControl = ZermLinkControl(path: "/tmp/" + String(repeating: "x", count: 200))
      tooLongControl.start(host: host)
      #expect(!tooLongControl.isListening)
    }

    @MainActor @Test func nativeBrowserHostZermLinkOperationsAndQuittingGuards() throws {
      let runtime = AgentTabsRuntime()
      let host = NativeBrowserHost(
        events: BrowserRuntimeEvents(runtime: runtime), workspace: try BrowserWorkspaceStore(),
        presentation: .hiddenProbe, usesPrimaryWindow: false, keyWindow: { runtime.keyWindow })
      defer {
        host.detach()
        for window in runtime.windows.values { window.close() }
      }
      try host.restore()

      // List spaces returns live catalog spaces with profile names and selection.
      let spaces = try host.zermListSpaces()
      #expect(!spaces.isEmpty)
      #expect(spaces.allSatisfy { !$0.profileName.isEmpty })
      #expect(spaces.contains(where: { $0.isSelected }))

      // Switch space succeeds for a valid catalog space and throws spaceNotFound for unknown UUID.
      let targetSpaceID = try #require(UUID(uuidString: spaces[0].id))
      try host.zermSwitchSpace(targetSpaceID)
      #expect(throws: ZermLinkServiceError.spaceNotFound) {
        try host.zermSwitchSpace(UUID())
      }

      // Open URL opens an https tab and rejects non-http(s) URLs.
      let openedTabID = try host.zermOpenURL(try #require(URL(string: "https://example.org/zerm")))
      let store = try #require(host.contexts.values.first).store
      #expect(store.session.selectedPage?.tab.id == openedTabID)
      #expect(throws: ZermLinkServiceError.invalidURL) {
        try host.zermOpenURL(try #require(URL(string: "file:///etc/passwd")))
      }

      // New tab succeeds in the active regular window.
      let countBeforeNewTab = store.session.selectedSpace.tabs.count
      try host.zermNewTab()
      #expect(store.session.selectedSpace.tabs.count >= countBeforeNewTab)

      // Current page returns nil when app is not active / no key window.
      #expect(host.zermCurrentPage() == nil)

      // When runtime is quitting, all host operations fail closed.
      runtime.quits = true
      #expect(host.zermCurrentPage() == nil)
      #expect(throws: ZermLinkServiceError.unavailable) { _ = try host.zermListSpaces() }
      #expect(throws: ZermLinkServiceError.unavailable) { try host.zermSwitchSpace(targetSpaceID) }
      #expect(throws: ZermLinkServiceError.unavailable) {
        _ = try host.zermOpenURL(try #require(URL(string: "https://example.org/after-quit")))
      }
      #expect(throws: ZermLinkServiceError.unavailable) { try host.zermNewTab() }
    }

    @MainActor @Test func privateWindowInFrontReturnsNilPageAndExcludesPrivateSpaces() throws {
      let runtime = AgentTabsRuntime()
      let host = NativeBrowserHost(
        events: BrowserRuntimeEvents(runtime: runtime), workspace: try BrowserWorkspaceStore(),
        presentation: .hiddenProbe, usesPrimaryWindow: false, keyWindow: { runtime.keyWindow })
      host.zermAppIsActive = { true }
      defer {
        host.detach()
        for window in runtime.windows.values { window.close() }
      }
      try host.restore()

      // Open a regular http(s) tab in the regular window and confirm current_page sees it when frontmost.
      let regularContext = try #require(host.contexts.values.first)
      let regularTabID = try host.zermOpenURL(
        try #require(URL(string: "https://example.org/regular?token=secret#frag")))
      runtime.keyWindow = regularContext.window

      let service = ZermLinkService(host: host)
      let currentPageReq = ZermLinkRequest(version: 1, id: .integer(1), op: "current_page")
      let listSpacesReq = ZermLinkRequest(version: 1, id: .integer(2), op: "list_spaces")

      let regularResponse = service.handle(currentPageReq)
      #expect(regularResponse.ok)
      if case .currentPage(let page) = regularResponse.result {
        #expect(page?.tabID == regularTabID.uuidString)
        #expect(page?.url == "https://example.org/regular")
      } else {
        Issue.record("Expected currentPage result when regular window is frontmost")
      }

      // Open a real private window with an active http(s) tab and put it in front of the regular window.
      host.perform(.newPrivateWindow)
      let privateOwner = try #require(host.privateWindowOwners.first)
      #expect(privateOwner.store.isPrivate)
      let privateURL = try #require(URL(string: "https://example.org/private-secret"))
      let privateTabID = privateOwner.store.openTab(
        privateURL, in: privateOwner.store.session.selectedSpaceID, isSelected: true)
      #expect(privateTabID != nil)
      #expect(privateOwner.store.session.selectedPage?.tab.url == privateURL)

      runtime.keyWindow = privateOwner.window

      // Private window in front must return nil — never the private page and never the regular window behind it.
      #expect(host.zermCurrentPage() == nil)
      let privateFrontResponse = service.handle(currentPageReq)
      #expect(privateFrontResponse.ok)
      if case .currentPage(let page) = privateFrontResponse.result {
        #expect(page == nil)
      } else {
        Issue.record("Expected nil currentPage result when private window is frontmost")
      }

      // list_spaces must return only regular catalog spaces and nothing from the private window.
      let privateSpaceIDs = Set(privateOwner.store.session.spaces.map { $0.id.uuidString })
      #expect(!privateSpaceIDs.isEmpty)
      let spaces = try host.zermListSpaces()
      #expect(!spaces.isEmpty)
      #expect(spaces.allSatisfy { !privateSpaceIDs.contains($0.id) })
      #expect(spaces.allSatisfy { $0.name != "Private" && $0.profileName != "Private" })

      let listResponse = service.handle(listSpacesReq)
      #expect(listResponse.ok)
      if case .spaces(let returnedSpaces) = listResponse.result {
        #expect(returnedSpaces.count == spaces.count)
        #expect(returnedSpaces.allSatisfy { !privateSpaceIDs.contains($0.id) })
      } else {
        Issue.record("Expected listSpaces result")
      }

      // App inactive with regular window still fails closed to nil.
      runtime.keyWindow = regularContext.window
      host.zermAppIsActive = { false }
      #expect(host.zermCurrentPage() == nil)
    }
  }
#endif
