// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import CoreFoundation
import Darwin
import Foundation
import Observation

@MainActor @Observable
final class DownloadsModel {
  private(set) var records: [UUID: [String: BrowserDownload]] = [:]
  private var generatedFiles: [UUID: [String: DownloadsFolderFile]] = [:]
  @ObservationIgnored private var validations: [UUID: Task<Void, Never>] = [:]
  private var finishedFiles: [UUID: [String: FinishedFile]] = [:]
  private(set) var profileFolders: [UUID: DownloadsFolderSource] = [:]
  let folder: DownloadsFolderSource?
  private let profileDirectory: ((UUID) -> URL?)?

  init(folder: DownloadsFolderSource? = nil) {
    self.folder = folder
    profileDirectory = nil
  }

  init(profileDirectory: @escaping (UUID) -> URL?) {
    folder = nil
    self.profileDirectory = profileDirectory
  }

  private(set) var notices: [UUID: String] = [:]
  @ObservationIgnored var onCommand:
    ((DownloadAction, String, UUID, @escaping @MainActor @Sendable (String?) -> Void) -> Void)?

  static func commandFailure(
    for error: Error?, language: BrowserLanguage = .currentLaunchLanguage
  ) -> String? {
    guard error != nil else { return nil }
    return PanelsL10n.string(
      "Could not complete this download action. Try again.", language: language)
  }

  func items(in profileID: UUID) -> [BrowserDownload] {
    (records[profileID] ?? [:]).values.sorted {
      $0.startTime == $1.startTime ? $0.id < $1.id : $0.startTime > $1.startTime
    }
  }

  func hasActiveDownload(in profileID: UUID) -> Bool {
    (records[profileID] ?? [:]).values.contains { $0.state == .downloading }
  }

  func libraryItems(in profileID: UUID) -> [BrowserDownload] {
    let finished = finishedFiles[profileID] ?? [:]
    let browserItems = (records[profileID] ?? [:]).values.filter { item in
      item.state != .finished || finished[item.id] != nil
    }
    let paths = Set(
      browserItems.compactMap { finished[$0.id]?.url ?? $0.fileURL?.standardizedFileURL })
    let generated = (generatedFiles[profileID] ?? [:]).keys.compactMap {
      generatedItem(id: $0, profileID: profileID)
    }
    let local = Dictionary(
      (generated + (folderSource(for: profileID)?.items(profileID: profileID) ?? [])).map {
        ($0.id, $0)
      },
      uniquingKeysWith: { first, _ in first })
    let folderItems = local.values.filter {
      guard let url = $0.fileURL else { return false }
      return !paths.contains(url)
    }
    return (browserItems + folderItems).sorted {
      $0.startTime == $1.startTime ? $0.id < $1.id : $0.startTime > $1.startTime
    }
  }

  func libraryItem(id: String, profileID: UUID) -> BrowserDownload? {
    records[profileID]?[id] ?? generatedItem(id: id, profileID: profileID)
      ?? folderSource(for: profileID)?.item(id: id, profileID: profileID)
  }

  func isFolderItem(_ item: BrowserDownload, profileID: UUID) -> Bool {
    records[profileID]?[item.id] == nil
      && (generatedItem(id: item.id, profileID: profileID) == item
        || folderSource(for: profileID)?.item(id: item.id, profileID: profileID) == item)
  }

  private func generatedItem(id: String, profileID: UUID) -> BrowserDownload? {
    generatedFiles[profileID]?[id]?.download(profileID: profileID)
  }

  func registerGeneratedFile(_ file: DownloadsFolderFile, profileID: UUID) {
    generatedFiles[profileID, default: [:]][file.id] = file
    if validations[profileID] != nil { refreshFiles(in: profileID) }
    folderSource(for: profileID)?.refresh()
  }

  func removeProfile(_ profileID: UUID) {
    profileFolders.removeValue(forKey: profileID)?.stop()
    validations.removeValue(forKey: profileID)?.cancel()
    generatedFiles[profileID] = nil
    finishedFiles[profileID] = nil
    records[profileID] = nil
    notices[profileID] = nil
  }

