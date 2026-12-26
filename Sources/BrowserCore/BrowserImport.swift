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
      let remaining = maximumSize - data.count
      let toRead = remaining < buffer.count ? remaining + 1 : buffer.count
      let count = Darwin.read(descriptor, &buffer, toRead)
      if count < 0 {
        if errno == EINTR { continue }
        throw BrowserImport.ImportError.unsupported
      }
      if count == 0 { break }
      guard data.count + count <= maximumSize else { throw BrowserImport.ImportError.unsupported }
      buffer.withUnsafeBufferPointer { bytes in
        if let base = bytes.baseAddress { data.append(base, count: count) }
      }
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
  private var parentIDStrings: [UUID: String] = [:]
  private var lastResolvedPath: (rootID: UUID, components: [String], parentID: UUID)?

  init(minimumCapacity: Int = 0) {
    if minimumCapacity > 0 { operations.reserveCapacity(minimumCapacity) }
  }

  mutating func add(_ item: BrowserImportItem, in rootID: UUID) {
    let parent: UUID
    if let components = item.folderComponents, !components.isEmpty {
      if let cached = lastResolvedPath, cached.rootID == rootID, cached.components == components {
        parent = cached.parentID
      } else {
        var current = rootID
        for name in components {
          let key = FolderKey(parentID: current, name: name)
          if let existing = folders[key] {
            current = existing
          } else {
            current = addFolder(name, id: UUID(), in: current, addedAt: nil)
          }
        }
        parent = current
        lastResolvedPath = (rootID, components, parent)
      }
    } else {
      parent = rootID
    }
    if item.kind == .folder {
      // Always a folder of its own. What follows under this name belongs into it.
      _ = addFolder(item.title, id: item.id, in: parent, addedAt: item.addedAt)
      lastResolvedPath = nil
    } else {
      append(
        item.title, idString: item.id.uuidString.lowercased(), in: parent, addedAt: item.addedAt,
        address: item.address)
    }
  }

  private mutating func addFolder(
    _ name: String, id: UUID, in parent: UUID, addedAt: Date?
  ) -> UUID {
    folders[FolderKey(parentID: parent, name: name)] = id
    let idString = id.uuidString.lowercased()
    parentIDStrings[id] = idString
    append(name, idString: idString, in: parent, addedAt: addedAt, address: nil)
    return id
  }

  private mutating func append(
    _ title: String, idString: String, in parent: UUID, addedAt: Date?, address: String?
  ) {
    let parentString: String
    if let cached = parentIDStrings[parent] {
      parentString = cached
    } else {
      let lowercased = parent.uuidString.lowercased()
      parentIDStrings[parent] = lowercased
      parentString = lowercased
    }
    let shortenedTitle = Self.shortened(title)
    let operation: [String: Any]
    switch (address, addedAt) {
    case (let address?, let addedAt?):
      operation = [
        "op": "add", "id": idString, "parent": parentString,
        "k": "u", "t": shortenedTitle, "u": address,
        "a": Double(Int64(addedAt.timeIntervalSince1970 * 1_000)),
      ]
    case (let address?, nil):
      operation = [
        "op": "add", "id": idString, "parent": parentString,
        "k": "u", "t": shortenedTitle, "u": address,
      ]
    case (nil, let addedAt?):
      operation = [
        "op": "add", "id": idString, "parent": parentString,
        "k": "f", "t": shortenedTitle,
        "a": Double(Int64(addedAt.timeIntervalSince1970 * 1_000)),
      ]
    case (nil, nil):
      operation = [
        "op": "add", "id": idString, "parent": parentString,
        "k": "f", "t": shortenedTitle,
      ]
    }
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
    let fileExtension = url.pathExtension.lowercased()
    if fileExtension == "html" || fileExtension == "htm" {
      guard let html = String(data: data, encoding: .utf8) else { throw ImportError.unsupported }
      return htmlBookmarks(html)
    }
    if fileExtension == "plist" {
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
      var latestMillis = Int64(item.visitTimes[0].timeIntervalSince1970 * 1_000)
      for visit in item.visitTimes {
        // The engine accepts whole milliseconds only; Chrome and Safari store finer times.
        let millis = Int64(visit.timeIntervalSince1970 * 1_000)
        visits.append(Double(millis))
        if latestMillis < millis { latestMillis = millis }
      }
      rows.append([
        "u": item.address, "t": item.title, "n": visits.count,
        "l": Double(latestMillis),
        "v": visits, "s": item.source.rawValue,
      ])
    }
    return rows
  }

  /// Without `barID`, what was in the bookmarks bar goes to the other bookmarks too.
  public static func operations(
    for items: [BrowserImportItem], otherFolderID: UUID, barID: UUID? = nil
  ) -> [[String: Any]] {
    var bookmarkCount = 0
    for item in items where item.kind != .history { bookmarkCount += 1 }
    var builder = BookmarkOperations(minimumCapacity: bookmarkCount)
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
    if let dictionaryTitle, hasNonWhitespace(dictionaryTitle) {
      return dictionaryTitle
    }
    return node["Title"] as? String
  }

  private static func walkSafari(
    _ rootNodes: [[String: Any]], path: [String]?, isTopLevel: Bool,
    into result: inout [BrowserImportItem]
  ) {
    var stack:
      [(nodes: [[String: Any]], index: Int, path: [String]?, folder: String?, isTopLevel: Bool)] = [
        (rootNodes, 0, path, path?.joined(separator: " / "), isTopLevel)
      ]
    let untitledBookmark = BrowserLocalization.string("Untitled bookmark")
    let untitledFolder = BrowserLocalization.string("Untitled folder")
    while !stack.isEmpty {
      let frameIndex = stack.count - 1
      if stack[frameIndex].index >= stack[frameIndex].nodes.count {
        stack.removeLast()
        continue
      }
      let node = stack[frameIndex].nodes[stack[frameIndex].index]
      stack[frameIndex].index += 1
      if node["WebBookmarkType"] as? String == safariProxyType { continue }
      if let address = node["URLString"] as? String, valid(address) {
        result.append(
          .init(
            id: UUID(), kind: .bookmark,
            title: importTitle(safariLeafTitle(node), fallbackValue: untitledBookmark),
            address: address,
            folder: stack[frameIndex].folder, folderComponents: stack[frameIndex].path))
        continue
      }
      let listTitle = node["Title"] as? String
      if listTitle == safariReadingListTitle { continue }
      guard let children = node["Children"] as? [[String: Any]], !children.isEmpty else {
        continue
      }
      let isTopLevelList =
        stack[frameIndex].isTopLevel && listTitle.map(safariTopLevelListTitles.contains) == true
      if isTopLevelList {
        stack.append((children, 0, stack[frameIndex].path, stack[frameIndex].folder, false))
      } else {
        let folderName = importTitle(listTitle, fallbackValue: untitledFolder)
        let childPath = (stack[frameIndex].path ?? []) + [folderName]
        let childFolder =
          if let parentFolder = stack[frameIndex].folder {
            "\(parentFolder) / \(folderName)"
          } else {
            folderName
          }
        stack.append((children, 0, childPath, childFolder, false))
      }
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

  private enum HTMLBookmarkTag { case dl, h3, a }

  /// Firefox's exported bookmarks.html uses the standard Netscape bookmark format.
  private static func htmlBookmarks(_ html: String) -> [BrowserImportItem] {
    var copy = html
    return copy.withUTF8 { bytes in
      var result: [BrowserImportItem] = []
      var folderStack: [String] = []
      var cachedFolderName: String?
      var cachedFolderNameValid = true
      var pendingFolder: (title: String, addedAt: Date?)?
      var capture: (tag: HTMLBookmarkTag, start: Int, href: String?, addedAt: Date?)?
      let untitledBookmark = BrowserLocalization.string("Untitled bookmark")
      let untitledFolder = BrowserLocalization.string("Untitled folder")
      var index = 0
      while index < bytes.count {
        guard bytes[index] == 60 else {
          index += 1
          continue
        }
        if index + 3 < bytes.count, bytes[index] == 60, bytes[index + 1] == 33,
          bytes[index + 2] == 45, bytes[index + 3] == 45
        {
          index += 4
          while index + 2 < bytes.count,
            !(bytes[index] == 45 && bytes[index + 1] == 45 && bytes[index + 2] == 62)
          { index += 1 }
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
        let nameEnd = index
        let tag = htmlTag(in: bytes, range: nameStart..<nameEnd)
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
        guard let tag else { continue }
        if let active = capture, closing, tag == active.tag {
          let content = String(
            decoding: UnsafeBufferPointer(rebasing: bytes[active.start..<tokenStart]), as: UTF8.self
          )
          if active.tag == .h3 {
            pendingFolder = (
              importTitle(htmlText(content), fallbackValue: untitledFolder), active.addedAt
            )
          } else if let href = active.href {
            let address = htmlText(href)
            if valid(address) {
              let title = importTitle(htmlText(content), fallbackValue: untitledBookmark)
              if !cachedFolderNameValid {
                cachedFolderName =
                  folderStack.isEmpty ? nil : folderStack.joined(separator: " / ")
                cachedFolderNameValid = true
              }
              result.append(
                BrowserImportItem(
                  title: title, address: address, folder: cachedFolderName,
                  folderComponents: folderStack, addedAt: active.addedAt))
            }
          }
          capture = nil
        }
        if closing && tag == .dl {
          if !folderStack.isEmpty {
            folderStack.removeLast()
            cachedFolderNameValid = false
          }
        } else if !closing && tag == .dl, let folder = pendingFolder {
          result.append(
            BrowserImportItem(
              kind: .folder, title: folder.title, address: "", folderComponents: folderStack,
              addedAt: folder.addedAt))
          folderStack.append(folder.title)
          cachedFolderNameValid = false
          pendingFolder = nil
        } else if !closing && (tag == .h3 || tag == .a) {
          let attributes = htmlAttributes(
            in: bytes, range: nameEnd..<tokenEnd, needHref: tag == .a)
          capture = (
            tag, tokenEnd, attributes.href,
            attributes.addDate.flatMap(Double.init).flatMap(BookmarkDate.date)
          )
        }
      }
      return result
    }
  }

  private static func asciiLowercased(_ byte: UInt8) -> UInt8 {
    (byte >= 65 && byte <= 90) ? byte + 32 : byte
  }

  private static func htmlTag(
    in bytes: UnsafeBufferPointer<UInt8>, range: Range<Int>
  ) -> HTMLBookmarkTag? {
    let count = range.count
    if count == 1 {
      return asciiLowercased(bytes[range.lowerBound]) == 97 ? .a : nil
    }
    if count == 2 {
      let first = asciiLowercased(bytes[range.lowerBound])
      let second = asciiLowercased(bytes[range.lowerBound + 1])
      if first == 100 && second == 108 { return .dl }
      if first == 104 && second == 51 { return .h3 }
    }
    return nil
  }

  private static func matchesASCII(
    _ bytes: UnsafeBufferPointer<UInt8>, range: Range<Int>, lowercased target: StaticString
  ) -> Bool {
    guard range.count == target.utf8CodeUnitCount else { return false }
    return target.withUTF8Buffer { targetBytes in
      for offset in 0..<targetBytes.count {
        if asciiLowercased(bytes[range.lowerBound + offset]) != targetBytes[offset] {
          return false
        }
      }
      return true
    }
  }

  private static func isNameByte(_ byte: UInt8) -> Bool {
    (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) || (byte >= 48 && byte <= 57)
  }

  /// Includes the signs in `ADD_DATE` and `DATA-HREF`, so neither is taken for its last word.
  private static func isAttributeNameByte(_ byte: UInt8) -> Bool {
    isNameByte(byte) || byte == 45 || byte == 95
  }

  private static func htmlAttributes(
    in bytes: UnsafeBufferPointer<UInt8>, range: Range<Int>, needHref: Bool
  ) -> (href: String?, addDate: String?) {
    var href: String?
    var addDate: String?
    var index = range.lowerBound
    let end = range.upperBound
    while index < end {
      while index < end
        && (bytes[index] == 32 || bytes[index] == 9 || bytes[index] == 10 || bytes[index] == 13
          || bytes[index] == 47 || bytes[index] == 62)
      { index += 1 }
      guard index < end else { break }
      let start = index
      while index < end && isAttributeNameByte(bytes[index]) { index += 1 }
      if index == start {
        index += 1
        continue
      }
      let nameRange = start..<index
      while index < end
        && (bytes[index] == 32 || bytes[index] == 9 || bytes[index] == 10 || bytes[index] == 13)
      {
        index += 1
      }
      guard index < end && bytes[index] == 61 else { continue }
      index += 1
      while index < end
        && (bytes[index] == 32 || bytes[index] == 9 || bytes[index] == 10 || bytes[index] == 13)
      {
        index += 1
      }
      guard index < end else { break }
      let quote = bytes[index] == 34 || bytes[index] == 39 ? bytes[index] : 0
      if quote != 0 { index += 1 }
      let valueStart = index
      while index < end
        && (quote != 0
          ? bytes[index] != quote
          : bytes[index] != 32 && bytes[index] != 62 && bytes[index] != 9 && bytes[index] != 10
            && bytes[index] != 13)
      { index += 1 }
      let valueEnd = index
      if quote != 0 && index < end { index += 1 }
      if needHref && href == nil && matchesASCII(bytes, range: nameRange, lowercased: "href") {
        href = String(
          decoding: UnsafeBufferPointer(rebasing: bytes[valueStart..<valueEnd]), as: UTF8.self)
        if addDate != nil { break }
      } else if addDate == nil && matchesASCII(bytes, range: nameRange, lowercased: "add_date") {
        addDate = String(
          decoding: UnsafeBufferPointer(rebasing: bytes[valueStart..<valueEnd]), as: UTF8.self)
        if !needHref || href != nil { break }
      }
    }
    return (href, addDate)
  }

  private static func htmlText(_ value: String) -> String {
    var copy = value
    return copy.withUTF8 { bytes in
      var firstSpecial = 0
      while firstSpecial < bytes.count && bytes[firstSpecial] != 60 && bytes[firstSpecial] != 38 {
        firstSpecial += 1
      }
      guard firstSpecial < bytes.count else { return value }
      var output: [UInt8] = []
      output.reserveCapacity(bytes.count)
      if firstSpecial > 0 {
        output.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[..<firstSpecial]))
      }
      var index = firstSpecial
      var inTag = false
      while index < bytes.count {
        let byte = bytes[index]
        if byte == 60 {
          inTag = true
          index += 1
          continue
        }
        if inTag {
          if byte == 62 { inTag = false }
          index += 1
          continue
        }
        if byte == 38 {
          var end = index + 1
          while end < bytes.count && end - index <= 12 && bytes[end] != 59 { end += 1 }
          if end < bytes.count && bytes[end] == 59,
            let decoded = decodeHTMLEntity(
              String(
                decoding: UnsafeBufferPointer(rebasing: bytes[(index + 1)..<end]), as: UTF8.self))
          {
            output.append(contentsOf: decoded.utf8)
            index = end + 1
            continue
          }
        }
        output.append(byte)
        index += 1
      }
      return String(decoding: output, as: UTF8.self)
    }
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
    _ rootNodes: [[String: Any]], path: [String]?, isInBar: Bool = false,
    into result: inout [BrowserImportItem]
  ) {
    var stack: [(nodes: [[String: Any]], index: Int, path: [String]?, folder: String?)] = [
      (rootNodes, 0, path, path?.joined(separator: " / "))
    ]
    let untitledBookmark = BrowserLocalization.string("Untitled bookmark")
    let untitledFolder = BrowserLocalization.string("Untitled folder")
    while !stack.isEmpty {
      let frameIndex = stack.count - 1
      if stack[frameIndex].index >= stack[frameIndex].nodes.count {
        stack.removeLast()
        continue
      }
      let node = stack[frameIndex].nodes[stack[frameIndex].index]
      stack[frameIndex].index += 1
      // Firefox keeps tag entries under a synthetic root; they duplicate real bookmarks.
      if node["guid"] as? String == firefoxTagsRootGUID { continue }
      let rawTitle = node["name"] as? String ?? node["title"] as? String
      let address = node["url"] as? String ?? node["uri"] as? String
      if let address, valid(address) {
        result.append(
          .init(
            id: UUID(), kind: .bookmark,
            title: importTitle(rawTitle, fallbackValue: untitledBookmark), address: address,
            folder: stack[frameIndex].folder, folderComponents: stack[frameIndex].path,
            isInBar: isInBar))
      } else if let children = node["children"] as? [[String: Any]] ?? node["c"]
        as? [[String: Any]],
        !children.isEmpty
      {
        let folderName = importTitle(rawTitle, fallbackValue: untitledFolder)
        let childPath = (stack[frameIndex].path ?? []) + [folderName]
        let childFolder =
          if let parentFolder = stack[frameIndex].folder {
            "\(parentFolder) / \(folderName)"
          } else {
            folderName
          }
        stack.append((children, 0, childPath, childFolder))
      }
    }
  }

  private static func hasNonWhitespace(_ value: String) -> Bool {
    value.contains { !$0.isWhitespace && !$0.isNewline }
  }

  private static func importTitle(_ value: String?, fallbackValue: String) -> String {
    guard let value, hasNonWhitespace(value) else {
      return fallbackValue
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
