// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Observation
import Synchronization
import UniformTypeIdentifiers

/// Last known site icons of Favorites and tabs, stored per profile so the sidebar can
/// show them at launch before any page loads.
@MainActor @Observable
final class FaviconCache {
  /// Files above this size were not written by the cache and are skipped at launch.
  nonisolated static let maximumIconBytes = 64 * 1024
  nonisolated static let maximumIconsPerProfile = 512
  /// Four times the 16-point favicon size keeps Favorite tiles sharp on Retina displays.
  nonisolated static let pixelSide = 64
  nonisolated static let pointSide: CGFloat = 16

  @MainActor private final class Entry {
    let bitmap: CGImage
    let host: String?
    nonisolated let writeFailed = Mutex(false)
    lazy var image = NSImage(cgImage: bitmap, size: NSSize(width: pointSide, height: pointSide))

    init(bitmap: CGImage, host: String?) {
      self.bitmap = bitmap
      self.host = host
    }
  }

  @ObservationIgnored private let disk: FaviconDisk
  @ObservationIgnored private let queue: DispatchQueue
  @ObservationIgnored private let initial = Mutex<FaviconDisk.Icons?>(nil)
  @ObservationIgnored private var loading = true
  @ObservationIgnored private var removed: [UUID: Set<UUID>] = [:]
  @ObservationIgnored private var expectedHosts: [UUID: [UUID: String]] = [:]
  @ObservationIgnored private var retained: [UUID: Set<UUID>]?
  private var entries: [UUID: [UUID: Entry]] = [:] { didSet { iconsByHost = [:] } }
  /// The icons of a profile by their site, put together when one is asked for after a change.
  @ObservationIgnored private var iconsByHost: [UUID: [String: Entry]] = [:]
  /// How often all icons of a profile were gone through.
  @ObservationIgnored private(set) var passesOverIcons = 0

  init(
    directory: URL,
    queue: DispatchQueue = DispatchQueue(label: "browser.favicons", qos: .utility)
  ) {
    self.queue = queue
    disk = FaviconDisk(directory: directory)
    queue.async { [weak self, disk] in
      let icons = disk.load()
      self?.initial.withLock { $0 = icons }
      DispatchQueue.main.async { [weak self] in self?.finishLoading() }
    }
  }

  /// Drain the serial writer at shutdown, including any cleanup discovered during launch.
  func flush() {
    if loading {
      queue.sync {}
      finishLoading()
    }
    queue.sync {}
  }

  private func finishLoading() {
    guard loading else { return }
    let icons = initial.withLock { value in
      defer { value = nil }
      return value
    }
    guard let icons else { return }
    loading = false
    var merged = entries
    for (profileID, items) in icons {
      for (id, icon) in items {
        guard merged[profileID]?[id] == nil, removed[profileID]?.contains(id) != true else {
          continue
        }
        let hostChanged = expectedHosts[profileID]?[id].map { $0 != icon.host } ?? false
        if hostChanged || (retained != nil && retained?[profileID]?.contains(id) != true) {
          queue.async { [disk] in disk.remove(id, profileID: profileID) }
          continue
        }
        guard (merged[profileID]?.count ?? 0) < Self.maximumIconsPerProfile else { break }
        merged[profileID, default: [:]][id] = Entry(bitmap: icon.bitmap, host: icon.host)
      }
    }
    expectedHosts = [:]
    retained = nil
    removed = [:]
    if !icons.isEmpty { entries = merged }
  }

  func icon(for itemID: UUID, profileID: UUID) -> NSImage? {
    entries[profileID]?[itemID]?.image
  }

  /// Fallback lookup by host within the same profile so unloaded or sleeping tabs on a
  /// previously visited site can show its icon immediately before their page wakes.
  func icon(forHost host: String?, profileID: UUID) -> NSImage? {
    guard let site = Self.siteHost(host), let profileEntries = entries[profileID] else {
      return nil
    }
    if let icons = iconsByHost[profileID] { return icons[site]?.image }
    passesOverIcons += 1
    let icons = Dictionary(
      profileEntries.values.compactMap { entry in entry.host.map { ($0, entry) } },
      uniquingKeysWith: { first, _ in first })
    iconsByHost[profileID] = icons
    return icons[site]?.image
  }

