// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Receives complete SSE events (including multiline data), NDJSON records or socket messages.
/// Providers do not guarantee one token per delta. Prefer cumulative output usage when available.
struct AITokenStreamParser {
  enum Provider: String {
    case openAI = "OpenAI"
    case anthropic = "Anthropic"
    case gemini = "Gemini"
  }
  private(set) var provider: Provider?
  private(set) var preview = ""
  private(set) var ttftMs: Double?
  private(set) var elapsedMs = 0.0
  private(set) var chunkCount = 0
  private(set) var outputTokens: Int?
  private(set) var previewTruncated = false
  private var textChunks = 0
  static let previewLimit = 256 * 1024

  var tokensPerSecond: Double? {
    guard let ttftMs, elapsedMs > ttftMs else { return nil }
    // The first delta has arrived at TTFT. Count only subsequent tokens over this interval.
    return Double(max(0, (outputTokens ?? textChunks) - 1)) * 1000 / (elapsedMs - ttftMs)
  }

  mutating func ingest(_ frame: String, elapsedMs: Double) {
    guard elapsedMs.isFinite, elapsedMs >= 0 else { return }
    self.elapsedMs = max(self.elapsedMs, elapsedMs)
    let lines = frame.split(whereSeparator: \.isNewline)
    let data = lines.filter { $0.hasPrefix("data:") }.map { $0.dropFirst(5) }
    let payload = data.isEmpty ? frame : data.joined(separator: "\n")
    guard let json = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any]
    else { return }
    typealias Object = [String: Any]
    let delta = json["delta"] as? Object
    let usage = json["usage"] as? Object
    let text: String?
    let tokens: Int?
    if let choices = json["choices"] as? [Object] {
      provider = .openAI
      text =
        (choices.first?["delta"] as? Object)?["content"] as? String
        ?? choices.first?["text"] as? String
      tokens = usage?["completion_tokens"] as? Int
    } else if let type = json["type"] as? String, type.hasPrefix("response.") {
      provider = .openAI
      text = type == "response.output_text.delta" ? json["delta"] as? String : nil
      tokens = ((json["response"] as? Object)?["usage"] as? Object)?["output_tokens"] as? Int
    } else if let type = json["type"] as? String,
      type.hasPrefix("content_block_") || type.hasPrefix("message_")
    {
      provider = .anthropic
      text = delta?["text"] as? String ?? (json["content_block"] as? Object)?["text"] as? String
      tokens = usage?["output_tokens"] as? Int
    } else if json["candidates"] != nil || json["usageMetadata"] != nil {
      provider = .gemini
      let candidate = (json["candidates"] as? [Object])?.first
      let parts = (candidate?["content"] as? Object)?["parts"] as? [Object]
      text = parts?.filter { $0["thought"] as? Bool != true }.compactMap { $0["text"] as? String }
        .joined()
      tokens = (json["usageMetadata"] as? Object)?["candidatesTokenCount"] as? Int
    } else {
      return
    }
    chunkCount += 1
    if let tokens, tokens > 0 { outputTokens = tokens }
    guard let text, !text.isEmpty else { return }
    if ttftMs == nil { ttftMs = self.elapsedMs }
    textChunks += 1
    guard !previewTruncated else { return }
    let room = Self.previewLimit - preview.utf8.count
    if text.utf8.count <= room {
      preview += text
    } else {
      var bytes = text.utf8.prefix(room)
      while String(bytes: bytes, encoding: .utf8) == nil { bytes = bytes.dropLast() }
      preview += String(decoding: bytes, as: UTF8.self)
      previewTruncated = true
    }
  }
}
