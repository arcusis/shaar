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
  enum InheritedConnections {
    static func letGo(
      of descriptors: [Int32] = openDescriptors(),
      standard: Set<Int32> = [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO]
    ) {
      for descriptor in descriptors where isSocket(descriptor) {
        if standard.contains(descriptor) {
          replaceWithNothing(descriptor)
        } else {
          Darwin.close(descriptor)
        }
      }
    }

    static func isSocket(_ descriptor: Int32) -> Bool {
      var file = stat()
      return fstat(descriptor, &file) == 0 && (file.st_mode & S_IFMT) == S_IFSOCK
    }

    /// The number stays in use. Otherwise the next file Shaar opens would get it, and everything
    /// written to the standard output would end up in that file.
    static func replaceWithNothing(_ descriptor: Int32) {
      let nothing = Darwin.open("/dev/null", O_RDWR)
      guard nothing >= 0 else { return }
      dup2(nothing, descriptor)
      if nothing != descriptor { Darwin.close(nothing) }
    }

    static func openDescriptors() -> [Int32] {
      let entry = MemoryLayout<proc_fdinfo>.stride
      let needed = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, nil, 0)
      guard needed > 0 else { return [] }
      var list = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / entry + 16)
      let used = proc_pidinfo(
        getpid(), PROC_PIDLISTFDS, 0, &list, Int32(list.count * entry))
      return list.prefix(max(0, Int(used)) / entry).map(\.proc_fd)
    }
  }
#endif
