// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation

/// The place where Shaar and its tool meet, and one connection between them. A message is one line
/// of JSON. Only programs of the same user get in: the folder is theirs alone, and both ends ask the
/// system who the other one is.
public struct AgentSocket: Sendable {
  public static let longestLine = 64 * 1024 * 1024

  /// `nil` if the system names no folder for this user.
  public static func path(isPreview: Bool = false) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    guard confstr(_CS_DARWIN_USER_CACHE_DIR, &buffer, buffer.count) > 0 else { return nil }
    let folder = String(
      decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    return folder + (isPreview ? "shaar-preview" : "shaar") + "/control.sock"
  }

  public let descriptor: Int32

  /// Takes over a connection that is open already. `nil` if it is from another user, or if the
  /// other end has gone: the system does not set the option then, and a word to it would end Shaar.
  public init?(connected descriptor: Int32) {
    var user = uid_t.max
    var group = gid_t.max
    guard getpeereid(descriptor, &user, &group) == 0, user == geteuid() else { return nil }
    var isOn: Int32 = 1
    let size = socklen_t(MemoryLayout<Int32>.size)
    guard setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &isOn, size) == 0 else { return nil }
    self.descriptor = descriptor
  }

  /// `nil` if nobody listens there.
  public static func connect(to path: String) -> AgentSocket? { try? open(path) }

  /// Says why there is no connection.
  public static func open(_ path: String) throws(POSIXError) -> AgentSocket {
    errno = 0
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    let cloexecOK = descriptor >= 0 && fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0
    let isThere =
      cloexecOK && withAddress(path) { Darwin.connect(descriptor, $0, $1) } == 0
    let problem = POSIXErrorCode(rawValue: errno) ?? .ENOENT
    if isThere, let connection = AgentSocket(connected: descriptor) { return connection }
    if descriptor >= 0 { Darwin.close(descriptor) }
    throw POSIXError(problem)
  }

  /// The descriptor that takes callers. `nil` if another Shaar listens there or it cannot be made.
  public static func listen(at path: String) -> Int32? {
    let folder = URL(filePath: path).deletingLastPathComponent().path
    guard mkdir(folder, 0o700) == 0 || errno == EEXIST else { return nil }
    var st = stat()
    guard lstat(folder, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR, chmod(folder, 0o700) == 0
    else {
      return nil
    }
    if let other = connect(to: path) {
      other.close()
      return nil
    }
    unlink(path)
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { return nil }
    guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0,
      withAddress(path, { bind(descriptor, $0, $1) }) == 0,
      chmod(path, 0o600) == 0,
      Darwin.listen(descriptor, 64) == 0
    else {
      Darwin.close(descriptor)
      return nil
    }
    return descriptor
  }

  /// -1 for a path that is too long.
  private static func withAddress(
    _ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32
  ) -> Int32 {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8) + [0]
    guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return -1 }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    return withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
  }

  // MARK: - Lines

  /// `false` if the other end has gone.
  public func send(_ message: some Encodable) -> Bool {
    guard var payload = try? JSONEncoder().encode(message) else { return false }
    payload.append(UInt8(ascii: "\n"))
    return payload.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return true }
      var offset = 0
      while offset < raw.count {
        let count = Darwin.write(descriptor, base.advanced(by: offset), raw.count - offset)
        if count > 0 {
          offset += count
        } else if errno != EINTR {
          return false
        }
      }
      return true
    }
  }

  /// Waits for the next line. `nil` if the other end has gone or sends no end of a line. Neither
  /// side writes before it has the answer, so nothing after the line gets lost.
  public func readLine() -> Data? {
    var line = Data()
    var buffer = [UInt8](repeating: 0, count: 256 * 1024)
    while line.count < Self.longestLine {
      let count = Darwin.read(descriptor, &buffer, buffer.count)
      if count < 0, errno == EINTR { continue }
      guard count > 0 else { return nil }
      line.append(contentsOf: buffer[..<count])
      if buffer[count - 1] == UInt8(ascii: "\n") { return line }
    }
    return nil
  }

  /// Whether the other end is still there. Waits up to this long to find out that it is not.
  public func isOpen(after milliseconds: Int32) -> Bool {
    var state = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
    guard poll(&state, 1, milliseconds) > 0 else { return true }
    var byte: UInt8 = 0
    return recv(descriptor, &byte, 1, MSG_PEEK) > 0
  }

  /// Wakes whoever waits for a line.
  public func hangUp() { shutdown(descriptor, SHUT_RDWR) }

  /// Does the same, but the other end can still be told something.
  public func stopReading() { shutdown(descriptor, SHUT_RD) }

  public func close() { Darwin.close(descriptor) }
}
