// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Foundation
  import ShaarAgentProtocol

  /// The place where Shaar listens: a folder only the user can open, a lock so that only one Shaar
  /// uses it, the socket, and a file that tells our tool where the socket is.
  struct AgentControlPlace: Sendable {
    static let maxPathBytes = AgentProtocolConstants.maxSunPathLength
    static let lockFilename = "ipc.lock"

    let listener: Int32
    let socketPath: String
    private let folder: Int32
    let lock: Int32
    private let socketName: String
    private let socketFile: FileIdentity
    private let endpointFile: (url: URL, identity: FileIdentity)?

    /// The number of a file. Shaar removes a file only while it still has this number.
    struct FileIdentity: Equatable, Sendable {
      let device: dev_t
      let number: ino_t
    }

    /// Whatever was opened is closed and removed again if a later step fails.
    static func open(
      socketURL: URL, endpointFileURL: URL?, channel: AgentReleaseChannel, backlog: Int32
    ) throws -> AgentControlPlace {
      let path = socketURL.path
      if path.split(separator: "/").contains("..") {
        throw AgentControlPlaceError.directorySymlinkOrNotDirectory(errno: ELOOP)
      }
      try requireShort(path)
      let name = socketURL.lastPathComponent
      guard ![name.isEmpty, name == ".", name == "..", name.contains("/")].contains(true) else {
        throw AgentControlPlaceError.invalidSocketFilename
      }

      let (folder, folderPath) = try openHardenedDirectory(
        at: socketURL.deletingLastPathComponent())
      var opened = [folder]
      var isReady = false
      defer { if !isReady { for descriptor in opened { Darwin.close(descriptor) } } }

      let socketPath = "\(folderPath)/\(name)"
      try requireShort(socketPath)
      let lock = try acquireLockFile(in: folder)
      opened.append(lock)
      defer { if !isReady { flock(lock, LOCK_UN) } }
      let (listener, device, number) = try bindAndPublishSocket(
        in: folder, canonicalDirPath: folderPath, finalName: name, backlog: backlog)
      opened.append(listener)
      let socketFile = FileIdentity(device: device, number: number)
      defer { if !isReady { removeSocket(name, in: folder, ifStill: socketFile) } }

      let endpointFile = try endpointFileURL.map { url in
        let file = try writeEndpointFile(
          at: url, socketPath: socketPath, pid: getpid(), channel: channel)
        return (url: url, identity: FileIdentity(device: file.dev, number: file.ino))
      }
      isReady = true
      return AgentControlPlace(
        listener: listener, socketPath: socketPath, folder: folder, lock: lock, socketName: name,
        socketFile: socketFile, endpointFile: endpointFile)
    }

    /// Removes the socket and the file with its address, if they are still ours, and only then
    /// gives the lock back. Who accepts connections closes the listener first.
    func leave() {
      Self.removeSocket(socketName, in: folder, ifStill: socketFile)
      if let endpointFile {
        Self.safeUnlinkEndpointFile(
          at: endpointFile.url, expectedPID: getpid(), expectedSocketPath: socketPath,
          expectedDev: endpointFile.identity.device, expectedIno: endpointFile.identity.number)
      }
      // Closing is not enough: a child process that is just being started still has a copy.
      flock(lock, LOCK_UN)
      Darwin.close(lock)
      Darwin.close(folder)
    }

    private static func requireShort(_ path: String) throws {
      let count = path.utf8.count
      guard count <= maxPathBytes else {
        throw AgentControlPlaceError.socketPathTooLong(byteCount: count, maxBytes: maxPathBytes)
      }
    }
  }

  /// Why Shaar cannot listen.
  enum AgentControlPlaceError: Error, Equatable, Sendable {
    case invalidSocketFilename
    case socketPathTooLong(byteCount: Int, maxBytes: Int)
    case directoryCreationFailed(errno: Int32)
    case directorySymlinkOrNotDirectory(errno: Int32)
    case directoryOpenFailed(errno: Int32)
    case directoryNotDirectory
    case directoryOwnershipMismatch(expected: uid_t, actual: uid_t)
    case directoryPermissionFailed(errno: Int32)
    case directoryCanonicalPathFailed(errno: Int32)
    case directoryPathMismatch(expected: String, actual: String)
    case lockFileOpenFailed(errno: Int32)
    case lockFileInvalidMetadata
    case lockFileBusy
    case socketCreationFailed(errno: Int32)
    case socketBindFailed(errno: Int32)
    case socketPermissionFailed(errno: Int32)
    case socketListenFailed(errno: Int32)
    case socketMetadataInvalid
    case socketPublishFailed(errno: Int32)
    case endpointWriteFailed(errno: Int32)
  }
#endif
