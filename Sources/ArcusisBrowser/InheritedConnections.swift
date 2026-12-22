// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin

  /// Connections the program that started Shaar left open in it.
  ///
  /// The system names the program that used a connection last. If Shaar kept such a connection and
  /// wrote to it, a program could show Shaar at the other end and answer in its place. So Shaar
  /// lets go of all of them first, before it opens anything itself.
  ///
  /// Files and pipes stay open. The system may have opened some of them itself before Shaar starts,
  /// and it stops a program that closes one of those.
  ///
  /// Shaar starts in any case. If it could not find or let go of one of them, `areGone` stays false
  /// and AI control has to stay off until the next start.
  enum InheritedConnections {
    /// What Shaar asks the system. Each call fails the way the system reports it.
    struct SystemCalls {
      var listOpenFiles: (UnsafeMutableRawPointer?, Int32) -> Int32 = {
        proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, $0, $1)
      }
      var look: (Int32, inout stat) -> Int32 = { fstat($0, &$1) }
      var openNothing: () -> Int32 = { Darwin.open("/dev/null", O_RDWR) }
    }

    /// True only if Shaar let go of every such connection when it started. AI control may be on only
    /// then.
    @MainActor private(set) static var areGone = false

    @MainActor static func letGo(calls: SystemCalls = SystemCalls()) {
      areGone = openDescriptors(calls: calls).map { letGo(of: $0, calls: calls) } ?? false
    }

    /// Goes on after a failure, so that as few as possible stay open. False if one may be left.
    static func letGo(
      of descriptors: [Int32],
      standard: Set<Int32> = [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO],
      calls: SystemCalls = SystemCalls()
    ) -> Bool {
      var isComplete = true
      for descriptor in descriptors {
        guard let isSocket = isSocket(descriptor, calls: calls) else {
          isComplete = false
          continue
        }
        guard isSocket else { continue }
        let isGone =
          standard.contains(descriptor)
          ? replaceWithNothing(descriptor, calls: calls) : Darwin.close(descriptor) == 0
        if !isGone { isComplete = false }
      }
      return isComplete
    }

    /// `nil` if the system does not say. A number that is not in use any more is no connection.
    private static func isSocket(_ descriptor: Int32, calls: SystemCalls) -> Bool? {
      var file = stat()
      guard calls.look(descriptor, &file) == 0 else { return errno == EBADF ? false : nil }
      return (file.st_mode & S_IFMT) == S_IFSOCK
    }

    /// The number stays in use. Otherwise the next file Shaar opens would get it, and everything
    /// written to the standard output would end up in that file.
    private static func replaceWithNothing(_ descriptor: Int32, calls: SystemCalls) -> Bool {
      let nothing = calls.openNothing()
      guard nothing >= 0 else { return false }
      defer { if nothing != descriptor { Darwin.close(nothing) } }
      return dup2(nothing, descriptor) >= 0
    }

    /// `nil` if the system does not list them, or lists so many that some may be missing.
    static func openDescriptors(calls: SystemCalls = SystemCalls()) -> [Int32]? {
      let entry = MemoryLayout<proc_fdinfo>.stride
      let needed = calls.listOpenFiles(nil, 0)
      guard needed > 0 else { return nil }
      var list = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / entry + 16)
      let size = Int32(list.count * entry)
      let used = calls.listOpenFiles(&list, size)
      guard used > 0, used < size else { return nil }
      return list.prefix(Int(used) / entry).map(\.proc_fd)
    }
  }
#endif
