// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Foundation

  extension AgentControlPlace {
    // MARK: - Folder

    static let allowedSystemRootSymlinks: Set<String> = [
      "/tmp",
      "/var",
      "/etc",
    ]

    static func rejectDisallowedSymlinkAncestors(
      forPath rawPath: String,
      requireAllExist: Bool
    ) throws {
      guard !rawPath.isEmpty, rawPath.hasPrefix("/"), !rawPath.utf8.contains(0) else {
        throw AgentControlPlaceError.directoryOpenFailed(errno: EINVAL)
      }
      if rawPath.split(separator: "/").contains("..") {
        throw AgentControlPlaceError.directorySymlinkOrNotDirectory(errno: ELOOP)
      }
      let standardized = URL(fileURLWithPath: rawPath).standardizedFileURL.path
      let parts = standardized.split(separator: "/").map(String.init)
      var current = ""
      for (index, part) in parts.enumerated() {
        current += "/" + part
        var st = stat()
        if Darwin.lstat(current, &st) != 0 {
          let code = errno
          if code == ENOENT && !requireAllExist {
            break
          }
          throw AgentControlPlaceError.directoryOpenFailed(errno: code)
        }
        if (st.st_mode & S_IFMT) == S_IFLNK {
          let normalized = current.precomposedStringWithCanonicalMapping.lowercased()
          if index == 0 && allowedSystemRootSymlinks.contains(normalized) {
            continue
          }
          throw AgentControlPlaceError.directorySymlinkOrNotDirectory(errno: ELOOP)
        }
      }
    }

    static func expectedCanonicalDirectoryPath(for standardizedPath: String) -> String {
      var trimmed = standardizedPath
      while trimmed.count > 1 && trimmed.hasSuffix("/") {
        trimmed.removeLast()
      }
      let lower = trimmed.precomposedStringWithCanonicalMapping.lowercased()
      for rootLink in allowedSystemRootSymlinks {
        if lower == rootLink || lower.hasPrefix(rootLink + "/") {
          var st = stat()
          if Darwin.lstat(rootLink, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
            let suffix = String(trimmed.dropFirst(rootLink.count))
            return "/private" + rootLink + suffix
          }
        }
      }
      return trimmed
    }

    static func openHardenedDirectory(at directoryURL: URL) throws -> (Int32, String) {
      let dirPath = directoryURL.path
      let standardizedDirPath = directoryURL.standardizedFileURL.path
      try rejectDisallowedSymlinkAncestors(forPath: dirPath, requireAllExist: false)

      let parentURL = directoryURL.deletingLastPathComponent()
      if !parentURL.path.isEmpty && !FileManager.default.fileExists(atPath: parentURL.path) {
        do {
          try FileManager.default.createDirectory(
            at: parentURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
          )
        } catch {
          throw AgentControlPlaceError.directoryCreationFailed(errno: EIO)
        }
      }

      if Darwin.mkdir(dirPath, 0o700) != 0 && errno != EEXIST {
        throw AgentControlPlaceError.directoryCreationFailed(errno: errno)
      }

      try rejectDisallowedSymlinkAncestors(forPath: dirPath, requireAllExist: true)

      let dirFD = Darwin.open(dirPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard dirFD >= 0 else {
        let code = errno
        // On Darwin, open(..., O_DIRECTORY | O_NOFOLLOW) on a symlink returns ENOTDIR (20)
        // as well as ELOOP (62) depending on path structure; reject both explicitly.
        if code == ELOOP || code == ENOTDIR {
          throw AgentControlPlaceError.directorySymlinkOrNotDirectory(errno: code)
        }
        throw AgentControlPlaceError.directoryOpenFailed(errno: code)
      }

      var dirStat = stat()
      guard fstat(dirFD, &dirStat) == 0 else {
        let code = errno
        Darwin.close(dirFD)
        throw AgentControlPlaceError.directoryOpenFailed(errno: code)
      }
      guard (dirStat.st_mode & S_IFMT) == S_IFDIR else {
        Darwin.close(dirFD)
        throw AgentControlPlaceError.directoryNotDirectory
      }
      let expectedUID = geteuid()
      guard dirStat.st_uid == expectedUID else {
        Darwin.close(dirFD)
        throw AgentControlPlaceError.directoryOwnershipMismatch(
          expected: expectedUID, actual: dirStat.st_uid)
      }

      do {
        try rejectDisallowedSymlinkAncestors(forPath: dirPath, requireAllExist: true)
      } catch {
        Darwin.close(dirFD)
        throw error
      }

      var pathBuffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
      let (getPathResult, getPathErrno): (Int32, Int32) = pathBuffer.withUnsafeMutableBytes {
        rawBuffer in
        guard let base = rawBuffer.baseAddress else { return (-1, EIO) }
        let rc = fcntl(dirFD, F_GETPATH, base)
        return (rc, errno)
      }
      guard getPathResult == 0 else {
        Darwin.close(dirFD)
        throw AgentControlPlaceError.directoryCanonicalPathFailed(errno: getPathErrno)
      }
      let nulIndex = pathBuffer.firstIndex(of: 0) ?? pathBuffer.count
      let canonicalPath = String(decoding: pathBuffer[..<nulIndex], as: UTF8.self)
      let expectedCanonical = expectedCanonicalDirectoryPath(for: standardizedDirPath)
      guard canonicalPath == expectedCanonical else {
        Darwin.close(dirFD)
        throw AgentControlPlaceError.directoryPathMismatch(
          expected: expectedCanonical, actual: canonicalPath)
      }
      guard fchmod(dirFD, 0o700) == 0 else {
        let code = errno
        Darwin.close(dirFD)
        throw AgentControlPlaceError.directoryPermissionFailed(errno: code)
      }

      return (dirFD, canonicalPath)
    }

    // MARK: - Lock

    static func acquireLockFile(in dirFD: Int32) throws -> Int32 {
      let lockFD = Darwin.openat(
        dirFD, lockFilename, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
      guard lockFD >= 0 else {
        throw AgentControlPlaceError.lockFileOpenFailed(errno: errno)
      }

      let expectedUID = geteuid()
      var lockStat = stat()
      guard fstat(lockFD, &lockStat) == 0 else {
        let code = errno
        Darwin.close(lockFD)
        throw AgentControlPlaceError.lockFileOpenFailed(errno: code)
      }
      guard (lockStat.st_mode & S_IFMT) == S_IFREG,
        lockStat.st_nlink == 1,
        lockStat.st_uid == expectedUID
      else {
        Darwin.close(lockFD)
        throw AgentControlPlaceError.lockFileInvalidMetadata
      }
      guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else {
        Darwin.close(lockFD)
        throw AgentControlPlaceError.lockFileBusy
      }

      // Re-verify the directory entry still refers to the locked inode after flock() so an
      // unlink/replace race cannot leave us holding a lock on an orphaned file.
      var currentStat = stat()
      guard fstatat(dirFD, lockFilename, &currentStat, AT_SYMLINK_NOFOLLOW) == 0,
        (currentStat.st_mode & S_IFMT) == S_IFREG,
        currentStat.st_nlink == 1,
        currentStat.st_uid == expectedUID,
        currentStat.st_dev == lockStat.st_dev,
        currentStat.st_ino == lockStat.st_ino
      else {
        Darwin.close(lockFD)
        throw AgentControlPlaceError.lockFileInvalidMetadata
      }
      guard fchmod(lockFD, 0o600) == 0 else {
        let code = errno
        Darwin.close(lockFD)
        throw AgentControlPlaceError.lockFileOpenFailed(errno: code)
      }
      return lockFD
    }
  }
#endif
