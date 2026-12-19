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

/// Result of pre-decode JSON structural validation, including nesting depth, structural node
/// budget, string literal well-formedness, and duplicate object-key rejection.
public enum JSONStructureValidationResult: Equatable, Sendable {
  case valid
  case empty
  case invalidUTF8
  case malformedJSON(String)
  case duplicateObjectKey(String)
  case nestingTooDeep(maxDepth: Int)
  case structuralNodeBudgetExceeded(maxNodes: Int)
}

private enum JSONStringScanOutcome {
  case parsed(nextIndex: Int, decoded: String?)
  case failed(JSONStructureValidationResult)
}

private struct JSONContainerScanFrame {
  let isObject: Bool
  var expectingKey: Bool
  var seenKeys: Set<String>
}

/// Fast linear byte scan that rejects deeply nested, overly dense, malformed, or duplicate-key
/// JSON payloads before handing them to `JSONDecoder`.
///
/// Rejects empty payloads, invalid UTF-8, raw NUL bytes, unbalanced or mismatched delimiters,
/// duplicate object keys at any nesting level (after JSON string unescaping including `\uXXXX`
/// escapes and UTF-16 surrogate pairs), nesting deeper than `maxDepth`, and structural token
/// counts (`{`, `[`, `:`, `,`) exceeding `maxNodes`.
public func validateJSONStructureAndNoDuplicateKeys(
  _ data: Data,
  maxDepth: Int = AgentProtocolConstants.maxNestingDepth,
  maxNodes: Int = AgentProtocolConstants.maxJSONStructuralNodes
) -> JSONStructureValidationResult {
  guard !data.isEmpty else { return .empty }
  guard maxDepth >= 0 else { return .nestingTooDeep(maxDepth: maxDepth) }
  guard maxNodes >= 0 else { return .structuralNodeBudgetExceeded(maxNodes: maxNodes) }
  guard String(data: data, encoding: .utf8) != nil else { return .invalidUTF8 }

  return data.withUnsafeBytes { rawBuffer in
    var stack: [JSONContainerScanFrame] = []
    stack.reserveCapacity(min(maxDepth, 32))
    var nodes = 0
    var index = 0
    let count = rawBuffer.count

    while index < count {
      let byte = rawBuffer[index]
      if byte == 0x00 {
        return .malformedJSON("Payload contains NUL byte.")
      }

      if let lastIndex = stack.indices.last,
        stack[lastIndex].isObject && stack[lastIndex].expectingKey
      {
        switch byte {
        case 0x20, 0x09, 0x0A, 0x0D:  // JSON whitespace
          index += 1
          continue
        case 0x7D:  // '}'
          stack.removeLast()
          index += 1
          continue
        case 0x22:  // '"'
          switch parseJSONStringToken(in: rawBuffer, startingAt: index, decodeKey: true) {
          case .failed(let error):
            return error
          case .parsed(let nextIndex, let decoded):
            guard let key = decoded else {
              return .malformedJSON("Failed to decode JSON object key.")
            }
            if !stack[lastIndex].seenKeys.insert(key).inserted {
              return .duplicateObjectKey(key)
            }
            stack[lastIndex].expectingKey = false
            index = nextIndex
            continue
          }
        default:
          return .malformedJSON("Expected quoted object key.")
        }
      }

      switch byte {
      case 0x22:  // '"'
        switch parseJSONStringToken(in: rawBuffer, startingAt: index, decodeKey: false) {
        case .failed(let error):
          return error
        case .parsed(let nextIndex, _):
          index = nextIndex
        }
      case 0x7B:  // '{'
        if stack.count + 1 > maxDepth {
          return .nestingTooDeep(maxDepth: maxDepth)
        }
        nodes += 1
        if nodes > maxNodes {
          return .structuralNodeBudgetExceeded(maxNodes: maxNodes)
        }
        stack.append(JSONContainerScanFrame(isObject: true, expectingKey: true, seenKeys: []))
        index += 1
      case 0x5B:  // '['
        if stack.count + 1 > maxDepth {
          return .nestingTooDeep(maxDepth: maxDepth)
        }
        nodes += 1
        if nodes > maxNodes {
          return .structuralNodeBudgetExceeded(maxNodes: maxNodes)
        }
        stack.append(JSONContainerScanFrame(isObject: false, expectingKey: false, seenKeys: []))
        index += 1
      case 0x3A:  // ':'
        nodes += 1
        if nodes > maxNodes {
          return .structuralNodeBudgetExceeded(maxNodes: maxNodes)
        }
        index += 1
      case 0x2C:  // ','
        nodes += 1
        if nodes > maxNodes {
          return .structuralNodeBudgetExceeded(maxNodes: maxNodes)
        }
        if let lastIndex = stack.indices.last, stack[lastIndex].isObject {
          stack[lastIndex].expectingKey = true
        }
        index += 1
      case 0x7D:  // '}'
        guard let top = stack.last, top.isObject else {
          return .malformedJSON("Unbalanced or mismatched closing '}'.")
        }
        stack.removeLast()
        index += 1
      case 0x5D:  // ']'
        guard let top = stack.last, !top.isObject else {
          return .malformedJSON("Unbalanced or mismatched closing ']'.")
        }
        stack.removeLast()
        index += 1
      default:
        index += 1
      }
    }

    guard stack.isEmpty else {
      return .malformedJSON("Unclosed JSON container.")
    }
    return .valid
  }
}

