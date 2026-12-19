// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A strictly typed, Sendable representation of an arbitrary JSON value.
public enum JSONValue: Codable, Equatable, Sendable {
  case null
  case bool(Bool)
  case int(Int64)
  case double(Double)
  case string(String)
  case array([JSONValue])
  case object([String: JSONValue])

  public init(from decoder: Decoder) throws {
    if let objectContainer = try? decoder.container(keyedBy: AnyCodingKey.self) {
      var dictionary: [String: JSONValue] = [:]
      dictionary.reserveCapacity(objectContainer.allKeys.count)
      for key in objectContainer.allKeys {
        dictionary[key.stringValue] = try objectContainer.decode(JSONValue.self, forKey: key)
      }
      self = .object(dictionary)
      return
    }

    if var arrayContainer = try? decoder.unkeyedContainer() {
      var items: [JSONValue] = []
      if let count = arrayContainer.count {
        items.reserveCapacity(count)
      }
      while !arrayContainer.isAtEnd {
        items.append(try arrayContainer.decode(JSONValue.self))
      }
      self = .array(items)
      return
    }

    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let boolValue = try? container.decode(Bool.self) {
      self = .bool(boolValue)
    } else if let intValue = try? container.decode(Int64.self) {
      self = .int(intValue)
    } else if let doubleValue = try? container.decode(Double.self) {
      self = .double(doubleValue)
    } else if let stringValue = try? container.decode(String.self) {
      self = .string(stringValue)
    } else {
      throw DecodingError.dataCorruptedError(
        in: container, debugDescription: "Unsupported JSON value.")
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .null:
      try container.encodeNil()
    case .bool(let value):
      try container.encode(value)
    case .int(let value):
      try container.encode(value)
    case .double(let value):
      guard value.isFinite else {
        throw EncodingError.invalidValue(
          value,
          EncodingError.Context(
            codingPath: encoder.codingPath,
            debugDescription: "JSON does not support non-finite floating point values."))
      }
      try container.encode(value)
    case .string(let value):
      try container.encode(value)
    case .array(let value):
      try container.encode(value)
    case .object(let value):
      try container.encode(value)
    }
  }

  public var isNull: Bool {
    if case .null = self { return true }
    return false
  }

  public var boolValue: Bool? {
    if case .bool(let value) = self { return value }
    return nil
  }

  public var intValue: Int64? {
    if case .int(let value) = self { return value }
    return nil
  }

  public var doubleValue: Double? {
    switch self {
    case .double(let value):
      return value
    case .int(let value):
      return Double(value)
    default:
      return nil
    }
  }

  public var stringValue: String? {
    if case .string(let value) = self { return value }
    return nil
  }

  public var arrayValue: [JSONValue]? {
    if case .array(let value) = self { return value }
    return nil
  }

  public var objectValue: [String: JSONValue]? {
    if case .object(let value) = self { return value }
    return nil
  }

  public subscript(key: String) -> JSONValue? {
    guard case .object(let dictionary) = self else { return nil }
    return dictionary[key]
  }

  public subscript(index: Int) -> JSONValue? {
    guard case .array(let items) = self, items.indices.contains(index) else { return nil }
    return items[index]
  }
}

extension JSONValue: ExpressibleByBooleanLiteral {
  public init(booleanLiteral value: Bool) { self = .bool(value) }
}

extension JSONValue: ExpressibleByIntegerLiteral {
  public init(integerLiteral value: Int64) { self = .int(value) }
}

extension JSONValue: ExpressibleByFloatLiteral {
  public init(floatLiteral value: Double) { self = .double(value) }
}

extension JSONValue: ExpressibleByStringLiteral {
  public init(stringLiteral value: String) { self = .string(value) }
}

extension JSONValue: ExpressibleByArrayLiteral {
  public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
}

extension JSONValue: ExpressibleByDictionaryLiteral {
  public init(dictionaryLiteral elements: (String, JSONValue)...) {
    self = .object(Dictionary(elements, uniquingKeysWith: { _, latest in latest }))
  }
}

/// A JSON-RPC request/response identifier that preserves exact JSON integer vs. string types.
public enum JSONRPCID: Codable, Equatable, Hashable, Sendable {
  case int(Int64)
  case string(String)

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    // Reject JSON booleans before attempting numeric decoding.
    if (try? container.decode(Bool.self)) != nil {
      throw DecodingError.typeMismatch(
        JSONRPCID.self,
        DecodingError.Context(
          codingPath: decoder.codingPath,
          debugDescription: "JSON-RPC id must be an integer or string, not a boolean."))
    }
    if let intValue = try? container.decode(Int64.self) {
      self = .int(intValue)
    } else if let stringValue = try? container.decode(String.self) {
      self = .string(stringValue)
    } else {
      throw DecodingError.typeMismatch(
        JSONRPCID.self,
        DecodingError.Context(
          codingPath: decoder.codingPath,
          debugDescription: "JSON-RPC id must be an integer or string."))
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .int(let value):
      try container.encode(value)
    case .string(let value):
      try container.encode(value)
    }
  }
}

private struct AnyCodingKey: CodingKey {
  let stringValue: String
  var intValue: Int? { nil }

  init?(stringValue: String) {
    self.stringValue = stringValue
  }

  init?(intValue: Int) {
    return nil
  }
}

/// Fast linear byte scan that rejects deeply nested or overly dense JSON payloads before handing
/// them to `JSONDecoder`.
///
/// Rejects empty payloads, invalid UTF-8, raw NUL bytes, unbalanced closing delimiters, nesting
/// deeper than `maxDepth`, and structural token counts (`{`, `[`, `:`, `,`) exceeding `maxNodes`.
/// Tracks backslash escapes per byte so `"\\"` closes string literals accurately.
public func validateJSONNestingDepth(
  _ data: Data,
  maxDepth: Int = AgentProtocolConstants.maxNestingDepth,
  maxNodes: Int = AgentProtocolConstants.maxJSONStructuralNodes
) -> Bool {
  guard maxDepth >= 0, maxNodes >= 0, !data.isEmpty else { return false }
  guard String(data: data, encoding: .utf8) != nil else { return false }
  return data.withUnsafeBytes { rawBuffer in
    var depth = 0
    var nodes = 0
    var inString = false
    var escaped = false
    for byte in rawBuffer {
      if byte == 0x00 {
        return false
      }
      if inString {
        if escaped {
          escaped = false
        } else if byte == 0x5C {  // '\'
          escaped = true
        } else if byte == 0x22 {  // '"'
          inString = false
        }
      } else {
        switch byte {
        case 0x22:  // '"'
          inString = true
        case 0x7B, 0x5B:  // '{', '['
          depth += 1
          if depth > maxDepth { return false }
          nodes += 1
          if nodes > maxNodes { return false }
        case 0x3A, 0x2C:  // ':', ','
          nodes += 1
          if nodes > maxNodes { return false }
        case 0x7D, 0x5D:  // '}', ']'
          depth -= 1
          if depth < 0 { return false }
        default:
          break
        }
      }
    }
    return depth == 0 && !inString
  }
}
