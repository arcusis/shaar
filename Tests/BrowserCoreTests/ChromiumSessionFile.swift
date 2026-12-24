// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Writes an invented session file in the shape that Chrome and Edge use.
struct ChromiumSessionFile {
  private(set) var data = Data()

  init(version: Int32 = 3) {
    data.append(littleEndian: UInt32(0x5353_4E53))
    data.append(littleEndian: version)
  }

  mutating func window(_ id: Int32, kind: Int32 = 0) { change(9, id, kind) }
  mutating func closeWindow(_ id: Int32) { change(17, id, 0, 0, 0) }
  mutating func closeTab(_ id: Int32) { change(16, id, 0, 0, 0) }
  mutating func select(page: Int32, in tab: Int32) { change(7, tab, page) }
  mutating func removePages(in tab: Int32, fromEnd index: Int32) { change(5, tab, index) }
  mutating func removePages(in tab: Int32, fromStart count: Int32) { change(11, tab, count) }
  mutating func removePages(in tab: Int32, at index: Int32, count: Int32) {
    change(24, tab, index, count)
  }

  mutating func tab(
    _ id: Int32, in window: Int32, at index: Int32, address: String, title: String = "",
    isPinned: Bool = false, group: UInt64? = nil
  ) {
    change(0, window, id)
    change(2, id, index)
    page(0, in: id, address: address, title: title)
    change(7, id, 0)
    if isPinned { change(12, id, 1) }
    if let group { put(id, in: group) }
  }

  mutating func page(_ index: Int32, in tab: Int32, address: String, title: String = "") {
    var content = Data()
    content.append(littleEndian: tab)
    content.append(littleEndian: index)
    content.append(text: address)
    content.append(wideText: title)
    content.append(littleEndian: Int32(0))
    changeWithLength(6, content)
  }

  mutating func put(_ tab: Int32, in group: UInt64?) {
    var content = Data()
    content.append(littleEndian: tab)
    content.append(littleEndian: Int32(0))
    content.append(littleEndian: group ?? 0)
    content.append(littleEndian: group ?? 0)
    content.append(littleEndian: UInt64(group == nil ? 0 : 1))
    change(25, content)
  }

  mutating func name(group: UInt64, _ name: String) {
    var content = Data()
    content.append(littleEndian: group)
    content.append(littleEndian: group)
    content.append(wideText: name)
    content.append(littleEndian: UInt32(4))
    changeWithLength(27, content)
  }

  mutating func change(_ kind: UInt8, _ values: Int32...) {
    var content = Data()
    for value in values { content.append(littleEndian: value) }
    change(kind, content)
  }

  mutating func change(_ kind: UInt8, _ content: Data) {
    data.append(littleEndian: UInt16(content.count + 1))
    data.append(kind)
    data.append(content)
  }

  private mutating func changeWithLength(_ kind: UInt8, _ content: Data) {
    var whole = Data()
    whole.append(littleEndian: UInt32(content.count))
    change(kind, whole + content)
  }
}

extension Data {
  mutating func append(littleEndian value: some FixedWidthInteger) {
    Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
  }

  fileprivate mutating func append(text: String) {
    let bytes = Data(text.utf8)
    append(littleEndian: Int32(bytes.count))
    append(filledUp: bytes)
  }

  fileprivate mutating func append(wideText: String) {
    var bytes = Data()
    for unit in wideText.utf16 { bytes.append(littleEndian: unit) }
    append(littleEndian: Int32(bytes.count / 2))
    append(filledUp: bytes)
  }

  private mutating func append(filledUp bytes: Data) {
    append(bytes)
    append(Data(count: (4 - bytes.count % 4) % 4))
  }
}
