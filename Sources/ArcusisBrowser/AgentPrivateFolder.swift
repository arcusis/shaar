// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Foundation

  enum AgentPrivateFolderError: Error, Equatable {
    /// A link, a pipe, a file of somebody else or one that is far too large.
    case unsafeFile
    /// A folder that is not empty lies where a file belongs.
    case folderInTheWay(String)
    case failed(errno: Int32)
  }

  /// Holds other copies of Shaar off until it is closed. It also ends with the process.
  struct AgentFolderLock: Sendable {
    let file: FileHandle

    func close() throws {
      // Closing is not enough: a child process that is just being started still has a copy.
      flock(file.fileDescriptor, LOCK_UN)
      try file.close()
    }
  }

  /// An open folder of the user that nobody else can open. It never follows a link.
  final class AgentPrivateFolder {
    /// For a file that somebody else is just creating.
    private static let (tries, patience) = (100, Duration.milliseconds(500))

    private let descriptor: Int32

    init(at url: URL) throws {
      descriptor = try AgentControlPlace.openHardenedDirectory(at: url).0
    }

    /// Creates nothing. `nil` only if there is no such folder.
    convenience init?(ifPresentAt url: URL) throws {
      var facts = stat()
      guard lstat(url.path, &facts) == 0 else {
        guard errno == ENOENT else { throw AgentPrivateFolderError.failed(errno: errno) }
        return nil
      }
      try self.init(at: url)
    }

    deinit { Darwin.close(descriptor) }

    func openForReading(_ name: String, maxBytes: Int) throws -> FileHandle? {
      try open(name, O_RDONLY, maxBytes: maxBytes)
    }

    func openForAppending(_ name: String, maxBytes: Int) throws -> FileHandle {
      try create(name, O_APPEND, maxBytes: maxBytes)
    }

    /// Whoever reads meanwhile sees the old content or the new one, and so does a Mac that lost
    /// its power.
    func replace(_ name: String, with data: Data) throws {
      let draft = draft(of: name)
      try remove(draft)
      let file = try create(draft, O_EXCL, maxBytes: 0)
      try file.write(contentsOf: data)
      try file.synchronize()
      try removeFolder(name)
      try rename(draft, to: name)
    }

    /// Any program of the user can hold the lock, so this waits only for a moment.
    /// What is in the file does not matter.
    func lock(_ name: String, patience: Duration) throws -> AgentFolderLock {
      let end = ContinuousClock.now + patience
      while true {
        let file = try create(name, 0, maxBytes: .max)
        if flock(file.fileDescriptor, LOCK_EX | LOCK_NB) == 0 {
          // Somebody could have deleted the file meanwhile. Its lock would hold nobody off.
          if isStill(name, file) { return AgentFolderLock(file: file) }
        } else if errno != EWOULDBLOCK, errno != EINTR {
          throw AgentPrivateFolderError.failed(errno: errno)
        }
        guard ContinuousClock.now < end else {
          throw AgentPrivateFolderError.failed(errno: EWOULDBLOCK)
        }
        usleep(5_000)
      }
    }

    private func isStill(_ name: String, _ file: FileHandle) -> Bool {
      var (opened, now) = (stat(), stat())
      return fstat(file.fileDescriptor, &opened) == 0
        && fstatat(descriptor, name, &now, AT_SYMLINK_NOFOLLOW) == 0
        && (opened.st_dev, opened.st_ino) == (now.st_dev, now.st_ino)
    }

    /// A draft can stay behind after a crash.
    func draft(of name: String) -> String { name + ".new" }

    func rename(_ name: String, to other: String) throws {
      guard renameat(descriptor, name, descriptor, other) == 0 else {
        throw AgentPrivateFolderError.failed(errno: errno)
      }
    }

    /// Removes a link and not what it leads to. Of folders only an empty one is removed.
    func remove(_ name: String) throws {
      try removeFolder(name)
      guard unlinkat(descriptor, name, 0) == 0 || errno == ENOENT else {
        throw AgentPrivateFolderError.failed(errno: errno)
      }
    }

    private func removeFolder(_ name: String) throws {
      guard unlinkat(descriptor, name, AT_REMOVEDIR) != 0 else { return }
      if errno == ENOTEMPTY { throw AgentPrivateFolderError.folderInTheWay(name) }
    }

    /// If two programs create the same file at the same moment, macOS tells one of them that there
    /// is no such file. The next try finds it.
    private func create(_ name: String, _ flags: Int32, maxBytes: Int) throws -> FileHandle {
      let end = ContinuousClock.now + Self.patience
      for _ in 0..<Self.tries {
        if let file = try open(name, O_RDWR | O_CREAT | flags, maxBytes: maxBytes) { return file }
        guard isStillThere, ContinuousClock.now < end else { break }
      }
      throw AgentPrivateFolderError.failed(errno: ENOENT)
    }

    /// Whether the open folder is the one at its place, and was neither deleted nor replaced.
    private var isStillThere: Bool {
      var place = [CChar](repeating: 0, count: Int(MAXPATHLEN))
      var (opened, now) = (stat(), stat())
      return fcntl(descriptor, F_GETPATH, &place) == 0 && fstat(descriptor, &opened) == 0
        && lstat(place, &now) == 0
        && (opened.st_dev, opened.st_ino) == (now.st_dev, now.st_ino)
    }

    private func open(_ name: String, _ flags: Int32, maxBytes: Int) throws -> FileHandle? {
      let opened = openat(descriptor, name, flags | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
      guard opened >= 0 else {
        switch errno {
        case ENOENT: return nil
        case ELOOP, ENXIO: throw AgentPrivateFolderError.unsafeFile
        default: throw AgentPrivateFolderError.failed(errno: errno)
        }
      }
      let file = FileHandle(fileDescriptor: opened, closeOnDealloc: true)
      var facts = stat()
      guard fstat(opened, &facts) == 0 else {
        throw AgentPrivateFolderError.failed(errno: errno)
      }
      // Somebody deleted the file since it was opened, so there is no such file any more.
      if facts.st_nlink == 0 { return nil }
      guard facts.st_mode & S_IFMT == S_IFREG,
        facts.st_nlink == 1, facts.st_uid == geteuid(), facts.st_size <= maxBytes,
        fchmod(opened, 0o600) == 0
      else { throw AgentPrivateFolderError.unsafeFile }
      return file
    }
  }
#endif
