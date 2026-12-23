// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Observation

/// Last known site icons of Favorites and tabs, stored per profile so the sidebar can
/// show them at launch before any page loads.
@MainActor @Observable
final class FaviconCache {
  /// Files above this size were not written by the cache and are skipped at launch.
  static let maximumIconBytes = 64 * 1024
  static let maximumIconsPerProfile = 512
  /// Four times the 16-point favicon size keeps Favorite tiles sharp on Retina displays.
  static let pixelSide = 64
  static let pointSide: CGFloat = 16

  private struct Entry {
    let image: NSImage
    let data: Data
    let host: String?
    var persisted = true
  }

  @ObservationIgnored private let directory: URL
  private var entries: [UUID: [UUID: Entry]] { didSet { iconsByHost = [:] } }
  /// The icons of a profile by their site, put together when one is asked for after a change.
  @ObservationIgnored private var iconsByHost: [UUID: [String: NSImage]] = [:]
  /// How often all icons of a profile were gone through.
  @ObservationIgnored private(set) var passesOverIcons = 0

  init(directory: URL) {
    self.directory = directory
    entries = Self.load(from: directory)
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
    if let icons = iconsByHost[profileID] { return icons[site] }
    passesOverIcons += 1
    let icons = Dictionary(
      profileEntries.values.compactMap { entry in entry.host.map { ($0, entry.image) } },
      uniquingKeysWith: { first, _ in first })
    iconsByHost[profileID] = icons
    return icons[site]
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
    let data: Data
    if let existing, Self.sameImage(existing.image, image) {
      data = existing.data
    } else {
      guard let png = Self.pngData(for: image) else { return }
      data = png
    }
    if let existing, existing.data == data, existing.host == site,
      existing.persisted || site == nil
    {
      return
    }
    guard var entry = Self.entry(decoding: data, host: site) else { return }
    entry.persisted = persist(entry, for: itemID, profileID: profileID)
    entries[profileID, default: [:]][itemID] = entry
  }

  func remove(_ itemID: UUID, profileID: UUID) {
    guard entries[profileID]?.removeValue(forKey: itemID) != nil else { return }
    if entries[profileID]?.isEmpty == true { entries[profileID] = nil }
    let profile = profileDirectory(profileID)
    guard Self.isSafeDirectory(directory), Self.isSafeDirectory(profile) else { return }
    unlink(hostURL(for: itemID, profileID: profileID).path)
    unlink(fileURL(for: itemID, profileID: profileID).path)
    // Never recursively delete unrelated files or directories inside a profile.
    if entries[profileID] == nil { rmdir(profile.path) }
  }

  /// Drops icons whose Favorite or tab no longer exists, including deleted profiles.
  func retain(_ itemIDs: [UUID: Set<UUID>]) {
    for (profileID, profileEntries) in entries {
      let kept = itemIDs[profileID] ?? []
      for itemID in profileEntries.keys where !kept.contains(itemID) {
        remove(itemID, profileID: profileID)
      }
    }
  }

  private func persist(_ entry: Entry, for itemID: UUID, profileID: UUID) -> Bool {
    guard let site = entry.host else { return false }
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
      try entry.data.write(to: png, options: .atomic)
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

  private static func load(from directory: URL) -> [UUID: [UUID: Entry]] {
    var entries: [UUID: [UUID: Entry]] = [:]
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
          guard (entries[profileID]?.count ?? 0) < maximumIconsPerProfile,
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

  private static func loadEntry(at fileURL: URL, host: String) -> Entry? {
    guard let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
      size <= maximumIconBytes,
      let data = try? Data(contentsOf: fileURL)
    else { return nil }
    return entry(decoding: data, host: host)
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
    return siteHost(text)
  }

  private static func siteHost(_ host: String?) -> String? {
    guard let host = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
      !host.isEmpty, host.count <= 253, !host.contains("/")
    else { return nil }
    return host
  }

  private static func entry(decoding data: Data, host: String?) -> Entry? {
    guard let image = NSImage(data: data) else { return nil }
    image.size = NSSize(width: pointSide, height: pointSide)
    return Entry(image: image, data: data, host: host)
  }

  /// True when both images already have the same bitmap, so the cache can skip a redraw.
  static func sameImage(_ lhs: NSImage, _ rhs: NSImage) -> Bool {
    guard let left = lhs.tiffRepresentation, let right = rhs.tiffRepresentation else {
      return false
    }
    return left == right
  }

  /// Redraws into a fixed-size sRGB bitmap so stored files stay small and independent of the
  /// display that reported the icon.
  private static func pngData(for image: NSImage) -> Data? {
    guard
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixelSide, pixelsHigh: pixelSide, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB,
        bytesPerRow: 0, bitsPerPixel: 0)?.retagging(with: .sRGB),
      let context = NSGraphicsContext(bitmapImageRep: bitmap)
    else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    image.draw(in: NSRect(x: 0, y: 0, width: pixelSide, height: pixelSide))
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])
  }
}
