// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation
import ShaarAgentProtocol
import Testing

@Suite("AgentEndpointDiscovery")
struct AgentEndpointDiscoveryTests {
  @Test func socketPathEnforces103Vs104UTF8ByteBoundary() {
    let exact103 = "/" + String(repeating: "a", count: 102)
    #expect(exact103.utf8.count == 103)
    #expect(AgentEndpointDiscovery.isValidSocketPath(exact103))

    let over104 = "/" + String(repeating: "a", count: 103)
    #expect(over104.utf8.count == 104)
    #expect(!AgentEndpointDiscovery.isValidSocketPath(over104))
    #expect(
      throws: AgentEndpointDiscoveryError.socketPathTooLong(byteCount: 104, maxByteCount: 103)
    ) {
      try AgentEndpointDiscovery.validateSocketPath(over104)
    }

    // Multi-byte UTF-8 characters ("é" = 2 bytes, "漢" = 3 bytes) must be counted in UTF-8 bytes.
    let multiByteExact103 = "/" + String(repeating: "a", count: 100) + "é"
    #expect(multiByteExact103.count == 102)
    #expect(multiByteExact103.utf8.count == 103)
    #expect(AgentEndpointDiscovery.isValidSocketPath(multiByteExact103))

    let multiByte104 = "/" + String(repeating: "a", count: 101) + "é"
    #expect(multiByte104.count == 103)
    #expect(multiByte104.utf8.count == 104)
    #expect(!AgentEndpointDiscovery.isValidSocketPath(multiByte104))

