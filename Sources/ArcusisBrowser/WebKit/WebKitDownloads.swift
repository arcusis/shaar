// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import WebKit

/// Downloads that start on WebKit pages, reported in the form the download list already reads.
@MainActor
final class WebKitDownloads: NSObject {
  private static let reportInterval: Duration = .milliseconds(250)

  /// One row of the list. It stays after its page closes.
  @MainActor private final class Item {
    let id = UUID().uuidString
    let profileID: UUID
    let source: URL?
    let startTime = Date().timeIntervalSince1970
    var name = ""
    var file: URL?
    var state = DownloadState.downloading
    var paused = false
    var received: Int64 = 0
    var total: Int64 = -1
    var resumeData: Data?
    var download: WKDownload?
    var progress: NSKeyValueObservation?
    var lastReport: ContinuousClock.Instant?

    init(profileID: UUID, source: URL?) {
      self.profileID = profileID
      self.source = source
    }

    var canStartAgain: Bool { source.map(NavigationInput.isWebURL) == true }

    var record: [String: Any] {
      [
        "id": id, "url": source?.absoluteString ?? "", "filename": name, "path": file?.path ?? "",
        "state": state.rawValue, "paused": paused, "dangerous": false, "offTheRecord": false,
        "received": Double(received), "total": Double(total), "startTime": startTime,
      ]
    }
  }

  var directory: (UUID) -> URL? = { _ in nil }
  var changed: ([String: Any], UUID) -> Void = { _, _ in }
  var removed: (String, UUID) -> Void = { _, _ in }
  private let stores: WebKitStores
  private var items: [Item] = []
  /// A resumed download needs a view, and its own page may be closed.
  private(set) var resumeViews: [UUID: WKWebView] = [:]

  init(stores: WebKitStores) {
    self.stores = stores
  }

  func start(_ download: WKDownload, profileID: UUID) {
    let item = Item(profileID: profileID, source: download.originalRequest?.url)
    items.append(item)
    attach(download, to: item)
  }

  /// The engine's own list replaces a profile's rows, so these are added again after it.
  func reportAgain(for profileID: UUID) {
    for item in items where item.profileID == profileID && !item.name.isEmpty { report(item) }
  }

  func owns(_ id: String) -> Bool { items.contains { $0.id == id } }

  var runningCount: Int { items.count { $0.state == .downloading } }

  /// Answers false when the download cannot do it now.
  func perform(_ action: DownloadAction, id: String) async -> Bool {
    guard let item = items.first(where: { $0.id == id }) else { return false }
    switch action {
    case .pause: return await pause(item)
    case .resume: return await resume(item)
    case .cancel: await cancel(item)
    case .remove: await remove(item)
    }
    return true
  }

  /// Stops the profile's downloads and lets go of its store.
  func endProfile(_ profileID: UUID) async {
    for item in items where item.profileID == profileID && item.state != .finished {
      await cancel(item)
    }
    items.removeAll { $0.profileID == profileID }
    resumeViews[profileID] = nil
  }

  func endAll() async {
    for profileID in Set(items.map(\.profileID)) { await endProfile(profileID) }
    resumeViews.removeAll()
  }

  /// False once the download was cancelled or removed while another command was waiting.
  private func isRunning(_ item: Item) -> Bool {
    item.state == .downloading && owns(item.id)
  }

  private func pause(_ item: Item) async -> Bool {
    guard item.state == .downloading, let download = item.download else { return false }
    detach(item)
    let resumeData = await download.cancel()
    guard isRunning(item) else { return true }
    item.resumeData = resumeData
    item.paused = item.resumeData != nil
    // Without resume data the server cannot continue the file, so the row offers a new start.
    if !item.paused { fail(item) } else { report(item) }
    return true
  }

  private func resume(_ item: Item) async -> Bool {
    guard item.paused || item.state == .failed, item.resumeData != nil || item.canStartAgain
    else { return false }
    let resumeData = item.resumeData
    item.resumeData = nil
    item.state = .downloading
    item.paused = false
    await startAgain(item, from: resumeData)
    if isRunning(item) { report(item) }
    return true
  }

