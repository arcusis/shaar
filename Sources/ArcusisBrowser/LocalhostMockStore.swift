// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import CryptoKit
import Foundation

/// One store per inspector. Private sessions never resolve a disk path. The inspector's
/// bug report reads only page diagnostics and has no reference to this store.
final class LocalhostMockStore {
  private let directory: URL?
  private var memory: [String: [LocalhostMockRule]] = [:]
  static let maximumBytes = 192 * 1024

  init(profileID: UUID, isPrivate: Bool, root: URL? = nil) {
    if isPrivate {
      directory = nil
    } else {
      let base =
        root ?? URL.applicationSupportDirectory.appending(path: ProductIdentity.dataFolderName)
      directory = base.appending(path: "Profiles/\(profileID.uuidString)/DevMocks")
    }
  }

  private func file(_ origin: String) -> URL? {
    let hash = SHA256.hash(data: Data(origin.utf8)).map { String(format: "%02x", $0) }.joined()
    return directory?.appending(path: "\(hash).json")
  }

  func load(origin: String) throws -> [LocalhostMockRule] {
    guard let path = file(origin) else { return memory[origin] ?? [] }
    guard FileManager.default.fileExists(atPath: path.path) else { return [] }
    let handle = try FileHandle(forReadingFrom: path)
    defer { try? handle.close() }
    let data = try handle.read(upToCount: Self.maximumBytes + 1) ?? Data()
    guard data.count <= Self.maximumBytes else { throw CocoaError(.fileReadTooLarge) }
    let rules = try JSONDecoder().decode([LocalhostMockRule].self, from: data)
    try validate(rules, origin: origin)
    return rules
  }

  private func validate(_ rules: [LocalhostMockRule], origin: String) throws {
    guard Set(rules.map(\.id)).count == rules.count,
      rules.allSatisfy({ $0.originScope == origin && $0.valid })
    else { throw CocoaError(.fileReadCorruptFile) }
  }

  func save(_ rules: [LocalhostMockRule], origin: String) throws {
    try validate(rules, origin: origin)
    let data = try JSONEncoder().encode(rules)
    guard data.count <= Self.maximumBytes else { throw CocoaError(.fileWriteOutOfSpace) }
    guard let directory, let path = file(origin) else {
      memory[origin] = rules
      return
    }
    let manager = FileManager.default
    try manager.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    // Create with restrictive permissions before writing any payload. Rename atomically
    // so a failed save cannot leave a partial file or alter an existing file's mode.
    let temporary = directory.appending(path: UUID().uuidString)
    guard
      manager.createFile(
        atPath: temporary.path, contents: nil,
        attributes: [.posixPermissions: 0o600])
    else { throw CocoaError(.fileWriteUnknown) }
    defer { try? manager.removeItem(at: temporary) }
    let handle = try FileHandle(forWritingTo: temporary)
    try handle.write(contentsOf: data)
    try handle.close()
    guard rename(temporary.path, path.path) == 0 else { throw POSIXError(.EIO) }
  }
}
