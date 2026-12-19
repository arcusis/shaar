// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Errors raised while encoding or decoding length-prefixed agent IPC frames.
public enum AgentIPCFrameError: Error, Equatable, Sendable {
  case emptyPayload
  case frameTooLarge(actual: Int, max: Int)
  case nestingTooDeep(maxDepth: Int)
  case malformedJSON(String)
  case readerPoisoned
}

/// Length-prefixed binary framing helper for UTF-8 JSON payloads over Unix domain sockets.
///
/// Each frame consists of a 4-byte big-endian unsigned integer byte length followed by that
/// exact number of UTF-8 JSON bytes.
public enum AgentIPCFrame {
  public static let headerLength: Int = 4

  /// Encodes a raw UTF-8 JSON payload with a 4-byte big-endian length prefix.
  public static func encode(
    _ payload: Data,
    maxBytes: Int = AgentProtocolConstants.maxFrameBytes,
    maxNestingDepth: Int = AgentProtocolConstants.maxNestingDepth
  ) throws -> Data {
    guard !payload.isEmpty else {
      throw AgentIPCFrameError.emptyPayload
    }
    let effectiveMax = min(max(0, maxBytes), Int(UInt32.max))
    guard payload.count <= effectiveMax else {
      throw AgentIPCFrameError.frameTooLarge(actual: payload.count, max: effectiveMax)
    }
    try validatePayload(payload, maxNestingDepth: maxNestingDepth)

    var length = UInt32(payload.count).bigEndian
    var frame = Data(capacity: headerLength + payload.count)
    withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
    frame.append(payload)
    return frame
  }

  /// JSON-encodes `value` and wraps it in a length-prefixed frame.
  public static func encodeJSON<T: Encodable>(
    _ value: T,
    maxBytes: Int = AgentProtocolConstants.maxFrameBytes,
    maxNestingDepth: Int = AgentProtocolConstants.maxNestingDepth,
    encoder: JSONEncoder = JSONEncoder()
  ) throws -> Data {
    let payload = try encoder.encode(value)
    return try encode(payload, maxBytes: maxBytes, maxNestingDepth: maxNestingDepth)
  }

  /// Validates nesting depth, JSON structure, and object-key uniqueness, then decodes `payload`
  /// into `type`.
  public static func decodeJSON<T: Decodable>(
    _ type: T.Type,
    from payload: Data,
    maxNestingDepth: Int = AgentProtocolConstants.maxNestingDepth,
    decoder: JSONDecoder = JSONDecoder()
  ) throws -> T {
    try validatePayload(payload, maxNestingDepth: maxNestingDepth)
    return try decoder.decode(type, from: payload)
  }

  internal static func validatePayload(_ payload: Data, maxNestingDepth: Int) throws {
    switch validateJSONStructureAndNoDuplicateKeys(payload, maxDepth: maxNestingDepth) {
    case .valid:
      return
    case .empty:
      throw AgentIPCFrameError.emptyPayload
    case .nestingTooDeep(let limit):
      throw AgentIPCFrameError.nestingTooDeep(maxDepth: limit)
    case .structuralNodeBudgetExceeded:
      throw AgentIPCFrameError.nestingTooDeep(maxDepth: maxNestingDepth)
    case .duplicateObjectKey(let key):
      throw AgentIPCFrameError.malformedJSON("Duplicate JSON object key '\(key)'.")
    case .invalidUTF8:
      throw AgentIPCFrameError.malformedJSON("Payload is not valid UTF-8.")
    case .malformedJSON(let reason):
      throw AgentIPCFrameError.malformedJSON(reason)
    }
  }
}

/// Incremental, bounded-memory stream decoder for length-prefixed agent IPC frames.
///
/// The reader never pre-allocates storage based on a peer's declared length header and never
/// buffers more than a single active frame (`4 + maxFrameBytes`). On any framing error, the reader
/// latches `isPoisoned` so subsequent `append` calls fail closed until `reset()` is invoked.
public struct AgentFrameReader: Sendable {
  public private(set) var maxFrameBytes: Int
  public let maxNestingDepth: Int
  public private(set) var isPoisoned: Bool = false

