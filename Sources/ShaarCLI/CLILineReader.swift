// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Dispatch
import Foundation

/// Reads lines from a file descriptor. A line that is too long is reported but never kept.
struct CLILineReader {
  enum Line: Equatable {
    case complete(Data)
    case tooLong
  }

  private static let queue = DispatchQueue(label: "com.arcusis.browser.cli.input")

  let fd: Int32
  let maxLineBytes: Int
  /// Bytes that were read but not yet returned.
  private var unread = Data()

  init(fd: Int32, maxLineBytes: Int) {
    self.fd = fd
    self.maxLineBytes = maxLineBytes
  }

  /// The next line that is not empty, or `nil` at the end. A last line without a line break is
  /// incomplete and left out.
  mutating func next() async -> Line? {
    var line = Data()
    var isTooLong = false
    while true {
      if unread.isEmpty { unread = await Self.read(from: fd) }
      guard !unread.isEmpty else { return nil }
      let end = unread.firstIndex(of: 0x0A)
      let part = unread[..<(end ?? unread.endIndex)]
      if line.count + part.count > maxLineBytes {
        isTooLong = true
        line = Data()
      } else if !isTooLong {
        line += part
      }
      unread = end.map { unread[($0 + 1)...] } ?? Data()
      guard end != nil else { continue }
      if isTooLong { return .tooLong }
      if line.contains(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D }) { return .complete(line) }
      line = Data()
    }
  }

  /// Waits outside of the threads that run the calls. An error counts as the end.
  private static func read(from fd: Int32) async -> Data {
    await withCheckedContinuation { continuation in
      queue.async {
        var bytes = [UInt8](repeating: 0, count: 65_536)
        var count = -1
        repeat {
          count = Darwin.read(fd, &bytes, bytes.count)
        } while count < 0 && (errno == EINTR || (errno == EAGAIN && isReadable(fd)))
        continuation.resume(returning: Data(bytes.prefix(max(0, count))))
      }
    }
  }

  private static func isReadable(_ fd: Int32) -> Bool {
    var waiting = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    return Darwin.poll(&waiting, 1, -1) >= 0 || errno == EINTR
  }
}