    let cjkOver104 = "/" + String(repeating: "a", count: 100) + "漢"
    #expect(cjkOver104.count == 102)
    #expect(cjkOver104.utf8.count == 104)
    #expect(
      throws: AgentEndpointDiscoveryError.socketPathTooLong(byteCount: 104, maxByteCount: 103)
    ) {
      try AgentEndpointDiscovery.validateSocketPath(cjkOver104)
    }

    // Reject relative, empty, trailing slash, dot segments, empty segments, and control bytes.
    #expect(!AgentEndpointDiscovery.isValidSocketPath(""))
    #expect(!AgentEndpointDiscovery.isValidSocketPath("/"))
    #expect(!AgentEndpointDiscovery.isValidSocketPath("/tmp/shaar/"))
    #expect(!AgentEndpointDiscovery.isValidSocketPath("/tmp//ctl.sock"))
    #expect(!AgentEndpointDiscovery.isValidSocketPath("/tmp/./ctl.sock"))
    #expect(!AgentEndpointDiscovery.isValidSocketPath("/tmp/../ctl.sock"))
    #expect(!AgentEndpointDiscovery.isValidSocketPath("/tmp/bad\nctl.sock"))
    #expect(!AgentEndpointDiscovery.isValidSocketPath("/tmp/bad\u{7F}ctl.sock"))
    #expect(!AgentEndpointDiscovery.isValidSocketPath("relative/ctl.sock"))
    #expect(!AgentEndpointDiscovery.isValidSocketPath("/tmp/bad\0ctl.sock"))
  }

  @Test func defaultSocketPathUsesDarwinCacheDirectoryAndChannelSubdirectory() throws {
    let stablePath = try AgentEndpointDiscovery.defaultSocketPath(
      channel: .stable, cacheDirectory: "/tmp/cache-dir/")
    #expect(stablePath == "/tmp/cache-dir/shaar/ctl.sock")

    let previewPath = try AgentEndpointDiscovery.defaultSocketPath(
      channel: .preview, cacheDirectory: "/tmp/cache-dir")
    #expect(previewPath == "/tmp/cache-dir/shaar-preview/ctl.sock")

    // Verify real Darwin user cache directory resolves cleanly and fits within 103 bytes.
    let liveStable = try AgentEndpointDiscovery.defaultSocketPath(channel: .stable)
    #expect(liveStable.hasSuffix("/shaar/ctl.sock"))
    #expect(liveStable.utf8.count <= AgentProtocolConstants.maxSunPathLength)
    #expect(!liveStable.contains("Application Support"))

    let livePreview = try AgentEndpointDiscovery.defaultSocketPath(channel: .preview)
    #expect(livePreview.hasSuffix("/shaar-preview/ctl.sock"))
    #expect(livePreview.utf8.count <= AgentProtocolConstants.maxSunPathLength)

    #expect(AgentReleaseChannel.stable.applicationSupportDirectoryName == "Arcusis Browser")
    #expect(AgentReleaseChannel.preview.applicationSupportDirectoryName == "Shaar Engine Preview")
  }

  @Test func discoveryFilePathUsesAppSupportAIControlSubdirectory() {
    let baseURL = URL(fileURLWithPath: "/Users/test/Library/Application Support/Shaar")
    let fileURL = AgentEndpointDiscovery.discoveryFileURL(appSupportDirectory: baseURL)
    #expect(
      fileURL.path == "/Users/test/Library/Application Support/Shaar/ai-control/endpoint.json")

    let pathString = AgentEndpointDiscovery.discoveryFilePath(
      appSupportDirectory: "/Users/test/Library/Application Support/Shaar/")
    #expect(pathString == "/Users/test/Library/Application Support/Shaar/ai-control/endpoint.json")

    // Empty appSupportDirectory MUST NOT resolve to root /ai-control/endpoint.json.
    #expect(AgentEndpointDiscovery.discoveryFilePath(appSupportDirectory: "") == "")
    #expect(AgentEndpointDiscovery.discoveryFilePath(appSupportDirectory: "   ") == "")
  }

  @Test func readDescriptorAcceptsValidFileAndRefusesSymlinksPermissionsAndBadChannel() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("shaar-discovery-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    #expect(chmod(tempDir.path, 0o700) == 0)

    let descriptor = AgentEndpointDescriptor(
      socketPath: "/tmp/shaar/ctl.sock",
      pid: getpid(),
      startedAt: "2026-12-19T22:00:00Z",
      channel: AgentReleaseChannel.stable.rawValue)
    let encoded = try JSONEncoder().encode(descriptor)

    let validFile = tempDir.appendingPathComponent("endpoint.json")
    try encoded.write(to: validFile)
    #expect(chmod(validFile.path, 0o600) == 0)

    let loaded = try AgentEndpointDiscovery.readDescriptor(at: validFile)
    #expect(loaded == descriptor)

    // Int.max maxBytes MUST NOT overflow.
    let loadedUnbounded = try AgentEndpointDiscovery.readDescriptor(
      at: validFile, maxBytes: Int.max)
    #expect(loadedUnbounded == descriptor)

    // Group/world-readable file MUST be refused.
    let wideFile = tempDir.appendingPathComponent("wide-endpoint.json")
    try encoded.write(to: wideFile)
    #expect(chmod(wideFile.path, 0o644) == 0)
    #expect(
      throws: AgentEndpointDiscoveryError.discoveryFileInsecurePermissions(
        path: wideFile.path, mode: 0o644)
    ) {
      _ = try AgentEndpointDiscovery.readDescriptor(at: wideFile)
    }

    // Group/world-accessible parent directory MUST be refused.
    let wideDir = tempDir.appendingPathComponent("wide-dir", isDirectory: true)
    try FileManager.default.createDirectory(at: wideDir, withIntermediateDirectories: true)
    #expect(chmod(wideDir.path, 0o755) == 0)
    let fileInWideDir = wideDir.appendingPathComponent("endpoint.json")
    try encoded.write(to: fileInWideDir)
    #expect(chmod(fileInWideDir.path, 0o600) == 0)
    #expect(
      throws: AgentEndpointDiscoveryError.discoveryFileInsecurePermissions(
        path: wideDir.path, mode: 0o755)
    ) {
      _ = try AgentEndpointDiscovery.readDescriptor(at: fileInWideDir)
    }

    // Symlink to the valid file MUST be refused via O_NOFOLLOW.
    let symlinkFile = tempDir.appendingPathComponent("endpoint-link.json")
    try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: validFile)
    #expect(throws: AgentEndpointDiscoveryError.discoveryFileSymlink(symlinkFile.path)) {
      _ = try AgentEndpointDiscovery.readDescriptor(at: symlinkFile)
    }

    // Symlinked parent directory MUST be refused via openDirectoryNoFollow.
    let symlinkDir = tempDir.appendingPathComponent("dir-link")
    try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: tempDir)
    let viaSymlinkDir = symlinkDir.appendingPathComponent("endpoint.json")
    #expect(throws: AgentEndpointDiscoveryError.discoveryFileSymlink(symlinkDir.path)) {
      _ = try AgentEndpointDiscovery.readDescriptor(at: viaSymlinkDir)
    }

    // openDirectoryNoFollow accepts private dirs, refuses symlinks, wide dirs, and regular files.
    let dirFD = try AgentEndpointDiscovery.openDirectoryNoFollow(at: tempDir.path)
    _ = Darwin.close(dirFD)
    #expect(throws: AgentEndpointDiscoveryError.discoveryFileSymlink(symlinkDir.path)) {
      _ = try AgentEndpointDiscovery.openDirectoryNoFollow(at: symlinkDir.path)
    }
    #expect(
      throws: AgentEndpointDiscoveryError.discoveryFileInsecurePermissions(
        path: wideDir.path, mode: 0o755)
    ) {
      _ = try AgentEndpointDiscovery.openDirectoryNoFollow(at: wideDir.path)
    }
    let wideDirFD = try AgentEndpointDiscovery.openDirectoryNoFollow(
      at: wideDir.path, requirePrivateMode: false)
    _ = Darwin.close(wideDirFD)
    #expect(throws: AgentEndpointDiscoveryError.discoveryFileNotRegular(validFile.path)) {
      _ = try AgentEndpointDiscovery.openDirectoryNoFollow(at: validFile.path)
    }

    // Subdirectory passed as descriptor file MUST be refused as non-regular.
    let subDir = tempDir.appendingPathComponent("subdir", isDirectory: true)
    try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
    #expect(chmod(subDir.path, 0o700) == 0)
    #expect(throws: AgentEndpointDiscoveryError.discoveryFileNotRegular(subDir.path)) {
      _ = try AgentEndpointDiscovery.readDescriptor(at: subDir)
    }

    // Missing file MUST report discoveryFileNotFound.
    let missingFile = tempDir.appendingPathComponent("missing.json")
    #expect(throws: AgentEndpointDiscoveryError.discoveryFileNotFound(missingFile.path)) {
      _ = try AgentEndpointDiscovery.readDescriptor(at: missingFile)
    }

    // Ownership mismatch MUST be refused.
    let actualUID = geteuid()
    let wrongExpectedUID = actualUID &+ 1
    #expect(
      throws: AgentEndpointDiscoveryError.discoveryFileWrongOwner(
        expectedUID: UInt32(wrongExpectedUID), actualUID: UInt32(actualUID))
    ) {
      _ = try AgentEndpointDiscovery.readDescriptor(at: validFile, expectedUID: wrongExpectedUID)
    }

    // Oversized file MUST be refused.
    #expect(
      throws: AgentEndpointDiscoveryError.discoveryFileTooLarge(
        byteCount: encoded.count, maxByteCount: 16)
    ) {
      _ = try AgentEndpointDiscovery.readDescriptor(at: validFile, maxBytes: 16)
    }

    // Unsupported release channel MUST be refused.
    let badChannelDescriptor = AgentEndpointDescriptor(
      socketPath: "/tmp/shaar/ctl.sock",
      pid: getpid(),
      startedAt: "2026-12-19T22:00:00Z",
      channel: "nightly-evil")
    let badChannelFile = tempDir.appendingPathComponent("bad-channel.json")
    try JSONEncoder().encode(badChannelDescriptor).write(to: badChannelFile)
    #expect(chmod(badChannelFile.path, 0o600) == 0)
    #expect(
      throws: AgentEndpointDiscoveryError.invalidDescriptor(
        "Unsupported release channel 'nightly-evil'.")
    ) {
      _ = try AgentEndpointDiscovery.readDescriptor(at: badChannelFile)
    }

    // Descriptor with oversized socketPath MUST be refused.
    let badSocketDescriptor = AgentEndpointDescriptor(
      socketPath: "/" + String(repeating: "s", count: 103),
      pid: getpid(),
      startedAt: "2026-12-19T22:00:00Z",
      channel: "stable")
    let badSocketFile = tempDir.appendingPathComponent("bad-socket.json")
    try JSONEncoder().encode(badSocketDescriptor).write(to: badSocketFile)
    #expect(chmod(badSocketFile.path, 0o600) == 0)
    #expect(
      throws: AgentEndpointDiscoveryError.socketPathTooLong(byteCount: 104, maxByteCount: 103)
    ) {
      _ = try AgentEndpointDiscovery.readDescriptor(at: badSocketFile)
    }

    // Descriptor with duplicate JSON keys MUST be refused.
    let duplicateKeyJSON = Data(
      #"{"schemaVersion":1,"socketPath":"/tmp/a.sock","socketPath":"/tmp/b.sock","pid":123,"startedAt":"2026-12-19T22:00:00Z","channel":"stable"}"#
        .utf8)
    let dupKeyFile = tempDir.appendingPathComponent("dup-key.json")
    try duplicateKeyJSON.write(to: dupKeyFile)
    #expect(chmod(dupKeyFile.path, 0o600) == 0)
    #expect(
      throws: AgentEndpointDiscoveryError.invalidDescriptor(
        "Discovery file JSON contains duplicate object key 'socketPath'.")
    ) {
      _ = try AgentEndpointDiscovery.readDescriptor(at: dupKeyFile)
    }
  }
}
