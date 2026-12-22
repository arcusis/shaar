// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Foundation

  /// Reads and writes a connection with a deadline. Whatever goes wrong ends the conversation, so
  /// there is only one kind of failure.
  struct AgentSocket: Sendable {
    let descriptor: Int32

    /// Nothing waits to be read, and the other end is still there.
    var isQuiet: Bool {
      var byte: UInt8 = 0
      return recv(descriptor, &byte, 1, MSG_PEEK | MSG_DONTWAIT) < 0
        && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR)
    }

    static func prepare(_ descriptor: Int32) -> Bool {
      AgentControlPlace.configureNonBlockingDescriptor(descriptor)
    }

    /// The time is for the whole message, so a caller cannot take one byte after the other.
    func send(_ data: Data, patience: Duration) -> Bool {
      let deadline = ContinuousClock.now + patience
      var rest = data[...]
      while !rest.isEmpty {
        let sent = rest.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
        if sent > 0 {
          rest = rest.dropFirst(sent)
        } else if errno == EAGAIN || errno == EWOULDBLOCK {
          guard wait(for: POLLOUT, until: deadline) else { return false }
        } else if errno != EINTR {
          return false
        }
      }
      return true
    }

    /// `nil` when the deadline passed, the other end hung up, or it passed on an open file.
    func receive(upTo count: Int, until deadline: ContinuousClock.Instant) -> Data? {
      var buffer = [UInt8](repeating: 0, count: min(max(count, 1), 64 * 1024))
      while wait(for: POLLIN, until: deadline) {
        switch receive(into: &buffer) {
        case .bytes(let count): return Data(buffer[..<count])
        case .nothingYet: continue
        case .ended: return nil
        }
      }
      return nil
    }

    private func wait(for event: Int32, until deadline: ContinuousClock.Instant) -> Bool {
      while true {
        let left = ContinuousClock.now.duration(to: deadline)
        guard left > .zero else { return false }
        var item = pollfd(fd: descriptor, events: Int16(event), revents: 0)
        let ready = poll(&item, 1, Int32(min(left / .milliseconds(1), 60_000)) + 1)
        if ready > 0 { return true }
        if ready < 0, errno != EINTR { return false }
      }
    }

    // MARK: - Open files sent along

    private enum Received {
      case bytes(Int)
      case nothingYet
      case ended
    }

    /// A message can carry open files, at most 512. They are closed at once, or a caller could use
    /// up all the files Shaar may open.
    private func receive(into buffer: inout [UInt8]) -> Received {
      let control = UnsafeMutableRawBufferPointer.allocate(
        byteCount: 4096, alignment: MemoryLayout<cmsghdr>.alignment)
      defer { control.deallocate() }
      control.initializeMemory(as: UInt8.self, repeating: 0)

      var message = msghdr()
      let count = buffer.withUnsafeMutableBytes { data in
        var part = iovec(iov_base: data.baseAddress, iov_len: data.count)
        return withUnsafeMutablePointer(to: &part) { part in
          message.msg_iov = part
          message.msg_iovlen = 1
          message.msg_control = control.baseAddress
          message.msg_controllen = socklen_t(control.count)
          return recvmsg(descriptor, &message, 0)
        }
      }
      if count < 0 {
        return errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR ? .nothingYet : .ended
      }
      if message.msg_controllen > 0 || message.msg_flags & MSG_CTRUNC != 0 {
        Self.closeFiles(in: control, length: Int(message.msg_controllen))
        return .ended
      }
      return count == 0 ? .ended : .bytes(count)
    }

    private static func closeFiles(in control: UnsafeMutableRawBufferPointer, length: Int) {
      let end = min(length, control.count)
      let headerSize = aligned(MemoryLayout<cmsghdr>.size)
      var offset = 0
      while offset + headerSize <= end {
        let header = control.load(fromByteOffset: offset, as: cmsghdr.self)
        let size = Int(header.cmsg_len)
        guard size >= headerSize else { return }
        if header.cmsg_level == SOL_SOCKET, header.cmsg_type == SCM_RIGHTS {
          let last = min(offset + size, end) - MemoryLayout<Int32>.size
          for place in stride(from: offset + headerSize, through: last, by: 4) {
            Darwin.close(control.loadUnaligned(fromByteOffset: place, as: Int32.self))
          }
        }
        offset += aligned(size)
      }
    }

    private static func aligned(_ size: Int) -> Int { (size + 3) & ~3 }
  }
#endif
