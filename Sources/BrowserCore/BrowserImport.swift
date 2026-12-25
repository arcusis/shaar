// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation

/// GUID of the Firefox places root whose folders list tagged bookmarks.
let firefoxTagsRootGUID = "tags________"
/// GUID of the Firefox places root that is the bookmarks toolbar.
let firefoxToolbarRootGUID = "toolbar_____"

enum BrowserImportFileReader {
  static let maximumSize = 64 * 1024 * 1024

  static func read(_ url: URL, maximumSize: Int = maximumSize) throws -> Data {
    let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard descriptor >= 0 else { throw BrowserImport.ImportError(openingFailedWith: errno) }
    defer { _ = close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
      info.st_size >= 0, info.st_size <= maximumSize
    else { throw BrowserImport.ImportError.unsupported }
    var data = Data()
    data.reserveCapacity(min(Int(info.st_size), maximumSize))
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let count = Darwin.read(descriptor, &buffer, min(buffer.count, maximumSize - data.count + 1))
      guard count >= 0 else { throw BrowserImport.ImportError.unsupported }
      if count == 0 { break }
      guard data.count + count <= maximumSize else { throw BrowserImport.ImportError.unsupported }
      data.append(contentsOf: buffer[..<count])
    }
    return data
  }
}

/// Turns imported bookmarks and folders into the additions that the engine applies in order.
private struct BookmarkOperations {
  private struct FolderKey: Hashable {
    let parentID: UUID
    let name: String
  }

  /// The engine refuses a longer name, and one refusal would end the whole import.
  private static let maximumTitleBytes = 4096

  private(set) var operations: [[String: Any]] = []
  private var folders: [FolderKey: UUID] = [:]

  mutating func add(_ item: BrowserImportItem, in rootID: UUID) {
    var parent = rootID
    for name in item.folderComponents ?? [] {
      parent =
        folders[FolderKey(parentID: parent, name: name)]
        ?? addFolder(name, id: UUID(), in: parent, addedAt: nil)
    }
    if item.kind == .folder {
      // Always a folder of its own. What follows under this name belongs into it.
      _ = addFolder(item.title, id: item.id, in: parent, addedAt: item.addedAt)
    } else {
      append(item.title, id: item.id, in: parent, addedAt: item.addedAt, address: item.address)
    }
  }

  private mutating func addFolder(
    _ name: String, id: UUID, in parent: UUID, addedAt: Date?
  ) -> UUID {
    folders[FolderKey(parentID: parent, name: name)] = id
    append(name, id: id, in: parent, addedAt: addedAt, address: nil)
    return id
  }

  private mutating func append(
    _ title: String, id: UUID, in parent: UUID, addedAt: Date?, address: String?
  ) {
    var operation: [String: Any] = [
      "op": "add", "id": id.uuidString.lowercased(), "parent": parent.uuidString.lowercased(),
      "k": address == nil ? "f" : "u", "t": Self.shortened(title),
    ]
    if let address { operation["u"] = address }
    if let addedAt { operation["a"] = Double(Int64(addedAt.timeIntervalSince1970 * 1_000)) }
    operations.append(operation)
  }

  private static func shortened(_ title: String) -> String {
    guard title.utf8.count > maximumTitleBytes else { return title }
    var bytes = 0
    return String(
      title.prefix { character in
        bytes += character.utf8.count
        return bytes <= maximumTitleBytes
      })
  }
}

public struct BrowserImportItem: Identifiable, Equatable, Sendable {
  public enum Kind: String, Sendable { case bookmark, folder, history }
  public let id: UUID
  public let kind: Kind
  public let source: BrowserImportSource
  public let title: String
  public let address: String
  public let folder: String?
  public let folderComponents: [String]?
  public let visitTimes: [Date]
  /// When a bookmark or folder was added, if the file says so.
  public let addedAt: Date?
  /// Whether it was in the bookmarks bar of the other browser, where that is known.
  public let isInBar: Bool

  public init(
    id: UUID = UUID(), kind: Kind = .bookmark, source: BrowserImportSource = .chrome,
    title: String, address: String, folder: String? = nil, folderComponents: [String]? = nil,
    visitTimes: [Date] = [], addedAt: Date? = nil, isInBar: Bool = false
  ) {
    self.id = id
    self.kind = kind
    self.source = source
    self.title = title
    self.address = address
    self.folder = folder
    self.folderComponents =
      folderComponents
      ?? folder.map { $0.components(separatedBy: " / ") }
    self.visitTimes = visitTimes
    self.addedAt = addedAt
    self.isInBar = isInBar
  }
}

