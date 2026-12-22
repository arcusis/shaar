// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol
import Testing

@Suite("AgentIPCFrame and AgentFrameReader")
struct AgentIPCFrameTests {
  @Test func encodeWritesBigEndianLengthHeaderAndPayload() throws {
    let payload = Data(#"{"ok":true}"#.utf8)
    let frame = try AgentIPCFrame.encode(payload)
    #expect(frame.count == 4 + payload.count)
    #expect(Array(frame.prefix(4)) == [0x00, 0x00, 0x00, UInt8(payload.count)])
    #expect(Data(frame.dropFirst(4)) == payload)
  }

  @Test func encodeRejectsEmptyOversizedAndDeepPayloads() {
    #expect(throws: AgentIPCFrameError.emptyPayload) {
      _ = try AgentIPCFrame.encode(Data())
    }

    let exactPayload = Data(("{" + String(repeating: " ", count: 62) + "}").utf8)
    #expect(exactPayload.count == 64)
    #expect(throws: Never.self) {
      _ = try AgentIPCFrame.encode(exactPayload, maxBytes: 64)
    }

    // Whitespace-only payloads MUST be rejected as malformed JSON.
    let whitespaceOnly = Data(repeating: UInt8(ascii: " "), count: 16)
    do {
      _ = try AgentIPCFrame.encode(whitespaceOnly, maxBytes: 64)
      Issue.record("Expected malformedJSON rejection for whitespace-only payload")
    } catch AgentIPCFrameError.malformedJSON {
      // Expected
    } catch {
      Issue.record("Expected malformedJSON for whitespace-only payload, got \(error)")
    }