/// Fast linear byte scan that rejects deeply nested, overly dense, malformed, or duplicate-key
/// JSON payloads before handing them to `JSONDecoder`.
public func validateJSONNestingDepth(
  _ data: Data,
  maxDepth: Int = AgentProtocolConstants.maxNestingDepth,
  maxNodes: Int = AgentProtocolConstants.maxJSONStructuralNodes
) -> Bool {
  validateJSONStructureAndNoDuplicateKeys(data, maxDepth: maxDepth, maxNodes: maxNodes) == .valid
}

private func parseJSONStringToken(
  in rawBuffer: UnsafeRawBufferPointer,
  startingAt quoteIndex: Int,
  decodeKey: Bool
) -> JSONStringScanOutcome {
  let count = rawBuffer.count
  var index = quoteIndex + 1

  if !decodeKey {
    while index < count {
      let byte = rawBuffer[index]
      if byte == 0x00 {
        return .failed(.malformedJSON("Payload contains NUL byte."))
      }
      if byte == 0x5C {  // '\'
        index += 1
        guard index < count else {
          return .failed(.malformedJSON("Unterminated escape sequence in JSON string."))
        }
        if rawBuffer[index] == 0x00 {
          return .failed(.malformedJSON("Payload contains NUL byte."))
        }
        index += 1
        continue
      }
      if byte == 0x22 {  // '"'
        return .parsed(nextIndex: index + 1, decoded: nil)
      }
      index += 1
    }
    return .failed(.malformedJSON("Unterminated JSON string literal."))
  }

  var decodedBytes: [UInt8] = []
  while index < count {
    let byte = rawBuffer[index]
    if byte == 0x00 {
      return .failed(.malformedJSON("Payload contains NUL byte."))
    }
    if byte == 0x22 {  // '"'
      guard let key = String(bytes: decodedBytes, encoding: .utf8) else {
        return .failed(.invalidUTF8)
      }
      return .parsed(nextIndex: index + 1, decoded: key)
    }
    if byte == 0x5C {  // '\'
      index += 1
      guard index < count else {
        return .failed(.malformedJSON("Unterminated escape sequence in JSON object key."))
      }
      let escaped = rawBuffer[index]
      switch escaped {
      case 0x22:  // '"'
        decodedBytes.append(0x22)
        index += 1
      case 0x5C:  // '\'
        decodedBytes.append(0x5C)
        index += 1
      case 0x2F:  // '/'
        decodedBytes.append(0x2F)
        index += 1
      case 0x62:  // 'b'
        decodedBytes.append(0x08)
        index += 1
      case 0x66:  // 'f'
        decodedBytes.append(0x0C)
        index += 1
      case 0x6E:  // 'n'
        decodedBytes.append(0x0A)
        index += 1
      case 0x72:  // 'r'
        decodedBytes.append(0x0D)
        index += 1
      case 0x74:  // 't'
        decodedBytes.append(0x09)
        index += 1
      case 0x75:  // 'u'
        index += 1
        guard let highUnit = parseFourHexDigits(in: rawBuffer, at: index) else {
          return .failed(.malformedJSON("Invalid \\uXXXX escape in JSON object key."))
        }
        index += 4
        if (0xD800...0xDBFF).contains(highUnit) {
          guard index + 6 <= count,
            rawBuffer[index] == 0x5C,
            rawBuffer[index + 1] == 0x75,
            let lowUnit = parseFourHexDigits(in: rawBuffer, at: index + 2),
            (0xDC00...0xDFFF).contains(lowUnit)
          else {
            return .failed(.malformedJSON("Unpaired UTF-16 surrogate in JSON object key."))
          }
          index += 6
          let scalarValue = 0x10000 + ((highUnit - 0xD800) << 10) + (lowUnit - 0xDC00)
          guard let scalar = Unicode.Scalar(scalarValue) else {
            return .failed(.malformedJSON("Invalid Unicode scalar in JSON object key."))
          }
          decodedBytes.append(contentsOf: scalar.utf8)
        } else if (0xDC00...0xDFFF).contains(highUnit) {
          return .failed(.malformedJSON("Unpaired UTF-16 low surrogate in JSON object key."))
        } else {
          guard let scalar = Unicode.Scalar(highUnit) else {
            return .failed(.malformedJSON("Invalid Unicode scalar in JSON object key."))
          }
          decodedBytes.append(contentsOf: scalar.utf8)
        }
      default:
        return .failed(.malformedJSON("Invalid escape sequence in JSON object key."))
      }
      continue
    }
    decodedBytes.append(byte)
    index += 1
  }
  return .failed(.malformedJSON("Unterminated JSON object key."))
}

private func parseFourHexDigits(in rawBuffer: UnsafeRawBufferPointer, at start: Int) -> UInt32? {
  guard start + 4 <= rawBuffer.count else { return nil }
  var value: UInt32 = 0
  for offset in 0..<4 {
    let byte = rawBuffer[start + offset]
    let digit: UInt32
    if byte >= 0x30 && byte <= 0x39 {
      digit = UInt32(byte - 0x30)
    } else if byte >= 0x41 && byte <= 0x46 {
      digit = UInt32(byte - 0x41 + 10)
    } else if byte >= 0x61 && byte <= 0x66 {
      digit = UInt32(byte - 0x61 + 10)
    } else {
      return nil
    }
    value = (value << 4) | digit
  }
  return value
}