  /// The first completed navigation can precede the initial scan. Only accept a matching icon.
  func expectHost(_ host: String, for itemID: UUID, profileID: UUID) {
    guard loading else { return }
    expectedHosts[profileID, default: [:]][itemID] = Self.siteHost(host)
  }

  func host(for itemID: UUID, profileID: UUID) -> String? {
    entries[profileID]?[itemID]?.host
  }

  func store(_ image: NSImage, for itemID: UUID, profileID: UUID, host: String? = nil) {
    let existing = entries[profileID]?[itemID]
    guard existing != nil || (entries[profileID]?.count ?? 0) < Self.maximumIconsPerProfile else {
      return
    }
    let site = Self.siteHost(host) ?? existing?.host
    if let existing, existing.host == site, !existing.writeFailed.withLock({ $0 }),
      Self.sameImage(existing.image, image)
    {
      return
    }
    guard let bitmap = Self.bitmap(for: image)?.cgImage else { return }
    let entry = Entry(bitmap: bitmap, host: site)
    entries[profileID, default: [:]][itemID] = entry
    guard let site else { return }
    queue.async { [disk] in
      if !disk.persist(bitmap, host: site, for: itemID, profileID: profileID) {
        entry.writeFailed.withLock { $0 = true }
      }
    }
  }

  func remove(_ itemID: UUID, profileID: UUID) {
    guard entries[profileID]?.removeValue(forKey: itemID) != nil || loading else { return }
    if loading { removed[profileID, default: []].insert(itemID) }
    if entries[profileID]?.isEmpty == true { entries[profileID] = nil }
    queue.async { [disk] in disk.remove(itemID, profileID: profileID) }
  }

  /// Drops icons whose Favorite or tab no longer exists, including deleted profiles.
  func retain(_ itemIDs: [UUID: Set<UUID>]) {
    if loading { retained = itemIDs }
    for (profileID, profileEntries) in entries {
      let kept = itemIDs[profileID] ?? []
      for itemID in profileEntries.keys where !kept.contains(itemID) {
        remove(itemID, profileID: profileID)
      }
    }
  }

  nonisolated fileprivate static func siteHost(_ host: String?) -> String? {
    guard let host = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
      !host.isEmpty, host.count <= 253, !host.contains("/")
    else { return nil }
    return host
  }

  static func sameImage(_ lhs: NSImage, _ rhs: NSImage) -> Bool {
    if lhs === rhs { return true }
    guard let left = bitmap(for: lhs), let right = bitmap(for: rhs),
      let a = left.bitmapData, let b = right.bitmapData
    else { return false }
    return withExtendedLifetime((left, right)) {
      memcmp(a, b, pixelSide * pixelSide * 4) == 0
    }
  }

  /// Redraws into a fixed-size sRGB bitmap so stored files stay small and independent of the
  /// display that reported the icon.
  private static func bitmap(for image: NSImage) -> NSBitmapImageRep? {
    guard
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixelSide, pixelsHigh: pixelSide, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB,
        bytesPerRow: pixelSide * 4, bitsPerPixel: 32)?.retagging(with: .sRGB),
      let context = NSGraphicsContext(bitmapImageRep: bitmap)
    else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    image.draw(in: NSRect(x: 0, y: 0, width: pixelSide, height: pixelSide))
    NSGraphicsContext.restoreGraphicsState()
    return bitmap
  }
}

private struct FaviconDisk: Sendable {
  typealias Icons = [UUID: [UUID: (bitmap: CGImage, host: String)]]
  let directory: URL

  func remove(_ itemID: UUID, profileID: UUID) {
    let profile = profileDirectory(profileID)
    guard Self.isSafeDirectory(directory), Self.isSafeDirectory(profile) else { return }
    unlink(hostURL(for: itemID, profileID: profileID).path)
    unlink(fileURL(for: itemID, profileID: profileID).path)
    // Never recursively delete unrelated files or directories inside a profile.
    rmdir(profile.path)
  }

