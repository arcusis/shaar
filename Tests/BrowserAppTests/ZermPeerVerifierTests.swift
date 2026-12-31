// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Foundation
  import Security
  import Testing

  @testable import ArcusisBrowser

  struct ZermPeerVerifierTests {
    private func withUnixSocketPair(_ body: (Int32, Int32) async throws -> Void) async throws {
      var fds: [Int32] = [-1, -1]
      #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
      defer {
        if fds[0] >= 0 { close(fds[0]) }
        if fds[1] >= 0 { close(fds[1]) }
      }
      try await body(fds[0], fds[1])
    }

    private func selfDesignatedRequirement() throws -> String {
      var selfCode: SecCode?
      #expect(SecCodeCopySelf([], &selfCode) == errSecSuccess)
      let code = try #require(selfCode)
      var selfStaticCode: SecStaticCode?
      #expect(SecCodeCopyStaticCode(code, [], &selfStaticCode) == errSecSuccess)
      let staticCode = try #require(selfStaticCode)
      var req: SecRequirement?
      #expect(SecCodeCopyDesignatedRequirement(staticCode, [], &req) == errSecSuccess)
      let requirement = try #require(req)
      var reqString: CFString?
      #expect(SecRequirementCopyString(requirement, [], &reqString) == errSecSuccess)
      return try #require(reqString as String?)
    }

    @Test func designatedRequirementUsesStrictDeveloperIDOIDsAndArcusisTeam() {
      let requirement = ZermPeerVerifier.designatedRequirement
      #expect(ZermPeerVerifier.expectedBundleIdentifier == "com.arcusis.zerm")
      #expect(ZermPeerVerifier.expectedTeamIdentifier == "F9Z784RA6D")
      #expect(ZermPeerVerifier.defaultTimeout == .seconds(1))
      #expect(requirement.contains(#"identifier "com.arcusis.zerm""#))
      #expect(requirement.contains("anchor apple generic"))
      #expect(requirement.contains("certificate 1[field.1.2.840.113635.100.6.2.6]"))
      #expect(requirement.contains("certificate leaf[field.1.2.840.113635.100.6.1.13]"))
      #expect(requirement.contains("certificate leaf[subject.OU] = F9Z784RA6D"))

      var parsed: SecRequirement?
      #expect(SecRequirementCreateWithString(requirement as CFString, [], &parsed) == errSecSuccess)
    }

    @Test func rejectsInvalidDescriptor() async {
      let result = await ZermPeerVerifier.live.verify(fileDescriptor: -1)
      #expect(result == .denied(.invalidDescriptor))
    }

    @Test func rejectsNonSocketDescriptor() async {
      var pipes: [Int32] = [-1, -1]
      #expect(pipe(&pipes) == 0)
      defer {
        close(pipes[0])
        close(pipes[1])
      }
      let result = await ZermPeerVerifier.live.verify(fileDescriptor: pipes[0])
      #expect(result == .denied(.differentUser))
    }

    @Test func liveVerifierRejectsCurrentTestProcessOverRealUnixSocket() async throws {
      try await withUnixSocketPair { serverFD, _ in
        let result = await ZermPeerVerifier.live.verify(fileDescriptor: serverFD)
        guard case .denied(.invalidSignature(let status)) = result else {
          Issue.record("Expected invalidSignature for non-Zerm peer, got \(result)")
          return
        }
        #expect(status != errSecSuccess)
      }
    }

    @Test func rejectsWrongBundleIdentifierWithMatchingAuthority() async throws {
      let selfRequirement = try selfDesignatedRequirement()
      let wrongIDRequirement =
        selfRequirement.contains("identifier ")
        ? selfRequirement.replacingOccurrences(
          of: #"identifier "[^"]+""#,
          with: #"identifier "com.arcusis.other-app""#,
          options: .regularExpression)
        : #"(\#(selfRequirement)) and identifier "com.arcusis.other-app""#
      #expect(wrongIDRequirement != selfRequirement)

      try await withUnixSocketPair { serverFD, _ in
        let verifier = ZermPeerVerifier(debugRequirement: wrongIDRequirement)
        let result = await verifier.verify(fileDescriptor: serverFD)
        guard case .denied(.invalidSignature(let status)) = result else {
          Issue.record("Expected invalidSignature for wrong identifier, got \(result)")
          return
        }
        #expect(status == errSecCSReqFailed)
      }
    }

    @Test func rejectsRightTeamWithWrongIdentifier() async throws {
      try await withUnixSocketPair { serverFD, _ in
        let wrongIDSameTeam =
          #"identifier "com.arcusis.not-zerm" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */ and certificate leaf[subject.OU] = F9Z784RA6D"#
        let verifier = ZermPeerVerifier(debugRequirement: wrongIDSameTeam)
        let result = await verifier.verify(fileDescriptor: serverFD)
        guard case .denied(.invalidSignature(let status)) = result else {
          Issue.record("Expected invalidSignature for right team + wrong identifier, got \(result)")
          return
        }
        #expect(status == errSecCSReqFailed)
      }
    }

    @Test func rejectsWrongTeamIdentifier() async throws {
      try await withUnixSocketPair { serverFD, _ in
        let verifier = ZermPeerVerifier(
          debugRequirement: #"anchor apple generic and certificate leaf[subject.OU] = ZZZZZZZZZZ"#)
        let result = await verifier.verify(fileDescriptor: serverFD)
        guard case .denied(.invalidSignature(let status)) = result else {
          Issue.record("Expected invalidSignature for wrong team, got \(result)")
          return
        }
        #expect(status == errSecCSReqFailed)
      }
    }

    @Test func rejectsAdHocSignedPeerWithRightIdentifier() async throws {
      let tempDir = URL(
        filePath: "/tmp/za-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: tempDir) }

      let sourceURL = tempDir.appending(path: "peer.c")
      let binaryURL = tempDir.appending(path: "peer")
      let socketURL = tempDir.appending(path: "test.sock")

      let cSource = """
        #include <sys/socket.h>
        #include <sys/un.h>
        #include <string.h>
        #include <unistd.h>
        int main(int argc, char **argv) {
          if (argc < 2) return 2;
          int fd = socket(AF_UNIX, SOCK_STREAM, 0);
          if (fd < 0) return 3;
          struct sockaddr_un addr;
          memset(&addr, 0, sizeof(addr));
          addr.sun_family = AF_UNIX;
          strncpy(addr.sun_path, argv[1], sizeof(addr.sun_path) - 1);
          if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) return 4;
          char buf[1];
          (void)read(fd, buf, 1);
          close(fd);
          return 0;
        }
        """
      try cSource.write(to: sourceURL, atomically: true, encoding: .utf8)

      func runTool(_ launchPath: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(filePath: launchPath)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
      }

      try runTool("/usr/bin/clang", [sourceURL.path, "-o", binaryURL.path])
      try runTool(
        "/usr/bin/codesign",
        ["--force", "-s", "-", "-i", ZermPeerVerifier.expectedBundleIdentifier, binaryURL.path])

      let listener = socket(AF_UNIX, SOCK_STREAM, 0)
      #expect(listener >= 0)
      defer { close(listener) }
      var address = sockaddr_un()
      address.sun_family = sa_family_t(AF_UNIX)
      let pathBytes = Array(socketURL.path.utf8) + [0]
      withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: pathBytes) }
      let bindResult = withUnsafePointer(to: &address) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
      }
      #expect(bindResult == 0)
      #expect(listen(listener, 1) == 0)

      let peerProcess = Process()
      peerProcess.executableURL = binaryURL
      peerProcess.arguments = [socketURL.path]
      try peerProcess.run()
      defer {
        if peerProcess.isRunning { peerProcess.terminate() }
        peerProcess.waitUntilExit()
      }

      let accepted = accept(listener, nil, nil)
      #expect(accepted >= 0)
      defer { close(accepted) }

      let result = await ZermPeerVerifier.live.verify(fileDescriptor: accepted)
      guard case .denied(.invalidSignature(let status)) = result else {
        Issue.record("Expected invalidSignature for ad-hoc com.arcusis.zerm peer, got \(result)")
        return
      }
      #expect(status == errSecCSReqFailed)
    }

    @Test func rejectsMalformedRequirementString() async throws {
      try await withUnixSocketPair { serverFD, _ in
        let verifier = ZermPeerVerifier(debugRequirement: "not a valid requirement (((")
        let result = await verifier.verify(fileDescriptor: serverFD)
        guard case .denied(.requirementCreationFailed(let status)) = result else {
          Issue.record("Expected requirementCreationFailed, got \(result)")
          return
        }
        #expect(status != errSecSuccess)
      }
    }

    @Test func allowsPeerMatchingItsOwnDesignatedRequirementOverLocalPeerToken() async throws {
      let requirementText = try selfDesignatedRequirement()
      try await withUnixSocketPair { serverFD, _ in
        let verifier = ZermPeerVerifier(debugRequirement: requirementText)
        let result = await verifier.verify(fileDescriptor: serverFD)
        #expect(result == .allowed)
      }
    }

    @Test func runsOffMainThreadAndFailsClosedOnTimeout() async throws {
      try await withUnixSocketPair { serverFD, _ in
        let offMain = ZermPeerVerifier(debugCheck: { _ in
          Thread.isMainThread ? .denied(.invalidDescriptor) : .allowed
        })
        #expect(await offMain.verify(fileDescriptor: serverFD) == .allowed)

        let stalled = ZermPeerVerifier(debugCheck: { _ in
          Thread.sleep(forTimeInterval: 0.3)
          return .allowed
        })
        let result = await stalled.verify(
          fileDescriptor: serverFD, timeout: .milliseconds(40))
        #expect(result == .denied(.timedOut))
      }
    }

    @Test func releaseBuildExcludesDebugInitializers() throws {
      let sourceFile = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appending(path: "Sources/ArcusisBrowser/ZermPeerVerifier.swift")
      let tempDir = FileManager.default.temporaryDirectory.appending(
        path: "zerm-release-check-\(UUID().uuidString)", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: tempDir) }

      func runTypecheck(_ files: [String]) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/xcrun")
        process.arguments = ["swiftc", "-typecheck", "-swift-version", "6"] + files
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        try process.run()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: stderrData, as: UTF8.self))
      }

      // Counter-check: ZermPeerVerifier.swift alone compiles cleanly in Release (no -DDEBUG).
      let (baselineStatus, baselineStderr) = try runTypecheck([sourceFile.path])
      #expect(baselineStatus == 0, "Release typecheck failed: \(baselineStderr)")

      // Negative probe: both debug initializers must be rejected in Release.
      let probeURL = tempDir.appending(path: "probe.swift")
      try """
      func probeReleaseBypass() {
        _ = ZermPeerVerifier(debugRequirement: "always")
        _ = ZermPeerVerifier(debugCheck: { _ in .allowed })
      }
      """.write(to: probeURL, atomically: true, encoding: .utf8)

      let (probeStatus, probeStderr) = try runTypecheck([sourceFile.path, probeURL.path])
      #expect(probeStatus != 0)
      #expect(probeStderr.contains("debugRequirement"))
      #expect(probeStderr.contains("debugCheck"))
    }
  }
#endif