/// Reads browser export files without opening the source browser's profile database.
public enum BrowserImport {
  public static func read(_ url: URL) throws -> [BrowserImportItem] {
    let data = try BrowserImportFileReader.read(url)
    if ["html", "htm"].contains(url.pathExtension.lowercased()) {
      guard let html = String(data: data, encoding: .utf8) else { throw ImportError.unsupported }
      return htmlBookmarks(html)
    }
    if url.pathExtension.lowercased() == "plist" {
      let object = try PropertyListSerialization.propertyList(from: data, format: nil)
      guard let root = object as? [String: Any] else { throw ImportError.unsupported }
      return safari(root)
    }
    let object = try JSONSerialization.jsonObject(with: data)
    guard let root = object as? [String: Any] else { throw ImportError.unsupported }
    if let roots = root["roots"] as? [String: Any] {
      return chromium(roots)
    }
    // Firefox's JSON bookmark backups contain the same recursive title/URI shape.
    if root["type"] as? String == "text/x-moz-place-container" || root["children"] != nil {
      return firefox(root)
    }
    throw ImportError.unsupported
  }

  public static func readProfile(at url: URL, source: BrowserImportSource) throws
    -> BrowserImportBatch
  {
    try BrowserProfileImporters.importer(for: source).read(profileAt: url)
  }

  public static func read(_ url: URL, source: BrowserImportSource) throws -> BrowserImportBatch {
    let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    if isDirectory { return try readProfile(at: url, source: source) }
    let items = try read(url).map { $0.with(source: source) }
    return BrowserImportBatch(source: source, items: items)
  }

  /// Reads a browser export without blocking the caller's actor on file or database work.
  public static func readOffMain(_ url: URL, source: BrowserImportSource) async throws
    -> BrowserImportBatch
  {
    try await performOffMain { try read(url, source: source) }
  }

  /// Runs synchronous import work away from the caller's actor and forwards cancellation to it.
  static func performOffMain<Value: Sendable>(
    _ operation: @escaping @Sendable () throws -> Value
  ) async throws -> Value {
    let worker = Task.detached(priority: .userInitiated) {
      try Task<Never, Never>.checkCancellation()
      let value = try operation()
      try Task<Never, Never>.checkCancellation()
      return value
    }
    return try await withTaskCancellationHandler {
      try await worker.value
    } onCancel: {
      worker.cancel()
    }
  }

  public static func historyRows(for items: [BrowserImportItem]) -> [[String: Any]] {
    var rows: [[String: Any]] = []
    rows.reserveCapacity(items.count)
    for item in items where item.kind == .history && !item.visitTimes.isEmpty {
      var visits: [Double] = []
      visits.reserveCapacity(item.visitTimes.count)
      var latest = item.visitTimes[0].timeIntervalSince1970
      for visit in item.visitTimes {
        let seconds = visit.timeIntervalSince1970
        // The engine accepts whole milliseconds only; Chrome and Safari store finer times.
        visits.append(Double(Int64(seconds * 1_000)))
        if latest < seconds { latest = seconds }
      }
      rows.append([
        "u": item.address, "t": item.title, "n": visits.count,
        "l": Double(Int64(latest * 1_000)),
        "v": visits, "s": item.source.rawValue,
      ])
    }
    return rows
  }

  /// Without `barID`, what was in the bookmarks bar goes to the other bookmarks too.
  public static func operations(
    for items: [BrowserImportItem], otherFolderID: UUID, barID: UUID? = nil
  ) -> [[String: Any]] {
    var builder = BookmarkOperations()
    for item in items where item.kind != .history {
      builder.add(item, in: item.isInBar ? barID ?? otherFolderID : otherFolderID)
    }
    return builder.operations
  }

