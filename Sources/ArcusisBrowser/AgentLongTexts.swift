// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  /// Gives long texts to agents in parts, and keeps the last ones so that the rest can be read.
  @MainActor
  final class AgentLongTexts {
    private struct Kept {
      let id: String
      let text: String
      let length: Int
    }

    private let partLength: Int
    private let maximumCount: Int
    private let maximumLength: Int
    private var kept: [Kept] = []
    private var lastID = 0

    init(partLength: Int = 20_000, maximumCount: Int = 20, maximumLength: Int = 20_000_000) {
      self.partLength = partLength
      self.maximumCount = maximumCount
      self.maximumLength = maximumLength
    }

    /// Preserve the ordinary contiguous "more" stream for texts and edit scripts.
    /// For outlines, resume after the preview's head so no omitted content is lost.
    func shorten(_ output: AgentSnapshotDiff.Output) -> JSONValue {
      let part = shorten(output.text)
      guard !output.isDiff, var result = part.objectValue, let id = part["more"]?["id"] else {
        return part
      }
      let preview = Self.preview(output.text, limit: partLength, bytes: false)
      result["text"] = .string(preview.text)
      result["more"] = ["id": id, "from": .int(Int64(preview.from))]
      return .object(result)
    }

    /// A UTF-8 byte per token is a conservative ceiling for byte-based tokenizers.
    /// Keep the last action whole if it needs slightly more than a fifth of the space.
    nonisolated static func preview(_ text: String, limit: Int, bytes: Bool)
      -> (text: String, from: Int)
    {
      let scalars = text.unicodeScalars
      func cost(_ scalar: Unicode.Scalar) -> Int { bytes ? scalar.utf8.count : 1 }
      let marker = "\n…\n"
      let room = limit - (bytes ? marker.utf8.count : 3)
      guard room > 0 else { return (limit >= (bytes ? 3 : 1) ? "…" : "", 0) }
      let last = scalars.reversed().prefix(room / 2 + 1).prefix { $0 != "\n" }
      let lastCost = last.reduce(0) { $0 + cost($1) }
      let tail = max(room / 5, lastCost <= room / 2 ? lastCost : 0)
      var start = scalars.endIndex
      var spent = 0
      while start > scalars.startIndex, spent < tail {
        let index = scalars.index(before: start)
        let next = spent + cost(scalars[index])
        if next > tail { break }
        start = index
        spent = next
      }
      var end = scalars.startIndex
      while end < start {
        spent += cost(scalars[end])
        if spent > room { break }
        scalars.formIndex(after: &end)
      }
      let head = String(scalars[..<end])
      return (head + marker + String(scalars[start...]), head.unicodeScalars.count)
    }

    /// The first part, with an id for the others. Short texts come back as they are.
    func shorten(_ text: String) -> JSONValue {
      let length = text.unicodeScalars.count
      guard length > partLength else { return .string(text) }
      lastID += 1
      let whole = Kept(id: "t\(lastID)", text: text, length: length)
      kept.append(whole)
      forgetOldest()
      return part(of: whole, from: 0)
    }

    func forgetAll() { kept = [] }

    /// Answers the command `more`.
    func answer(_ request: AgentRequest) throws -> JSONValue {
      guard let whole = kept.first(where: { $0.id == request.text("id") }) else {
        throw AgentError(
          .invalidArgument, "This text is not kept any more. Ask for it again from the start.")
      }
      return part(of: whole, from: request.number("from") ?? 0)
    }

    private func part(of whole: Kept, from start: Int) -> JSONValue {
      let from = min(max(0, start), whole.length)
      let to = min(from + partLength, whole.length)
      let scalars = whole.text.unicodeScalars
      let begin = scalars.index(scalars.startIndex, offsetBy: from)
      let end = scalars.index(begin, offsetBy: to - from)
      var answer: [String: JSONValue] = [
        "text": .string(String(scalars[begin..<end])), "length": .int(Int64(whole.length)),
      ]
      if to < whole.length {
        answer["isCut"] = true
        answer["more"] = ["id": .string(whole.id), "from": .int(Int64(to))]
      }
      return .object(answer)
    }

    /// The newest one always stays.
    private func forgetOldest() {
      while kept.count > 1,
        kept.count > maximumCount || kept.reduce(0, { $0 + $1.length }) > maximumLength
      {
        kept.removeFirst()
      }
    }
  }
#endif