  private var buffer = Data()
  private var activePayloadLength: Int?

  public init(
    maxFrameBytes: Int = AgentProtocolConstants.maxFrameBytes,
    maxNestingDepth: Int = AgentProtocolConstants.maxNestingDepth
  ) {
    self.maxFrameBytes = min(max(0, maxFrameBytes), Int(UInt32.max))
    self.maxNestingDepth = maxNestingDepth
  }

  /// Number of unconsumed bytes currently buffered for the active in-progress frame.
  public var bufferedByteCount: Int {
    buffer.count
  }

  /// Updates the maximum permitted payload size (for example, when upgrading after handshake).
  public mutating func setMaxFrameBytes(_ newLimit: Int) {
    maxFrameBytes = min(max(0, newLimit), Int(UInt32.max))
  }

  /// Clears all buffered data and resets the poisoned state.
  public mutating func reset() {
    buffer.removeAll(keepingCapacity: false)
    activePayloadLength = nil
    isPoisoned = false
  }

  /// Appends a received byte chunk and returns all complete validated frame payloads now ready.
  ///
  /// Processes incoming bytes incrementally without buffering beyond the current frame's length.
  /// Any framing or depth error poisons the reader and clears buffered bytes.
  public mutating func append(_ chunk: Data) throws -> [Data] {
    guard !isPoisoned else {
      throw AgentIPCFrameError.readerPoisoned
    }
    guard !chunk.isEmpty else { return [] }

    var frames: [Data] = []
    var cursor = chunk.startIndex

    while cursor < chunk.endIndex {
      if activePayloadLength == nil {
        let headerNeeded = AgentIPCFrame.headerLength - buffer.count
        let available = chunk.distance(from: cursor, to: chunk.endIndex)
        let toCopy = min(headerNeeded, available)
        let nextCursor = chunk.index(cursor, offsetBy: toCopy)
        buffer.append(chunk[cursor..<nextCursor])
        cursor = nextCursor

        guard buffer.count == AgentIPCFrame.headerLength else {
          break
        }

        let declaredLength = readHeaderLength()
        if declaredLength == 0 {
          poison()
          throw AgentIPCFrameError.emptyPayload
        }
        if declaredLength > maxFrameBytes {
          poison()
          throw AgentIPCFrameError.frameTooLarge(actual: declaredLength, max: maxFrameBytes)
        }
        activePayloadLength = declaredLength
      }

      if let declaredLength = activePayloadLength {
        let frameTotal = AgentIPCFrame.headerLength + declaredLength
        let payloadNeeded = frameTotal - buffer.count
        let available = chunk.distance(from: cursor, to: chunk.endIndex)
        let toCopy = min(payloadNeeded, available)
        let nextCursor = chunk.index(cursor, offsetBy: toCopy)
        buffer.append(chunk[cursor..<nextCursor])
        cursor = nextCursor

        guard buffer.count == frameTotal else {
          break
        }

        let payloadStart = buffer.index(buffer.startIndex, offsetBy: AgentIPCFrame.headerLength)
        let payload = Data(buffer[payloadStart..<buffer.endIndex])
        buffer.removeAll(keepingCapacity: false)
        activePayloadLength = nil

        do {
          try AgentIPCFrame.validatePayload(payload, maxNestingDepth: maxNestingDepth)
        } catch {
          poison()
          throw error
        }
        frames.append(payload)
      }
    }

    return frames
  }

  private mutating func poison() {
    buffer.removeAll(keepingCapacity: false)
    activePayloadLength = nil
    isPoisoned = true
  }

  private func readHeaderLength() -> Int {
    let base = buffer.startIndex
    let value =
      (UInt32(buffer[base]) << 24)
      | (UInt32(buffer[base + 1]) << 16)
      | (UInt32(buffer[base + 2]) << 8)
      | UInt32(buffer[base + 3])
    return Int(value)
  }
}
