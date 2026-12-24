// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Compression
import Foundation

/// Reads the file in which Firefox keeps its windows and tabs: JSON, packed with LZ4.
enum FirefoxSessionReader {
  private typealias Object = [String: Any]

  private static let signature = Data("mozLz40\0".utf8)
  private static let maximumUnpackedSize = 256 * 1024 * 1024

  static func read(_ data: Data) throws -> ForeignTabs {
    guard let root = try? JSONSerialization.jsonObject(with: unpacked(data)) as? Object,
      let windows = root["windows"] as? [Any]
    else { throw BrowserImport.ImportError.unsupported }
    var result = ForeignTabs()
    for case let window as Object in windows
    where window["isPopup"] as? Bool != true && window["isPrivate"] as? Bool != true {
      add(groups: window["groups"], to: &result)
      result.tabs += objects(window["tabs"]).map { tab($0, group: $0["groupId"] as? String) }
    }
    let saved = objects(root["savedGroups"])
    add(groups: saved, to: &result)
    for group in saved {
      let id = group["id"] as? String
      result.tabs += objects(group["tabs"]).map { tab($0["state"] as? Object ?? $0, group: id) }
    }
    return result
  }

  static func unpacked(_ data: Data) throws -> Data {
    var file = ForeignBytes(data)
    guard file.bytes(signature.count) == signature, let size = file.number(UInt32.self), size > 0,
      size <= maximumUnpackedSize, let packed = file.bytes(data.count - signature.count - 4),
      !packed.isEmpty
    else { throw BrowserImport.ImportError.unsupported }
    var unpacked = Data(count: Int(size))
    let written = unpacked.withUnsafeMutableBytes { target in
      packed.withUnsafeBytes { source in
        compression_decode_buffer(
          target.bindMemory(to: UInt8.self).baseAddress!, target.count,
          source.bindMemory(to: UInt8.self).baseAddress!, source.count, nil,
          COMPRESSION_LZ4_RAW)
      }
    }
    guard written == size else { throw BrowserImport.ImportError.unsupported }
    return unpacked
  }

  private static func objects(_ value: Any?) -> [Object] {
    (value as? [Any] ?? []).compactMap { $0 as? Object }
  }

  private static func add(groups: Any?, to result: inout ForeignTabs) {
    for group in objects(groups) {
      guard let id = group["id"] as? String, let name = group["name"] as? String else { continue }
      result.groupNames[id] = name
    }
  }

  /// The page in front. Its place counts from one, and a damaged file can have any number there.
  private static func tab(_ tab: Object, group: String?) -> ForeignTabs.Tab {
    let pages = objects(tab["entries"])
    let place = (tab["index"] as? Int ?? pages.count) &- 1
    let page = pages.indices.contains(place) ? pages[place] : pages.last
    return ForeignTabs.Tab(
      address: page?["url"] as? String, title: page?["title"] as? String,
      isPinned: tab["pinned"] as? Bool ?? false, group: group)
  }
}
