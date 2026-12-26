// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Changes one place in a settings file of another program. Every other character stays as it is,
/// with the order, the indentation and the comments of its owner.
struct JSONTextEdit {
  enum Failure: Error, Equatable {
    /// Not JSON, or something else stands where a list or an object is expected.
    case notReadable
  }

  private struct Child {
    let key: String?
    let start: Int
    let value: Range<Int>
  }

  private var bytes: [UInt8]

  var data: Data { Data(bytes) }

  /// A missing or empty file counts as an empty object.
  init(_ data: Data?) throws {
    let given = data.map { [UInt8]($0) } ?? []
    bytes = given.allSatisfy(Self.isSpace) ? Array("{}\n".utf8) : given
    guard Self.isObject(Data(bytes)) else { throw Failure.notReadable }
  }

  // MARK: - Changes

  mutating func set(_ value: JSONValue, at path: [String]) throws {
    let (place, missing) = try find(path)
    guard missing.isEmpty else { return try insert(value, under: missing, at: place) }
    bytes.replaceSubrange(place..<(try endOfValue(place)), with: try Self.encoded(value))
  }

  mutating func add(_ item: String, toListAt path: [String]) throws {
    let (place, missing) = try find(path)
    guard missing.isEmpty else {
      return try insert(.array([.string(item)]), under: missing, at: place)
    }
    guard try indexes(of: item, inListAt: place).isEmpty else { return }
    try insert(try Self.encoded(.string(item)), intoContainerAt: place)
  }

  mutating func remove(at path: [String]) throws {
    guard let key = path.last else { return }
    let (place, missing) = try find(Array(path.dropLast()))
    guard missing.isEmpty else { return }
    let children = try children(at: place, open: "{")
    guard let index = children.firstIndex(where: { $0.key == key }) else { return }
    try remove(index, of: children)
    try removeEmptied(at: Array(path.dropLast()))
  }

  mutating func remove(
    _ item: String, fromListAt path: [String], keepsList: Bool = false
  ) throws {
    let (place, missing) = try find(path)
    guard missing.isEmpty, try !indexes(of: item, inListAt: place).isEmpty else { return }
    while let index = try indexes(of: item, inListAt: place).first {
      try remove(index, of: children(at: place, open: "["))
    }
    if !keepsList { try removeEmptied(at: path) }
  }

  /// Takes out what an earlier change made around its entry and what is empty now. Shaar writes no
  /// space after such a name. An empty list that its owner wrote in the usual way stays.
  private mutating func removeEmptied(at path: [String]) throws {
    guard let key = path.last else { return }
    let children = try children(at: find(Array(path.dropLast())).place, open: "{")
    guard let index = children.firstIndex(where: { $0.key == key }) else { return }
    let member = bytes[children[index].start..<children[index].value.upperBound]
    let name = try Self.encoded(.string(key))
    guard ["[]", "{}"].contains(where: { member.elementsEqual(name + Array(":\($0)".utf8)) })
    else { return }
    try remove(index, of: children)
    try removeEmptied(at: Array(path.dropLast()))
  }

  func contains(_ path: [String]) -> Bool { (try? find(path).missing.isEmpty) ?? false }

  // MARK: - Places

  /// The value at the end of the path, or the last object on the way and the keys it lacks.
  private func find(_ path: [String]) throws -> (place: Int, missing: [String]) {
    var place = try skipFiller(0)
    for (index, key) in path.enumerated() {
      guard let child = try children(at: place, open: "{").last(where: { $0.key == key }) else {
        return (place, Array(path[index...]))
      }
      place = child.value.lowerBound
    }
    return (place, [])
  }

  private func indexes(of item: String, inListAt place: Int) throws -> [Int] {
    try children(at: place, open: "[").enumerated().compactMap { index, child in
      guard Self.quotes.contains(bytes[child.value.lowerBound]) else { return nil }
      return try string(child.value) == item ? index : nil
    }
  }

  private mutating func insert(_ value: JSONValue, under keys: [String], at place: Int) throws {
    guard let key = keys.first else { return }
    let whole = keys.dropFirst().reversed().reduce(value) { .object([$1: $0]) }
    let member = try Self.encoded(.string(key)) + [Self.colon] + Self.encoded(whole)
    try insert(member, intoContainerAt: place)
  }

  /// First in the container, with the same space in front of it as the entry that was first.
  private mutating func insert(_ entry: [UInt8], intoContainerAt place: Int) throws {
    let isEmpty = try children(at: place, open: bytes[place]).isEmpty
    let start = place + 1
    let space = Array(bytes[start...].prefix(while: Self.isSpace))
    bytes.insert(contentsOf: isEmpty ? entry : space + entry + [Self.comma], at: start)
  }