  private func folderSource(for profileID: UUID) -> DownloadsFolderSource? {
    if let folder { return folder }
    let directory = profileDirectory?(profileID)?.standardizedFileURL
    if let source = profileFolders[profileID] {
      if source.directoryURL == directory { return source }
      source.stop()
      profileFolders[profileID] = nil
    }
    guard let directory else { return nil }
    let source = DownloadsFolderSource(directory: directory)
    source.onRefresh = { [weak self] in self?.refreshFiles(in: profileID) }
    profileFolders[profileID] = source
    return source
  }

  private struct FinishedFile: Sendable {
    let url: URL
    let canPreview: Bool
  }

  /// Directory changes also invalidate the engine history and generated-file metadata.
  func refreshFiles(in profileID: UUID) {
    validations[profileID]?.cancel()
    let directory = folder?.directoryURL ?? profileDirectory?(profileID)
    let items = records[profileID] ?? [:]
    let generated = generatedFiles[profileID] ?? [:]
    validations[profileID] = Task(priority: .utility) { [weak self] in
      guard !Task.isCancelled else { return }
      let result = await Self.validate(items, generated: generated, directory: directory)
      guard let self, !Task.isCancelled else { return }
      self.finishedFiles[profileID] = result.finished
      self.generatedFiles[profileID] = result.generated
      self.validations[profileID] = nil
    }
  }

