// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Foundation
  import Security

  extension AgentControlPlace {
    static func bindAndPublishSocket(
      in dirFD: Int32,
      canonicalDirPath: String,
      finalName: String,
      backlog: Int32
    ) throws -> (listenFD: Int32, dev: dev_t, ino: ino_t) {
      let availableNameBytes =
        maxPathBytes - canonicalDirPath.utf8.count - 1
      guard availableNameBytes >= 3 else {
        throw AgentControlPlaceError.socketPathTooLong(
          byteCount: canonicalDirPath.utf8.count + 4,
          maxBytes: maxPathBytes
        )
      }
      let tempNameBudget = min(10, availableNameBytes)

      let listenFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
      guard listenFD >= 0 else {
        throw AgentControlPlaceError.socketCreationFailed(errno: errno)
      }
      guard configureNonBlockingDescriptor(listenFD) else {
        let code = errno
        Darwin.close(listenFD)
        throw AgentControlPlaceError.socketCreationFailed(errno: code)
      }

      var boundTempName: String?
      var lastBindErrno: Int32 = EEXIST

      for _ in 0..<16 {
        let candidateName: String
        do {
          candidateName = try makeRandomTempName(prefix: ".s", maxBytes: tempNameBudget)
        } catch {
          Darwin.close(listenFD)
          throw AgentControlPlaceError.socketCreationFailed(errno: EIO)
        }
        let candidatePath = "\(canonicalDirPath)/\(candidateName)"
        let pathBytes = Array(candidatePath.utf8)
        guard pathBytes.count <= maxPathBytes else {
          Darwin.close(listenFD)
          throw AgentControlPlaceError.socketPathTooLong(
            byteCount: pathBytes.count,
            maxBytes: maxPathBytes
          )
        }

        let (bindResult, bindErrno) = bindUnixSocket(listenFD, pathBytes: pathBytes)
        if bindResult == 0 {
          boundTempName = candidateName
          break
        }
        lastBindErrno = bindErrno
        if lastBindErrno != EADDRINUSE && lastBindErrno != EEXIST {
          Darwin.close(listenFD)
          throw AgentControlPlaceError.socketBindFailed(errno: lastBindErrno)
        }
      }

      guard let tempName = boundTempName else {
        Darwin.close(listenFD)
        throw AgentControlPlaceError.socketBindFailed(errno: lastBindErrno)
      }

      var unlinkTempOnError = true
      defer {
        if unlinkTempOnError {
          Darwin.unlinkat(dirFD, tempName, 0)
          Darwin.close(listenFD)
        }
      }

      guard fchmodat(dirFD, tempName, 0o600, AT_SYMLINK_NOFOLLOW) == 0 else {
        throw AgentControlPlaceError.socketPermissionFailed(errno: errno)
      }

      guard Darwin.listen(listenFD, backlog) == 0 else {
        throw AgentControlPlaceError.socketListenFailed(errno: errno)
      }

      var sockStat = stat()
      guard fstatat(dirFD, tempName, &sockStat, AT_SYMLINK_NOFOLLOW) == 0,
        (sockStat.st_mode & S_IFMT) == S_IFSOCK,
        sockStat.st_uid == geteuid()
      else {
        throw AgentControlPlaceError.socketMetadataInvalid
      }

      guard Darwin.renameat(dirFD, tempName, dirFD, finalName) == 0 else {
        throw AgentControlPlaceError.socketPublishFailed(errno: errno)
      }

      unlinkTempOnError = false
      return (listenFD, sockStat.st_dev, sockStat.st_ino)
    }

    static func bindUnixSocket(_ fd: Int32, pathBytes: [UInt8]) -> (Int32, Int32) {
      var address = sockaddr_un()
      address.sun_family = sa_family_t(AF_UNIX)
      let pathCapacity = MemoryLayout.size(ofValue: address.sun_path)
      guard pathBytes.count < pathCapacity else {
        return (-1, ENAMETOOLONG)
      }
      withUnsafeMutableBytes(of: &address.sun_path) { rawBuffer in
        rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)
        for (index, byte) in pathBytes.enumerated() {
          rawBuffer[index] = byte
        }
      }
      let pathOffset = MemoryLayout<sockaddr_un>.offset(of: \.sun_path) ?? 2
      let sockLength = socklen_t(pathOffset + pathBytes.count + 1)
      address.sun_len = UInt8(min(Int(sockLength), Int(UInt8.max)))
      return withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
          let rc = Darwin.bind(fd, sockPtr, sockLength)
          return (rc, errno)
        }
      }
    }

    static func configureNonBlockingDescriptor(_ fd: Int32) -> Bool {
      guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else { return false }
      let flags = fcntl(fd, F_GETFL)
      guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return false }
      var one: Int32 = 1
      guard
        setsockopt(
          fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0
      else {
        return false
      }
      return true
    }

    static func removeSocket(_ name: String, in folder: Int32, ifStill identity: FileIdentity) {
      var file = stat()
      guard fstatat(folder, name, &file, AT_SYMLINK_NOFOLLOW) == 0,
        FileIdentity(device: file.st_dev, number: file.st_ino) == identity
      else { return }
      _ = Darwin.unlinkat(folder, name, 0)
    }
  }
#endif
