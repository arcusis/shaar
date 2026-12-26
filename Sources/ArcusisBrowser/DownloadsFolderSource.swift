// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import CryptoKit
import Darwin
import Foundation
import Observation

/// Files in the Downloads folder, read once per folder change so Library lookups stay cheap.
@MainActor @Observable
final class DownloadsFolderSource {
  private(set) var files: [DownloadsFolderFile] = []
  @ObservationIgnored private var filesByID: [String: DownloadsFolderFile] = [:]
  @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
  @ObservationIgnored private var scan: Task<Void, Never>?
  @ObservationIgnored private var stopped = false
  @ObservationIgnored var onRefresh: (() -> Void)?
  let directoryURL: URL

  init(
    directory: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Downloads")
  ) {
    directoryURL = directory.standardizedFileURL
    Task { [weak self] in
      let descriptor = await Self.openDirectory(directory)
      guard let self, !self.stopped else {
        if descriptor >= 0 { close(descriptor) }
        return
      }
      if descriptor >= 0 { self.watch(descriptor) }
      self.refresh()
    }
  }

  @concurrent private static func openDirectory(_ directory: URL) async -> Int32 {
    open(directory.path, O_EVTONLY)
  }

  private func watch(_ descriptor: Int32) {
    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: descriptor, eventMask: [.write, .delete, .rename], queue: .main)
    source.setEventHandler { [weak self] in
      MainActor.assumeIsolated { self?.scheduleScan(debounce: true) }
    }
    source.setCancelHandler { close(descriptor) }
    watcher = source
    source.resume()
  }

  isolated deinit { stop() }

  func stop() {
    stopped = true
    watcher?.cancel()
    watcher = nil
    scan?.cancel()
    onRefresh = nil
  }

  func refresh() { scheduleScan(debounce: false) }

  private func scheduleScan(debounce: Bool) {
    guard !stopped else { return }
    scan?.cancel()
    scan = Task(priority: .utility) { [weak self, directoryURL] in
      if debounce { try? await Task.sleep(for: .milliseconds(225)) }
      guard !Task.isCancelled else { return }
      let result = await Self.read(directoryURL)
      guard let self, !Task.isCancelled else { return }
      self.filesByID = result.byID
      self.files = result.files
      self.onRefresh?()
    }
  }

  @concurrent private static func read(_ directory: URL) async
    -> (files: [DownloadsFolderFile], byID: [String: DownloadsFolderFile])
  {
    let urls =
      (try? FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: DownloadsFolderFile.resourceKeys,
        options: [.skipsHiddenFiles])) ?? []
    let root = directory.resolvingSymlinksInPath().standardizedFileURL
    let rootPath = root.path == "/" ? "/" : root.path + "/"
    var files: [DownloadsFolderFile] = []
    var byID: [String: DownloadsFolderFile] = [:]
    for url in urls {
      guard !Task.isCancelled else { break }
      guard let file = DownloadsFolderFile(url: url), file.url.path.hasPrefix(rootPath),
        byID[file.id] == nil
      else { continue }
      files.append(file)
      byID[file.id] = file
    }
    return (files, byID)
  }

  func readableURL(id: String) -> URL? {
    guard let file = filesByID[id], file.isReadable else { return nil }
    return file.url
  }

  func item(id: String, profileID: UUID) -> BrowserDownload? {
    filesByID[id].flatMap { $0.download(profileID: profileID) }
  }

  func items(profileID: UUID) -> [BrowserDownload] {
    files.compactMap { $0.download(profileID: profileID) }
  }
}

struct DownloadsFolderFile: Equatable, Sendable {
  static let resourceKeys: [URLResourceKey] = [
    .isRegularFileKey, .isHiddenKey, .fileSizeKey, .addedToDirectoryDateKey,
    .contentModificationDateKey, .isReadableKey,
  ]
  private static let partialExtensions: Set<String> = ["crdownload", "download", "part"]

  let url: URL
  /// Derived from the path, so an item keeps its id across refreshes.
  let id: String
  let isReadable: Bool
  let size: Double
  let added: Date

  @concurrent static func read(_ url: URL) async -> Self? { Self(url: url) }

  init?(url: URL) {
    let resolvedURL = url.resolvingSymlinksInPath().standardizedFileURL
    guard !Self.partialExtensions.contains(resolvedURL.pathExtension.lowercased()),
      let values = try? resolvedURL.resourceValues(forKeys: Set(Self.resourceKeys)),
      values.isRegularFile == true, values.isHidden != true
    else { return nil }
    self.url = resolvedURL
    id = Self.stableID(path: self.url.path)
    isReadable = values.isReadable == true
    size = Double(values.fileSize ?? 0)
    added = values.addedToDirectoryDate ?? values.contentModificationDate ?? .distantPast
  }

  private static func stableID(path: String) -> String {
    var bytes = Array(SHA256.hash(data: Data(path.utf8)).prefix(16))
    bytes[6] = (bytes[6] & 0x0F) | 0x50
    bytes[8] = (bytes[8] & 0x3F) | 0x80
    let uuid = UUID(
      uuid: (
        bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
        bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
      ))
    return uuid.uuidString.lowercased()
  }

  func download(profileID: UUID) -> BrowserDownload? {
    BrowserDownload(
      id: id, profileID: profileID, filename: url.lastPathComponent,
      path: url.path, sourceURL: "", state: .finished, paused: false, dangerous: false,
      offTheRecord: false, received: size, total: size,
      startTime: max(0, added.timeIntervalSince1970))
  }
}