  @concurrent private static func validate(
    _ items: [String: BrowserDownload], generated: [String: DownloadsFolderFile], directory: URL?
  ) async -> (finished: [String: FinishedFile], generated: [String: DownloadsFolderFile]) {
    var finished: [String: FinishedFile] = [:]
    var files: [String: DownloadsFolderFile] = [:]
    let root = directory?.resolvingSymlinksInPath().standardizedFileURL
    for item in items.values where item.state == .finished {
      guard !Task.isCancelled else { break }
      guard let url = item.fileURL?.resolvingSymlinksInPath().standardizedFileURL,
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isReadableKey]),
        values.isRegularFile == true
      else { continue }
      let contained = root.map { isContained(url, in: $0) } ?? false
      finished[item.id] = FinishedFile(url: url, canPreview: contained && values.isReadable == true)
    }
    for item in generated.values {
      guard !Task.isCancelled else { break }
      var url = item.url
      url.removeAllCachedResourceValues()
      if let file = DownloadsFolderFile(url: url), file.id == item.id { files[file.id] = file }
    }
    return (finished, files)
  }

  /// Browsing uses the last scan. Explicit file actions still revalidate the target.
  func previewURL(id: String, profileID: UUID) -> URL? {
    if records[profileID]?[id] != nil {
      guard let file = finishedFiles[profileID]?[id], file.canPreview else { return nil }
      return file.url
    }
    if let file = generatedFiles[profileID]?[id] { return file.isReadable ? file.url : nil }
    return (folder ?? profileFolders[profileID])?.readableURL(id: id)
  }

  func restore(_ rows: [[String: Any]], profileID: UUID) {
    let items = rows.compactMap { decode($0, profileID: profileID) }
    records[profileID] = items.reduce(into: [:]) { $0[$1.id] = $1 }
    finishedFiles[profileID] = nil
    refreshFiles(in: profileID)
  }

  func changed(_ record: [String: Any], profileID: UUID) {
    guard let download = decode(record, profileID: profileID) else { return }
    let previous = records[profileID]?[download.id]
    records[profileID, default: [:]][download.id] = download
    if previous?.state == .finished || download.state == .finished {
      finishedFiles[profileID]?[download.id] = nil
      refreshFiles(in: profileID)
    }
  }

  func removed(_ id: String, profileID: UUID) {
    records[profileID]?[id] = nil
    finishedFiles[profileID]?[id] = nil
  }

  @discardableResult
  func perform(_ action: DownloadAction, id: String, profileID: UUID, selectedProfileID: UUID)
    -> Bool
  {
    guard selectedProfileID == profileID, let item = records[profileID]?[id],
      item.actions.contains(action)
    else { return false }
    notices[profileID] = nil
    guard let onCommand else {
      notices[profileID] = PanelsL10n.string("Download controls are unavailable.")
      return false
    }
    onCommand(action, id, profileID) { [weak self] error in
      guard let self, self.records[profileID]?[id]?.actions.contains(action) == true else { return }
      self.notices[profileID] = error
    }
    return true
  }

  func fileToOpen(id: String, profileID: UUID, selectedProfileID: UUID) -> URL? {
    guard selectedProfileID == profileID, let item = records[profileID]?[id], item.canOpen else {
      return nil
    }
    return item.fileURL
  }

  func fileForDrag(id: String, profileID: UUID, selectedProfileID: UUID) -> URL? {
    guard selectedProfileID == profileID, let item = libraryItem(id: id, profileID: profileID),
      item.profileID == profileID, item.canOpen, let url = item.fileURL
    else { return nil }
    let directory = folder?.directoryURL ?? profileDirectory?(profileID)
    return Self.checkedURL(
      url, directory: directory, isRecord: records[profileID]?[id] != nil)
  }

  /// A cached row may have disappeared or been replaced by a symlink before Quick Look starts.
  func canPreview(_ item: BrowserDownload, at url: URL) async -> Bool {
    guard let source = item.fileURL else { return false }
    let directory = folder?.directoryURL ?? profileDirectory?(item.profileID)
    let isRecord = records[item.profileID]?[item.id] != nil
    return await Self.checkPreview(source, directory: directory, isRecord: isRecord) == url
  }

  @concurrent private static func checkPreview(_ url: URL, directory: URL?, isRecord: Bool) async
    -> URL?
  {
    checkedURL(url, directory: directory, isRecord: isRecord)
  }

  /// Drag providers must answer synchronously. Recheck only that one path at action time.
  nonisolated private static func checkedURL(_ url: URL, directory: URL?, isRecord: Bool) -> URL? {
    let resolved = url.resolvingSymlinksInPath().standardizedFileURL
    if isRecord {
      guard let directory, isContained(resolved, in: directory.resolvingSymlinksInPath())
      else { return nil }
    } else if resolved != url.standardizedFileURL {
      return nil
    }
    var info = stat()
    guard lstat(resolved.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
      FileManager.default.isReadableFile(atPath: resolved.path)
    else { return nil }
    return resolved
  }

  nonisolated private static func isContained(_ file: URL, in directory: URL) -> Bool {
    let root = directory.standardizedFileURL.path
    let path = file.standardizedFileURL.path
    let prefix = root.hasSuffix("/") ? root : root + "/"
    return path != root && path.hasPrefix(prefix)
  }

  func fileActionFailed(profileID: UUID) {
    notices[profileID] = PanelsL10n.string("The downloaded file is no longer available.")
  }

  private func decode(_ record: [String: Any], profileID: UUID) -> BrowserDownload? {
    guard let id = record["id"] as? String, let filename = record["filename"] as? String,
      let path = record["path"] as? String, let address = record["url"] as? String,
      let state = (record["state"] as? String).flatMap(DownloadState.init(rawValue:)),
      let paused = record["paused"] as? Bool, let dangerous = record["dangerous"] as? Bool,
      let privateItem = record["offTheRecord"] as? Bool,
      let received = numericValue(record["received"]),
      let total = numericValue(record["total"]),
      let start = numericValue(record["startTime"])
    else { return nil }
    let normalizedStartTime = start >= 100_000_000_000 ? start / 1_000 : start
    return BrowserDownload(
      id: id, profileID: profileID, filename: filename, path: path, sourceURL: address,
      state: state, paused: paused, dangerous: dangerous, offTheRecord: privateItem,
      received: received, total: total, startTime: normalizedStartTime)
  }

  private func numericValue(_ value: Any?) -> Double? {
    guard let value else { return nil }
    if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
      return nil
    }
    return value as? Double
  }
}