  private func startAgain(_ item: Item, from resumeData: Data?) async {
    let view = resumeView(for: item.profileID)
    if resumeData == nil {
      deletePartialFile(of: item)
      item.received = 0
    }
    await withCheckedContinuation { continuation in
      // Attached here and not after the wait: a fast download could end before anyone listens.
      let started: @MainActor (WKDownload) -> Void = { [self] download in
        if isRunning(item) { attach(download, to: item) } else { download.cancel { _ in } }
        continuation.resume()
      }
      if let resumeData {
        view.resumeDownload(fromResumeData: resumeData, completionHandler: started)
      } else if let source = item.source {
        view.startDownload(using: URLRequest(url: source), completionHandler: started)
      } else {
        continuation.resume()
      }
    }
  }

  private func cancel(_ item: Item) async {
    let download = item.download
    detach(item)
    item.state = .cancelled
    item.paused = false
    item.resumeData = nil
    _ = await download?.cancel()
    deletePartialFile(of: item)
    report(item)
  }

  private func remove(_ item: Item) async {
    if item.state == .downloading { await cancel(item) }
    if item.state != .finished { deletePartialFile(of: item) }
    items.removeAll { $0 === item }
    removed(item.id, item.profileID)
  }

  private func fail(_ item: Item) {
    item.state = .failed
    item.paused = false
    if item.name.isEmpty {
      item.name = WebKitDownloadFile.safeName(item.source?.lastPathComponent ?? "")
    }
    if item.resumeData == nil { deletePartialFile(of: item) }
    report(item)
  }

  private func resumeView(for profileID: UUID) -> WKWebView {
    if let view = resumeViews[profileID] { return view }
    let configuration = WebKitPageSetup.configuration(
      store: stores.store(forProfile: profileID), secureConnectionsOnly: false)
    let view = WKWebView(frame: .zero, configuration: configuration)
    resumeViews[profileID] = view
    return view
  }

  private func attach(_ download: WKDownload, to item: Item) {
    download.delegate = self
    item.download = download
    item.progress = download.progress.observe(\.completedUnitCount) { [weak self, weak item] _, _ in
      Task { @MainActor in
        guard let self, let item else { return }
        self.progressed(item)
      }
    }
  }

  private func detach(_ item: Item) {
    item.progress = nil
    item.download?.delegate = nil
    item.download = nil
  }

  private func progressed(_ item: Item) {
    guard let progress = item.download?.progress else { return }
    item.received = max(0, progress.completedUnitCount)
    item.total = progress.totalUnitCount > 0 ? progress.totalUnitCount : -1
    let now = ContinuousClock.now
    if let last = item.lastReport, now - last < Self.reportInterval { return }
    item.lastReport = now
    report(item)
  }

  private func report(_ item: Item) {
    guard !item.name.isEmpty else { return }
    changed(item.record, item.profileID)
  }

  private func deletePartialFile(of item: Item) {
    guard let file = item.file else { return }
    item.file = nil
    try? FileManager.default.removeItem(at: file)
  }

  private func item(for download: WKDownload) -> Item? {
    items.first { $0.download === download }
  }
}

extension WebKitDownloads: WKDownloadDelegate {
  func download(
    _ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String
  ) async -> URL? {
    guard let item = item(for: download) else { return nil }
    item.name = WebKitDownloadFile.safeName(suggestedFilename)
    item.total = response.expectedContentLength
    // A place that was given out a moment ago has no file yet.
    let given = Set(items.compactMap(\.file))
    item.file = directory(item.profileID).flatMap {
      WebKitDownloadFile.freeURL(
        named: item.name, in: $0, suffix: "." + WebKitDownloadFile.partialExtension,
        except: given)
    }
    report(item)
    return item.file
  }

  func downloadDidFinish(_ download: WKDownload) {
    guard let item = item(for: download), let partial = item.file else { return }
    let received = download.progress.completedUnitCount
    detach(item)
    do {
      let file = try WebKitDownloadFile.finish(
        partial: partial, name: item.name, source: item.source)
      item.file = file
      item.name = file.lastPathComponent
      item.received = received
      item.total = received
      item.state = .finished
      report(item)
    } catch {
      fail(item)
    }
  }

  func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
    guard let item = item(for: download) else { return }
    detach(item)
    item.resumeData = resumeData
    fail(item)
  }
}
