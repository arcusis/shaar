// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Takes values from the front of foreign bytes. Nil when too few are left, and never reads beyond.
struct ForeignBytes {
  private var rest: Data

  init(_ data: Data) { rest = data }

  mutating func bytes(_ count: Int) -> Data? {
    guard count >= 0, count <= rest.count else { return nil }
    defer { rest = rest.dropFirst(count) }
    return rest.prefix(count)
  }

  /// A number with its lowest byte first.
  mutating func number<Value: FixedWidthInteger>(_ type: Value.Type) -> Value? {
    guard let bytes = bytes(MemoryLayout<Value>.size) else { return nil }
    return bytes.reversed().reduce(0) { $0 << 8 | Value(truncatingIfNeeded: $1) }
  }

  /// A length and as many bytes of UTF-8, filled up to a multiple of four.
  mutating func text() -> String? {
    padded(unit: 1).map { String(decoding: $0, as: UTF8.self) }
  }

  /// A length and as many units of UTF-16, filled up to a multiple of four bytes.
  mutating func wideText() -> String? {
    padded(unit: 2).map { data in
      let bytes = Array(data)
      let units = stride(from: 0, to: bytes.count, by: 2).map {
        UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8
      }
      return String(decoding: units, as: UTF16.self)
    }
  }

  private mutating func padded(unit: Int) -> Data? {
    guard let length = number(Int32.self), length >= 0 else { return nil }
    let count = Int(length) * unit
    guard let value = bytes(count) else { return nil }
    _ = bytes((4 - count % 4) % 4)
    return value
  }
}