  @MainActor
  public static func apply(
    _ operations: [[String: Any]],
    using applyOperation:
      @escaping @MainActor (
        [String: Any], @escaping @MainActor (Error?) -> Void
      ) -> Void,
    completion: @escaping @MainActor (Error?) -> Void
  ) {
    var index = 0
    var isApplying = false

    func advance() {
      guard !isApplying else { return }
      isApplying = true
      while index < operations.count {
        let operation = operations[index]
        index += 1
        var completedSynchronously = false
        var synchronousError: Error?
        var callbackConsumed = false
        applyOperation(operation) { error in
          guard !callbackConsumed else { return }
          callbackConsumed = true
          if isApplying {
            completedSynchronously = true
            synchronousError = error
          } else if let error {
            completion(error)
          } else {
            advance()
          }
        }
        guard completedSynchronously else {
          isApplying = false
          return
        }
        if let synchronousError {
          isApplying = false
          completion(synchronousError)
          return
        }
      }
      isApplying = false
      completion(nil)
    }

    advance()
  }

  private static func chromium(_ roots: [String: Any]) -> [BrowserImportItem] {
    var result: [BrowserImportItem] = []
    for key in ["bookmark_bar", "other", "synced", "mobile"] {
      if let root = roots[key] as? [String: Any] {
        walk(
          root["children"] as? [[String: Any]] ?? [], path: nil, isInBar: key == "bookmark_bar",
          into: &result)
      }
    }
    return result
  }

  private static func safari(_ root: [String: Any]) -> [BrowserImportItem] {
    var result: [BrowserImportItem] = []
    walkSafari(
      root["Children"] as? [[String: Any]] ?? [], path: nil, isTopLevel: true, into: &result)
    return result
  }

  /// Safari's own list names: top-level lists are not user folders, and Reading List is not a
  /// bookmark collection.
  private static let safariTopLevelListTitles: Set<String> = ["BookmarksBar", "BookmarksMenu"]
  private static let safariReadingListTitle = "com.apple.ReadingList"
  private static let safariProxyType = "WebBookmarkTypeProxy"

