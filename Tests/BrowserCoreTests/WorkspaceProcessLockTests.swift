// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

private func temporaryWorkspaceLockDirectory() -> URL {
  FileManager.default.temporaryDirectory.appending(
    path: "shaar-workspace-lock-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)")
}

@Test func workspaceLockExcludesOtherDescriptorsAndReleasesWithoutDeletingItsFile() throws {
  let root = temporaryWorkspaceLockDirectory()
  var owner: WorkspaceProcessLock?
  var successor: WorkspaceProcessLock?
  defer {
    successor = nil
    owner = nil
    try? FileManager.default.removeItem(at: root)
  }
  owner = try WorkspaceProcessLock(directory: root)
  let path = root.appending(path: "workspace.lock")
  let original = try Data(contentsOf: path)
  #expect(throws: WorkspaceLockError.self) { _ = try WorkspaceProcessLock(directory: root) }
  #expect(try Data(contentsOf: path) == original)
  #expect(owner != nil)
  owner?.release()
  owner = nil
  successor = try WorkspaceProcessLock(directory: root)
  withExtendedLifetime(successor) {
    #expect(FileManager.default.fileExists(atPath: path.path))
  }
}

@Test func workspaceLockRejectsSymlinksWithoutTouchingTheirTargets() throws {
  let root = temporaryWorkspaceLockDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let target = root.appending(path: "original")
  let bytes = Data("preserve".utf8)
  try bytes.write(to: target)
  try FileManager.default.createSymbolicLink(
    at: root.appending(path: "workspace.lock"), withDestinationURL: target)
  #expect(throws: (any Error).self) { _ = try WorkspaceProcessLock(directory: root) }
  #expect(try Data(contentsOf: target) == bytes)
}

@Test func workspaceLockRestrictsExistingDirectoryPermissions() throws {
  let root = temporaryWorkspaceLockDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: root.path)

  let lock = try WorkspaceProcessLock(directory: root)
  let mode = try #require(
    FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions] as? Int)
  #expect(mode == 0o700)
  withExtendedLifetime(lock) {}
}

@Test func geometrySurvivesCatalogProjectionAndOldSnapshotsCanOmitIt() throws {
  var workspace = try BrowserWorkspace(session: .fresh())
  let id = workspace.windows[0].id
  let geometry = WorkspaceWindowGeometry(x: 10, y: 20, width: 900, height: 650)
  try workspace.setGeometry(geometry, for: id)
  let second = try workspace.addWindow(from: id)
  let otherGeometry = WorkspaceWindowGeometry(x: 40, y: 60, width: 1000, height: 700)
  try workspace.setGeometry(otherGeometry, for: second)
  var session = workspace.windows[0].session
  _ = session.updateSpace(session.selectedSpaceID, name: "Renamed", tint: .forest)
  try workspace.updateWindow(id, session: session)
  #expect(workspace.window(id)?.geometry == geometry)
  #expect(workspace.window(second)?.geometry == otherGeometry)
  let before = workspace
  #expect(throws: WorkspaceError.self) {
    try workspace.setGeometry(WorkspaceWindowGeometry(x: 0, y: 0, width: 10, height: 10), for: id)
  }
  #expect(workspace == before)
  var wire = try #require(
    JSONSerialization.jsonObject(with: JSONEncoder().encode(workspace)) as? [String: Any])
  var windows = try #require(wire["windows"] as? [[String: Any]])
  windows[0]["geometry"] = nil
  wire["windows"] = windows
  let decoded = try JSONDecoder().decode(
    BrowserWorkspace.self, from: JSONSerialization.data(withJSONObject: wire))
  #expect(decoded.windows[0].geometry == nil && decoded.windows[0].session == session)
}

@Test func workspaceLockRejectsHardLinkedLockFiles() throws {
  let root = temporaryWorkspaceLockDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let original = root.appending(path: "original")
  try Data().write(to: original)
  try FileManager.default.linkItem(at: original, to: root.appending(path: "workspace.lock"))
  #expect(throws: WorkspaceLockError.invalidFile) {
    _ = try WorkspaceProcessLock(directory: root)
  }
}

@Test func workspaceLockReleaseLetsTheSameFileBeLockedAgain() throws {
  let root = temporaryWorkspaceLockDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  for _ in 0..<50 {
    let lock = try WorkspaceProcessLock(directory: root)
    lock.release()
  }
  let held = try WorkspaceProcessLock(directory: root)
  defer { held.release() }
  var rejected = false
  do { _ = try WorkspaceProcessLock(directory: root) } catch WorkspaceLockError.inUse {
    rejected = true
  }
  #expect(rejected)
}

/// A child process that is just being started has a copy of every open file for a moment.
@Test func workspaceLockIsFreeAlthoughAChildStillHasACopy() throws {
  let root = temporaryWorkspaceLockDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let lock = try WorkspaceProcessLock(directory: root)
  let copy = try copyOfOpenFile(at: root.appending(path: "workspace.lock"))
  defer { close(copy) }
  lock.release()
  try WorkspaceProcessLock(directory: root).release()
}

private func copyOfOpenFile(at url: URL) throws -> Int32 {
  var wanted = stat()
  try #require(stat(url.path, &wanted) == 0)
  let original = try #require(
    (0..<getdtablesize()).first { descriptor in
      var file = stat()
      return fstat(descriptor, &file) == 0 && file.st_dev == wanted.st_dev
        && file.st_ino == wanted.st_ino
    })
  let copy = fcntl(original, F_DUPFD_CLOEXEC, 0)
  try #require(copy >= 0)
  return copy
}

@Test func workspaceLockErrorsDescribeTheConflict() {
  #expect(WorkspaceLockError.inUse.errorDescription?.contains(ProductIdentity.name) == true)
  #expect(WorkspaceLockError.invalidFile.errorDescription == "The workspace lock file is invalid.")
}
