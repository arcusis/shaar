// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Foundation
  import Security
  import ShaarAgentProtocol

  extension AgentControlPlace {
    static func writeEndpointFile(
      at endpointURL: URL,
      socketPath: String,
      pid: pid_t,
      channel: AgentReleaseChannel
    ) throws -> (dev: dev_t, ino: ino_t) {
      let endpointDirURL = endpointURL.deletingLastPathComponent()
      let endpointName = endpointURL.lastPathComponent
      guard !endpointName.isEmpty, endpointName != ".", endpointName != "..",
        !endpointName.contains("/")
      else {
        throw AgentControlPlaceError.endpointWriteFailed(errno: EINVAL)
      }

      let (dirFD, _) = try openHardenedDirectory(at: endpointDirURL)
      defer { Darwin.close(dirFD) }

      let descriptor = AgentEndpointDescriptor(
        schemaVersion: AgentProtocolConstants.schemaVersion,
        socketPath: socketPath,
        pid: pid,
        startedAt: ISO8601DateFormatter().string(from: Date()),
        channel: channel.rawValue
      )
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys]
      let payload: Data
      do {
        payload = try encoder.encode(descriptor)
      } catch {
        throw AgentControlPlaceError.endpointWriteFailed(errno: EIO)
      }

      var openedFD: Int32 = -1
      var chosenTempName = ""
      var lastErrno: Int32 = EEXIST
      for _ in 0..<16 {
        let candidateName: String
        do {
          candidateName = try makeRandomTempName(prefix: ".ep-", maxBytes: 16)
        } catch {
          throw AgentControlPlaceError.endpointWriteFailed(errno: EIO)
        }
        let fd = Darwin.openat(
          dirFD, candidateName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if fd >= 0 {
          openedFD = fd
          chosenTempName = candidateName
          break
        }
        lastErrno = errno
        if lastErrno != EEXIST {
          throw AgentControlPlaceError.endpointWriteFailed(errno: lastErrno)
        }
      }
      guard openedFD >= 0 else {
        throw AgentControlPlaceError.endpointWriteFailed(errno: lastErrno)
      }

      var cleanupTemp = true
      var closeTempFD = true
      defer {
        if closeTempFD {
          Darwin.close(openedFD)
        }
        if cleanupTemp {
          _ = Darwin.unlinkat(dirFD, chosenTempName, 0)
        }
      }

      guard fchmod(openedFD, 0o600) == 0 else {
        throw AgentControlPlaceError.endpointWriteFailed(errno: errno)
      }
      try writeAll(payload, to: openedFD)
      if fcntl(openedFD, F_FULLFSYNC) != 0 {
        _ = fsync(openedFD)
      }

      var tempStat = stat()
      guard fstat(openedFD, &tempStat) == 0 else {
        throw AgentControlPlaceError.endpointWriteFailed(errno: errno)
      }

      Darwin.close(openedFD)
      closeTempFD = false

      guard Darwin.renameat(dirFD, chosenTempName, dirFD, endpointName) == 0 else {
        throw AgentControlPlaceError.endpointWriteFailed(errno: errno)
      }
      cleanupTemp = false
      _ = fsync(dirFD)
      return (tempStat.st_dev, tempStat.st_ino)
    }

    static func safeUnlinkEndpointFile(
      at endpointURL: URL,
      expectedPID: pid_t,
      expectedSocketPath: String,
      expectedDev: dev_t,
      expectedIno: ino_t
    ) {
      let dirURL = endpointURL.deletingLastPathComponent()
      let name = endpointURL.lastPathComponent
      guard
        (try? rejectDisallowedSymlinkAncestors(forPath: dirURL.path, requireAllExist: true))
          != nil
      else {
        return
      }
      let dirFD = Darwin.open(dirURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard dirFD >= 0 else { return }
      defer { Darwin.close(dirFD) }

      let expectedUID = geteuid()
      var dirStat = stat()
      guard fstat(dirFD, &dirStat) == 0,
        (dirStat.st_mode & S_IFMT) == S_IFDIR,
        dirStat.st_uid == expectedUID
      else {
        return
      }

      // Open with O_NONBLOCK so an attacker-planted FIFO at `endpoint.json` can never deadlock.
      let fd = Darwin.openat(dirFD, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
      guard fd >= 0 else { return }
      defer { Darwin.close(fd) }

      var fileStat = stat()
      guard fstat(fd, &fileStat) == 0,
        (fileStat.st_mode & S_IFMT) == S_IFREG,
        fileStat.st_uid == expectedUID,
        fileStat.st_nlink == 1,
        fileStat.st_dev == expectedDev,
        fileStat.st_ino == expectedIno,
        fileStat.st_size > 0,
        fileStat.st_size <= 64 * 1024
      else {
        return
      }

      var data = Data()
      var buffer = [UInt8](repeating: 0, count: 4096)
      while true {
        let count = Darwin.read(fd, &buffer, buffer.count)
        if count > 0 {
          data.append(buffer, count: count)
          if data.count > 64 * 1024 { return }
        } else if count == 0 {
          break
        } else if errno == EINTR {
          continue
        } else {
          return
        }
      }

      guard let descriptor = try? JSONDecoder().decode(AgentEndpointDescriptor.self, from: data),
        descriptor.pid == expectedPID,
        descriptor.socketPath == expectedSocketPath
      else {
        return
      }

      var currentStat = stat()
      guard fstatat(dirFD, name, &currentStat, AT_SYMLINK_NOFOLLOW) == 0,
        currentStat.st_dev == expectedDev,
        currentStat.st_ino == expectedIno,
        currentStat.st_nlink == 1
      else {
        return
      }

      _ = Darwin.unlinkat(dirFD, name, 0)
    }

    static func writeAll(_ data: Data, to fd: Int32) throws {
      try data.withUnsafeBytes { rawBuffer in
        guard let base = rawBuffer.baseAddress else { return }
        var offset = 0
        while offset < rawBuffer.count {
          let written = Darwin.write(fd, base.advanced(by: offset), rawBuffer.count - offset)
          if written < 0 {
            let code = errno
            if code == EINTR { continue }
            throw AgentControlPlaceError.endpointWriteFailed(errno: code)
          }
          guard written > 0 else {
            throw AgentControlPlaceError.endpointWriteFailed(errno: EIO)
          }
          offset += written
        }
      }
    }

    static func makeRandomTempName(prefix: String, maxBytes: Int) throws -> String {
      let hexDigits = max(1, maxBytes - prefix.utf8.count)
      let byteCount = (hexDigits + 1) / 2
      var bytes = [UInt8](repeating: 0, count: byteCount)
      let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
      guard status == errSecSuccess else {
        throw AgentControlPlaceError.socketCreationFailed(errno: EIO)
      }
      let hex = bytes.map { String(format: "%02x", $0) }.joined()
      return prefix + String(decoding: hex.utf8.prefix(hexDigits), as: UTF8.self)
    }
  }
#endif
