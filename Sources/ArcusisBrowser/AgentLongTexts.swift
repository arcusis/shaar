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