    let oversizedPayload = Data(repeating: UInt8(ascii: " "), count: 65)
    #expect(throws: AgentIPCFrameError.frameTooLarge(actual: 65, max: 64)) {
      _ = try AgentIPCFrame.encode(oversizedPayload, maxBytes: 64)
    }

    let deepBomb = Data(
      (String(repeating: "[", count: 40) + String(repeating: "]", count: 40)).utf8)
    #expect(throws: AgentIPCFrameError.nestingTooDeep(maxDepth: 32)) {
      _ = try AgentIPCFrame.encode(deepBomb)
    }
  }

  @Test func readerHandlesByteByByteIncrementalChunksAndMultipleFrames() throws {
    let request1 = AgentRPCRequest(id: .int(1), method: .status)
    let request2 = AgentRPCRequest(id: .string("two"), method: .profiles)
    let wire1 = try AgentIPCFrame.encodeJSON(request1)
    let wire2 = try AgentIPCFrame.encodeJSON(request2)

    // Feed wire1 one byte at a time.
    var reader = AgentFrameReader(maxFrameBytes: 4096)
    var collected: [Data] = []
    for index in wire1.indices {
      let frames = try reader.append(Data([wire1[index]]))
      collected.append(contentsOf: frames)
      if index < wire1.index(before: wire1.endIndex) {
        #expect(collected.isEmpty)
      }
    }
    #expect(collected.count == 1)
    #expect(reader.bufferedByteCount == 0)
    let decoded1 = try AgentIPCFrame.decodeJSON(AgentRPCRequest.self, from: collected[0])
    #expect(decoded1 == request1)

    // Feed two frames plus a 2-byte truncated header for a third frame in one chunk.
    let combined = wire1 + wire2 + Data(wire1.prefix(2))
    let batch = try reader.append(combined)
    #expect(batch.count == 2)
    #expect(reader.bufferedByteCount == 2)
    #expect(try AgentIPCFrame.decodeJSON(AgentRPCRequest.self, from: batch[0]) == request1)
    #expect(try AgentIPCFrame.decodeJSON(AgentRPCRequest.self, from: batch[1]) == request2)

    // Complete the third frame.
    let remainder = try reader.append(Data(wire1.dropFirst(2)))
    #expect(remainder.count == 1)
    #expect(reader.bufferedByteCount == 0)
    #expect(try AgentIPCFrame.decodeJSON(AgentRPCRequest.self, from: remainder[0]) == request1)
  }

  @Test func readerSaysHowManyBytesTheActiveFrameStillNeeds() throws {
    let frame = try AgentIPCFrame.encode(Data(#"{"a":1}"#.utf8))
    var reader = AgentFrameReader()
    #expect(reader.missingByteCount == 4)
    _ = try reader.append(frame.prefix(3))
    #expect(reader.missingByteCount == 1)
    _ = try reader.append(frame.dropFirst(3).prefix(3))
    #expect(reader.missingByteCount == 5)
    #expect(try reader.append(frame.dropFirst(6)).count == 1)
    #expect(reader.missingByteCount == 4)
  }

  @Test func readerRejectsZeroLengthHeader() {
    var reader = AgentFrameReader(maxFrameBytes: 1024)
    #expect(throws: AgentIPCFrameError.emptyPayload) {
      _ = try reader.append(Data([0x00, 0x00, 0x00, 0x00]))
    }
    #expect(reader.bufferedByteCount == 0)
  }

  @Test func readerRejectsHugeDeclaredLengthWithoutPreAllocation() throws {
    var reader = AgentFrameReader(maxFrameBytes: 16_384)
    // Split 0xFFFFFFFF header across two chunks so it tests incremental header inspection too.
    let first = try reader.append(Data([0xFF, 0xFF]))
    #expect(first.isEmpty)
    #expect(
      throws: AgentIPCFrameError.frameTooLarge(
        actual: Int(UInt32.max), max: 16_384)
    ) {
      _ = try reader.append(Data([0xFF, 0xFF]))
    }
    #expect(reader.bufferedByteCount == 0)
  }

  @Test func readerEnforcesExactMaxBytesBoundaryUntilReset() throws {
    let limit = 32
    var reader = AgentFrameReader(maxFrameBytes: limit)

    // Payload of exact limit succeeds.
    let exactBody = #"{"a":""# + String(repeating: "x", count: limit - 8) + #""}"#
    #expect(exactBody.utf8.count == limit)
    let exactFrame = try AgentIPCFrame.encode(Data(exactBody.utf8), maxBytes: limit)
    let frames = try reader.append(exactFrame)
    #expect(frames == [Data(exactBody.utf8)])

    // Payload of limit + 1 fails and latches poisoned state.
    let largerBody = #"{"a":""# + String(repeating: "x", count: limit - 7) + #""}"#
    #expect(largerBody.utf8.count == limit + 1)
    let largerFrame = try AgentIPCFrame.encode(Data(largerBody.utf8), maxBytes: limit + 1)
    #expect(throws: AgentIPCFrameError.frameTooLarge(actual: limit + 1, max: limit)) {
      _ = try reader.append(largerFrame)
    }
    #expect(reader.isPoisoned)

    // Subsequent appends on a poisoned reader fail closed until reset().
    #expect(throws: AgentIPCFrameError.readerPoisoned) {
      _ = try reader.append(exactFrame)
    }

    reader.reset()
    #expect(!reader.isPoisoned)
    #expect(try reader.append(exactFrame) == [Data(exactBody.utf8)])
  }

  @Test func readerBoundsBufferAcrossOversizedChunkFollowingPartialFrame() throws {
    let limit = 64
    var reader = AgentFrameReader(maxFrameBytes: limit)
    let validBody = Data(#"{"ok":true}"#.utf8)
    let validFrame = try AgentIPCFrame.encode(validBody, maxBytes: limit)

    // Deliver 4-byte header of frame 1 so bufferedByteCount == 4.
    #expect(try reader.append(Data(validFrame.prefix(4))).isEmpty)
    #expect(reader.bufferedByteCount == 4)

    // Follow with remaining bytes of frame 1 + an invalid 0xFFFFFFFF header + 1 MB trailing junk.
    var hugeChunk = Data(validFrame.dropFirst(4))
    hugeChunk.append(contentsOf: [0xFF, 0xFF, 0xFF, 0xFF])
    hugeChunk.append(Data(repeating: 0x41, count: 1024 * 1024))

    #expect(throws: AgentIPCFrameError.frameTooLarge(actual: Int(UInt32.max), max: limit)) {
      _ = try reader.append(hugeChunk)
    }
    #expect(reader.isPoisoned)
    #expect(reader.bufferedByteCount == 0)
  }

  @Test func readerRejectsDepthBombPayload() {
    let bomb = Data((String(repeating: "[", count: 500) + String(repeating: "]", count: 500)).utf8)
    var length = UInt32(bomb.count).bigEndian
    var rawFrame = Data()
    withUnsafeBytes(of: &length) { rawFrame.append(contentsOf: $0) }
    rawFrame.append(bomb)

    var reader = AgentFrameReader(maxFrameBytes: 4096, maxNestingDepth: 32)
    #expect(throws: AgentIPCFrameError.nestingTooDeep(maxDepth: 32)) {
      _ = try reader.append(rawFrame)
    }
    #expect(reader.isPoisoned)
    #expect(reader.bufferedByteCount == 0)
    #expect(throws: AgentIPCFrameError.readerPoisoned) {
      _ = try reader.append(Data([0x00, 0x00, 0x00, 0x02, 0x7B, 0x7D]))
    }
  }

  @Test func frameEncodeDecodeAndReaderRejectDuplicateObjectKeysAsMalformedJSON() {
    let duplicateTop = Data(#"{"a":1,"a":2}"#.utf8)
    let duplicateNested = Data(
      #"{"schemaVersion":1,"id":1,"method":"click","params":{"ref":"e1","ref":"e2"}}"#.utf8)

    #expect(throws: AgentIPCFrameError.malformedJSON("Duplicate JSON object key 'a'.")) {
      _ = try AgentIPCFrame.encode(duplicateTop)
    }
    #expect(throws: AgentIPCFrameError.malformedJSON("Duplicate JSON object key 'ref'.")) {
      _ = try AgentIPCFrame.decodeJSON(AgentRPCRequest.self, from: duplicateNested)
    }

    var length = UInt32(duplicateTop.count).bigEndian
    var rawFrame = Data()
    withUnsafeBytes(of: &length) { rawFrame.append(contentsOf: $0) }
    rawFrame.append(duplicateTop)

    var reader = AgentFrameReader(maxFrameBytes: 4096, maxNestingDepth: 32)
    #expect(throws: AgentIPCFrameError.malformedJSON("Duplicate JSON object key 'a'.")) {
      _ = try reader.append(rawFrame)
    }
    #expect(reader.isPoisoned)

    // Trailing garbage, non-JSON, trailing comma, and missing-comma duplicate keys are rejected.
    let malformedPayloads: [String] = [
      "   \t\r\n  ",
      "not-json",
      "{}{}",
      "{}foo",
      #"{"a":1,}"#,
      "[1,2,]",
      #"{"a":1 "a":2}"#,
    ]
    for raw in malformedPayloads {
      let data = Data(raw.utf8)
      do {
        _ = try AgentIPCFrame.encode(data)
        Issue.record("Expected malformedJSON encode rejection for '\(raw)'")
      } catch AgentIPCFrameError.malformedJSON {
        // Expected
      } catch {
        Issue.record("Expected malformedJSON encode error for '\(raw)', got \(error)")
      }
      var rawHeader = UInt32(data.count).bigEndian
      var frame = Data()
      withUnsafeBytes(of: &rawHeader) { frame.append(contentsOf: $0) }
      frame.append(data)
      var frameReader = AgentFrameReader(maxFrameBytes: 4096, maxNestingDepth: 32)
      do {
        _ = try frameReader.append(frame)
        Issue.record("Expected malformedJSON reader rejection for '\(raw)'")
      } catch AgentIPCFrameError.malformedJSON {
        // Expected
      } catch {
        Issue.record("Expected malformedJSON reader error for '\(raw)', got \(error)")
      }
      #expect(frameReader.isPoisoned)
    }
  }
}