  /// Takes the entry and one comma. Every comment stays, because it can belong to a neighbour.
  private mutating func remove(_ index: Int, of children: [Child]) throws {
    let child = children[index]
    let entry = child.start..<child.value.upperBound
    guard index > 0, index + 1 == children.count else {
      let comma = try skipFiller(entry.upperBound)
      if bytes[comma] == Self.comma { removeComma(at: comma) }
      return bytes.removeSubrange(entry)
    }
    let gap = children[index - 1].value.upperBound..<child.start
    let hasComment = bytes[gap].contains { !Self.isSpace($0) && $0 != Self.comma }
    let comma = try skipFiller(gap.lowerBound)
    bytes.removeSubrange(entry)
    if hasComment { bytes.remove(at: comma) } else { bytes.removeSubrange(gap) }
  }

  private mutating func removeComma(at place: Int) {
    let end = bytes[(place + 1)...].firstIndex { !Self.isSpace($0) } ?? bytes.endIndex
    bytes.removeSubrange(place..<end)
  }

  // MARK: - Reading

  private func children(at place: Int, open: Unicode.Scalar) throws -> [Child] {
    try children(at: place, open: UInt8(ascii: open))
  }

  private func children(at place: Int, open: UInt8) throws -> [Child] {
    guard bytes[place] == open, open == Self.openObject || open == Self.openList else {
      throw Failure.notReadable
    }
    let close = open == Self.openObject ? UInt8(ascii: "}") : UInt8(ascii: "]")
    var found: [Child] = []
    var position = try skipFiller(place + 1)
    while bytes[position] != close {
      let start = position
      var key: String?
      if open == Self.openObject {
        guard Self.quotes.contains(bytes[start]) else { throw Failure.notReadable }
        let end = try endOfString(start)
        key = try string(start..<end)
        position = try skipFiller(end)
        guard bytes[position] == Self.colon else { throw Failure.notReadable }
        position = try skipFiller(position + 1)
      }
      let end = try endOfValue(position)
      found.append(Child(key: key, start: start, value: position..<end))
      position = try skipFiller(end)
      if bytes[position] == close { break }
      guard bytes[position] == Self.comma else { throw Failure.notReadable }
      position = try skipFiller(position + 1)
    }
    return found
  }

  private func endOfValue(_ start: Int) throws -> Int {
    switch bytes[start] {
    case let quote where Self.quotes.contains(quote): return try endOfString(start)
    case Self.openObject, Self.openList:
      let last = try children(at: start, open: bytes[start]).last?.value.upperBound ?? start + 1
      var end = try skipFiller(last)
      if bytes[end] == Self.comma { end = try skipFiller(end + 1) }
      return end + 1
    default:
      let end = bytes[start...].firstIndex {
        Self.isSpace($0) || $0 == Self.comma || $0 == Self.slash || Self.closers.contains($0)
      }
      guard let end, end > start else { throw Failure.notReadable }
      return end
    }
  }

  private func endOfString(_ start: Int) throws -> Int {
    var position = start + 1
    while position < bytes.count {
      switch bytes[position] {
      case bytes[start]: return position + 1
      case Self.backslash: position += 2
      default: position += 1
      }
    }
    throw Failure.notReadable
  }

  /// The next place that is neither space nor comment.
  private func skipFiller(_ start: Int) throws -> Int {
    var position = start
    if start == 0, bytes.starts(with: "\u{FEFF}".utf8) { position += 3 }
    while position < bytes.count {
      if Self.isSpace(bytes[position]) {
        position += 1
      } else if bytes[position...].starts(with: "//".utf8) {
        // Match Foundation's JSON5 reader, including files with CR-only line endings.
        position = bytes[position...].firstIndex { $0 == 10 || $0 == 13 } ?? bytes.count
      } else if bytes[position...].starts(with: "/*".utf8) {
        position += 2
        while position < bytes.count, !bytes[position...].starts(with: "*/".utf8) { position += 1 }
        position += 2
      } else {
        return position
      }
    }
    throw Failure.notReadable
  }

  private func string(_ range: Range<Int>) throws -> String {
    guard
      let text = try? JSONSerialization.jsonObject(
        with: Data(bytes[range]), options: [.json5Allowed, .fragmentsAllowed]) as? String
    else {
      throw Failure.notReadable
    }
    return text
  }

  private static func encoded(_ value: JSONValue) throws -> [UInt8] {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return [UInt8](try encoder.encode(value))
  }

  /// JSON5 because some programs allow comments in their settings.
  private static func isObject(_ data: Data) -> Bool {
    (try? JSONSerialization.jsonObject(with: data, options: .json5Allowed)) is [String: Any]
  }

  private static let quotes = [UInt8(ascii: "\""), UInt8(ascii: "'")]
  private static let backslash = UInt8(ascii: "\\")
  private static let comma = UInt8(ascii: ",")
  private static let colon = UInt8(ascii: ":")
  private static let slash = UInt8(ascii: "/")
  private static let openObject = UInt8(ascii: "{")
  private static let openList = UInt8(ascii: "[")
  private static let closers = [UInt8(ascii: "}"), UInt8(ascii: "]")]

  private static func isSpace(_ byte: UInt8) -> Bool {
    byte == 0x20 || (0x09...0x0D).contains(byte)
  }
}