  /// Real Safari plists keep a leaf's title in `URIDictionary.title`; `Title` is the fallback.
  private static func safariLeafTitle(_ node: [String: Any]) -> String? {
    let dictionaryTitle = (node["URIDictionary"] as? [String: Any])?["title"] as? String
    if let dictionaryTitle, !dictionaryTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      return dictionaryTitle
    }
    return node["Title"] as? String
  }

  private static func walkSafari(
    _ nodes: [[String: Any]], path: [String]?, isTopLevel: Bool,
    into result: inout [BrowserImportItem]
  ) {
    for node in nodes {
      if node["WebBookmarkType"] as? String == safariProxyType { continue }
      if let address = node["URLString"] as? String, valid(address) {
        result.append(
          .init(
            id: UUID(), kind: .bookmark,
            title: importTitle(safariLeafTitle(node), fallback: "Untitled bookmark"),
            address: address,
            folder: path?.joined(separator: " / "), folderComponents: path))
        continue
      }
      let listTitle = node["Title"] as? String
      if listTitle == safariReadingListTitle { continue }
      let isTopLevelList = isTopLevel && listTitle.map(safariTopLevelListTitles.contains) == true
      walkSafari(
        node["Children"] as? [[String: Any]] ?? [],
        path: isTopLevelList
          ? path : (path ?? []) + [importTitle(listTitle, fallback: "Untitled folder")],
        isTopLevel: false, into: &result)
    }
  }

  private static func firefox(_ root: [String: Any]) -> [BrowserImportItem] {
    var result: [BrowserImportItem] = []
    if root["guid"] as? String == "root________",
      root["type"] as? String == "text/x-moz-place-container"
    {
      walk(root["children"] as? [[String: Any]] ?? [], path: nil, into: &result)
    } else {
      walk([root], path: nil, into: &result)
    }
    return result
  }

  /// Firefox's exported bookmarks.html uses the standard Netscape bookmark format.
  private static func htmlBookmarks(_ html: String) -> [BrowserImportItem] {
    let bytes = Array(html.utf8)
    var result: [BrowserImportItem] = []
    var folderStack: [String] = []
    var pendingFolder: (title: String, addedAt: Date?)?
    var capture: (tag: String, start: Int, href: String?, addedAt: Date?)?
    var index = 0
    while index < bytes.count {
      guard bytes[index] == 60 else {
        index += 1
        continue
      }
      if index + 3 < bytes.count, bytes[index...].starts(with: [60, 33, 45, 45]) {
        index += 4
        while index + 2 < bytes.count, !bytes[index...].starts(with: [45, 45, 62]) { index += 1 }
        index = min(bytes.count, index + 3)
        continue
      }
      let tokenStart = index
      index += 1
      let closing = index < bytes.count && bytes[index] == 47
      if closing { index += 1 }
      let nameStart = index
      while index < bytes.count && isNameByte(bytes[index]) { index += 1 }
      guard index > nameStart else { continue }
      let name = String(decoding: bytes[nameStart..<index], as: UTF8.self).lowercased()
      var quote: UInt8 = 0
      while index < bytes.count {
        let byte = bytes[index]
        index += 1
        if quote != 0 {
          if byte == quote { quote = 0 }
          continue
        }
        if byte == 34 || byte == 39 { quote = byte } else if byte == 62 { break }
      }
      let tokenEnd = index
      if let active = capture, closing, name == active.tag {
        let content = String(decoding: bytes[active.start..<tokenStart], as: UTF8.self)
        if active.tag == "h3" {
          pendingFolder = (
            importTitle(htmlText(content), fallback: "Untitled folder"), active.addedAt
          )
        } else if let href = active.href {
          let address = htmlText(href)
          if valid(address) {
            let title = importTitle(htmlText(content), fallback: "Untitled bookmark")
            let folder = folderStack.isEmpty ? nil : folderStack.joined(separator: " / ")
            result.append(
              BrowserImportItem(
                title: title, address: address, folder: folder, folderComponents: folderStack,
                addedAt: active.addedAt))
          }
        }
        capture = nil
      }
      if closing && name == "dl" {
        if !folderStack.isEmpty { folderStack.removeLast() }
      } else if !closing && name == "dl", let folder = pendingFolder {
        result.append(
          BrowserImportItem(
            kind: .folder, title: folder.title, address: "", folderComponents: folderStack,
            addedAt: folder.addedAt))
        folderStack.append(folder.title)
        pendingFolder = nil
      } else if !closing && (name == "h3" || name == "a") {
        let tag = bytes[tokenStart..<tokenEnd]
        capture = (
          name, tokenEnd, name == "a" ? htmlAttribute(tag, named: "href") : nil,
          htmlAttribute(tag, named: "add_date").flatMap(Double.init).flatMap(BookmarkDate.date)
        )
      }
    }
    return result
  }

  private static func isNameByte(_ byte: UInt8) -> Bool {
    (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) || (byte >= 48 && byte <= 57)
  }

  /// Includes the signs in `ADD_DATE` and `DATA-HREF`, so neither is taken for its last word.
  private static func isAttributeNameByte(_ byte: UInt8) -> Bool {
    isNameByte(byte) || byte == 45 || byte == 95
  }

  private static func htmlAttribute(_ tag: ArraySlice<UInt8>, named target: String) -> String? {
    let bytes = Array(tag)
    var index = 1
    while index < bytes.count && bytes[index] != 32 && bytes[index] != 9 && bytes[index] != 10 {
      index += 1
    }
    while index < bytes.count {
      while index < bytes.count
        && (bytes[index] == 32 || bytes[index] == 9 || bytes[index] == 10 || bytes[index] == 13
          || bytes[index] == 47 || bytes[index] == 62)
      { index += 1 }
      let start = index
      while index < bytes.count && isAttributeNameByte(bytes[index]) { index += 1 }
      if index == start {
        index += 1
        continue
      }
      let name = String(decoding: bytes[start..<index], as: UTF8.self).lowercased()
      while index < bytes.count && (bytes[index] == 32 || bytes[index] == 9 || bytes[index] == 10) {
        index += 1
      }
      guard index < bytes.count && bytes[index] == 61 else { continue }
      index += 1
      while index < bytes.count && (bytes[index] == 32 || bytes[index] == 9 || bytes[index] == 10) {
        index += 1
      }
      guard index < bytes.count else { break }
      let quote = bytes[index] == 34 || bytes[index] == 39 ? bytes[index] : 0
      if quote != 0 { index += 1 }
      let valueStart = index
      while index < bytes.count
        && (quote != 0 ? bytes[index] != quote : bytes[index] != 32 && bytes[index] != 62)
      { index += 1 }
      let value = String(decoding: bytes[valueStart..<index], as: UTF8.self)
      if quote != 0 && index < bytes.count { index += 1 }
      if name == target { return value }
    }
    return nil
  }

  private static func htmlText(_ value: String) -> String {
    let bytes = Array(value.utf8)
    var output: [UInt8] = []
    var index = 0
    var inTag = false
    while index < bytes.count {
      if bytes[index] == 60 {
        inTag = true
        index += 1
        continue
      }
      if inTag {
        if bytes[index] == 62 { inTag = false }
        index += 1
        continue
      }
      if bytes[index] == 38 {
        var end = index + 1
        while end < bytes.count && end - index <= 12 && bytes[end] != 59 { end += 1 }
        if end < bytes.count && bytes[end] == 59,
          let decoded = decodeHTMLEntity(String(decoding: bytes[(index + 1)..<end], as: UTF8.self))
        {
          output.append(contentsOf: decoded.utf8)
          index = end + 1
          continue
        }
      }
      output.append(bytes[index])
      index += 1
    }
    return String(decoding: output, as: UTF8.self)
  }

  private static func decodeHTMLEntity(_ entity: String) -> String? {
    switch entity {
    case "amp", "AMP": return "&"
    case "quot": return "\""
    case "apos": return "'"
    case "lt": return "<"
    case "gt": return ">"
    case "nbsp": return "\u{00a0}"
    default: break
    }
    guard entity.first == "#" else { return nil }
    let isHex = entity.dropFirst().first == "x" || entity.dropFirst().first == "X"
    guard let value = UInt32(entity.dropFirst(isHex ? 2 : 1), radix: isHex ? 16 : 10),
      let scalar = UnicodeScalar(value)
    else { return nil }
    return String(scalar)
  }

  private static func walk(
    _ nodes: [[String: Any]], path: [String]?, isInBar: Bool = false,
    into result: inout [BrowserImportItem]
  ) {
    for node in nodes {
      // Firefox keeps tag entries under a synthetic root; they duplicate real bookmarks.
      if node["guid"] as? String == firefoxTagsRootGUID { continue }
      let rawTitle = node["name"] as? String ?? node["title"] as? String
      let address = node["url"] as? String ?? node["uri"] as? String
      if let address, valid(address) {
        result.append(
          .init(
            id: UUID(), kind: .bookmark,
            title: importTitle(rawTitle, fallback: "Untitled bookmark"), address: address,
            folder: path?.joined(separator: " / "), folderComponents: path,
            isInBar: isInBar))
      } else if let children = node["children"] as? [[String: Any]] ?? node["c"] as? [[String: Any]]
      {
        walk(
          children,
          path: (path ?? []) + [importTitle(rawTitle, fallback: "Untitled folder")],
          isInBar: isInBar, into: &result)
      }
    }
  }

  private static func importTitle(_ value: String?, fallback: String) -> String {
    guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return BrowserLocalization.string(fallback)
    }
    return value
  }

  private static func valid(_ value: String) -> Bool {
    LibraryAddress.destination(value) != nil
  }

  public enum ImportError: Error, LocalizedError {
    case unsupported
    /// macOS keeps the data of another app from this one.
    case accessDenied
    case privateProfile
    case databaseUnavailable(String)
    case tooManyRows

    init(openingFailedWith code: Int32) {
      self = [EPERM, EACCES].contains(code) ? .accessDenied : .unsupported
    }

    public var errorDescription: String? {
      description(language: .currentLaunchLanguage)
    }

    public func description(language: BrowserLanguage) -> String {
      switch self {
      case .unsupported:
        BrowserLocalization.string(
          "Choose a Chrome, Edge, Brave, Arc, Safari, or Firefox profile folder or bookmark export.",
          language: language)
      case .accessDenied:
        BrowserLocalization.string(
          "macOS did not let Shaar read this folder. Allow it in System Settings, Privacy & Security, Files & Folders, then try again.",
          language: language)
      case .privateProfile:
        BrowserLocalization.string(
          "Private browser profiles cannot be imported. Choose a regular profile.",
          language: language)
      case .databaseUnavailable:
        BrowserLocalization.string(
          "The selected browser history database could not be read safely.", language: language)
      case .tooManyRows:
        BrowserLocalization.string(
          "The selected browser profile contains more data than can be imported at once.",
          language: language)
      }
    }
  }
}

extension BrowserImportItem {
  func with(source: BrowserImportSource) -> BrowserImportItem {
    BrowserImportItem(
      id: id, kind: kind, source: source, title: title, address: address, folder: folder,
      folderComponents: folderComponents, visitTimes: visitTimes, addedAt: addedAt,
      isInBar: isInBar)
  }
}