  func persist(_ bitmap: CGImage, host site: String, for itemID: UUID, profileID: UUID) -> Bool {
    let data = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        data, UTType.png.identifier as CFString, 1, nil)
    else { return false }
    CGImageDestinationAddImage(destination, bitmap, nil)
    guard CGImageDestinationFinalize(destination) else { return false }
    let profile = profileDirectory(profileID)
    let sidecar = hostURL(for: itemID, profileID: profileID)
    let png = fileURL(for: itemID, profileID: profileID)
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      guard Self.isSafeDirectory(directory) else { return false }
      try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
      guard Self.isSafeDirectory(profile) else { return false }
      // The sidecar marks a complete pair. An interrupted replacement must never
      // associate the old icon with a new host, or the new icon with the old host.
      guard unlink(sidecar.path) == 0 || errno == ENOENT else { return false }
      try (data as Data).write(to: png, options: .atomic)
      try Data(site.utf8).write(to: sidecar, options: .atomic)
      return true
    } catch {
      // Keep the live icon and retry on the next store, even for identical pixels.
      return false
    }
  }

  private func profileDirectory(_ profileID: UUID) -> URL {
    directory.appending(path: profileID.uuidString, directoryHint: .isDirectory)
  }

  private func fileURL(for itemID: UUID, profileID: UUID) -> URL {
    profileDirectory(profileID).appending(path: "\(itemID.uuidString).png")
  }

  private func hostURL(for itemID: UUID, profileID: UUID) -> URL {
    profileDirectory(profileID).appending(path: "\(itemID.uuidString).host")
  }

  private static func isSafeDirectory(_ url: URL) -> Bool {
    guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    else { return false }
    return values.isDirectory == true && values.isSymbolicLink != true
  }

  func load() -> Icons { Self.load(from: directory) }

  private static func load(from directory: URL) -> Icons {
    var entries: Icons = [:]
    guard isSafeDirectory(directory) else { return [:] }
    for profileURL in contents(of: directory) {
      guard let profileID = UUID(uuidString: profileURL.lastPathComponent),
        isSafeDirectory(profileURL)
      else { continue }
      for fileURL in contents(of: profileURL) {
        let base = fileURL.deletingPathExtension()
        guard let itemID = UUID(uuidString: base.lastPathComponent),
          isSafeRegularFile(fileURL)
        else { continue }
        switch fileURL.pathExtension {
        case "png":
          guard let site = loadHost(beside: fileURL) else {
            unlink(fileURL.path)
            let sidecar = base.appendingPathExtension("host")
            if isSafeRegularFile(sidecar) { unlink(sidecar.path) }
            continue
          }
          guard (entries[profileID]?.count ?? 0) < FaviconCache.maximumIconsPerProfile,
            let entry = loadEntry(at: fileURL, host: site)
          else { continue }
          entries[profileID, default: [:]][itemID] = entry
        case "host":
          if !FileManager.default.fileExists(atPath: base.appendingPathExtension("png").path) {
            unlink(fileURL.path)
          }
        default:
          continue
        }
      }
    }
    return entries
  }

  private static func contents(of directory: URL) -> [URL] {
    let urls = try? FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: [.fileSizeKey], options: .skipsHiddenFiles)
    return urls ?? []
  }

  private static func loadEntry(at fileURL: URL, host: String) -> (CGImage, String)? {
    guard let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
      size <= FaviconCache.maximumIconBytes,
      let data = try? Data(contentsOf: fileURL),
      let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceThumbnailMaxPixelSize: FaviconCache.pixelSide,
          kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    else { return nil }
    return (image, host)
  }

  private static func isSafeRegularFile(_ url: URL) -> Bool {
    guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    else { return false }
    return values.isRegularFile == true && values.isSymbolicLink != true
  }

  private static func loadHost(beside fileURL: URL) -> String? {
    let hostURL = fileURL.deletingPathExtension().appendingPathExtension("host")
    guard isSafeRegularFile(hostURL),
      let size = try? hostURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
      size <= 1024
    else { return nil }
    guard let text = try? String(contentsOf: hostURL, encoding: .utf8) else { return nil }
    return FaviconCache.siteHost(text)
  }

}
