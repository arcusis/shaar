// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  /// What an agent may read of a page.
  struct AgentPageText: Equatable, Sendable {
    static let withheld = "[withheld]"
    /// Stands in front of every line of the page, so that none can look like one of Shaar.
    static let sign = "| "

    fileprivate(set) var lines: [String] = []
    /// The lines that Shaar put in place of a secret.
    fileprivate var withheldLines: Set<Int> = []
    /// How many parts were left out because they hold a secret.
    fileprivate(set) var withheldCount = 0
    /// Whether the text was longer than wanted.
    fileprivate(set) var isCut = false
    /// The sites of frames that the text comes from, besides the page itself.
    fileprivate(set) var sites: Set<String> = []
    /// Whether a part comes from a frame that names no site.
    fileprivate(set) var hasUnknownSite = false

    /// The lines as an agent gets them.
    var signedLines: [String] {
      lines.enumerated().map { withheldLines.contains($0) ? $1 : Self.sign + $1 }
    }
  }

  extension AgentPage {
    /// What the page shows, one line for every paragraph, cell or other block.
    func text(withOtherSites: Bool = false, maxBytes: Int = .max) -> AgentPageText {
      var result = AgentPageText()
      let blocks = blocks(
        of: tree.nodes.filter {
          (isShown[$0.index] || $0.tag == "br")
            && ($0.place == .page || $0.place == .otherSite && withOtherSites)
        })
      for part in blocks.joined() { note(tree.nodes[part.index], in: &result) }
      let secretFields = blocks.indices.filter { blocks[$0].contains { isSecret[$0.index] } }
      result.withheldLines = secretBlocks(blocks).union(secretFields)
      result.withheldCount = result.withheldLines.count
      result.lines = blocks.enumerated().map {
        result.withheldLines.contains($0) ? AgentPageText.withheld : Self.line($1)
      }
      var size = 0
      let end = result.lines.firstIndex { line in
        size += AgentPageText.sign.utf8.count + line.utf8.count + 1
        return size > maxBytes
      }
      if let end {
        result.isCut = true
        result.lines.removeSubrange(end...)
      }
      return result
    }

    /// A name or a title as an agent may see it. A cut comes last, so that it cannot hide the half
    /// of a secret from the check. The marks around it are those of Shaar: a page can write none
    /// inside of them.
    func quoted(_ text: String, maxBytes: Int = 512) -> String {
      let text = Self.clean(text)
      guard !isSecretText(text) else { return AgentPageText.withheld }
      guard !text.isEmpty else { return "" }
      let short = AgentStringSanitizer.truncateUTF8(text, maxBytes: maxBytes)
      return "\"\(short.replacing("\"", with: "'"))\""
    }

    // MARK: - Lines

    private static let tagsWithinALine: Set<String> = [
      "a", "abbr", "b", "bdi", "bdo", "big", "cite", "code", "data", "del", "dfn", "em", "font",
      "i", "ins", "kbd", "label", "mark", "q", "s", "samp", "slot", "small", "span", "strong",
      "sub", "sup", "time", "tt", "u", "var", "wbr",
    ]

    /// A piece of text and the node it comes from.
    private typealias Part = (index: Int, text: String)

    private static func line(_ parts: [Part]) -> String {
      parts.map(\.text).joined(separator: " ")
    }

    private func blocks(of nodes: some Sequence<Node>) -> [[Part]] {
      var blocks: [[Part]] = []
      var lastBlock: Int?
      for node in nodes {
        if node.isElement {
          let isOutermost = isSecret[node.index] && !isSecret[node.parentIndex ?? node.index]
          if isOutermost { blocks.append([(node.index, AgentPageText.withheld)]) }
          if isOutermost || node.tag == "br" { lastBlock = nil }
        } else if let written = writtenText(node), !isSecret[node.index] {
          let text = Self.clean(written)
          guard !text.isEmpty else { continue }
          let block = surroundings(of: node).first { !Self.tagsWithinALine.contains($0.tag) }?.index
          if block != lastBlock { blocks.append([]) }
          lastBlock = block
          blocks[blocks.count - 1].append((node.index, text))
        }
      }
      return blocks
    }

    private func note(_ node: Node, in result: inout AgentPageText) {
      guard node.place == .otherSite else { return }
      if let site = node.origin { result.sites.insert(site) } else { result.hasUnknownSite = true }
    }

    // MARK: - Secrets in a text

    /// The texts of the page itself that hold a secret, also where only the eyes can find it. What
    /// is hidden can stand between the parts of a number, so the shown texts are checked alone too.
    var secretTexts: Set<Int> {
      let nodes = tree.nodes.filter { node in
        node.place == .page && !node.isInUserAgentShadow
          && (isShown[node.index] || !tree.isCode(node))
      }
      let shown = nodes.filter { isShown[$0.index] || $0.tag == "br" }
      return [nodes, shown].reduce(into: []) { result, nodes in
        let blocks = blocks(of: nodes)
        for index in secretBlocks(blocks) { result.formUnion(blocks[index].map(\.index)) }
      }
    }

    func isSecretText(_ text: String) -> Bool {
      AgentSensitiveActionClassifier.assessPayload(text).isSensitive
        || secretValues.contains { text.contains($0) }
    }

    /// Which of the blocks hold a secret, alone or together with the ones after them. A style sheet
    /// can number the parts of a secret, so they are checked once more without what it writes.
    private func secretBlocks(_ blocks: [[Part]]) -> Set<Int> {
      let isWritten = { (part: Part) in tree.nodes[part.index].kind != .styleSheetPart }
      let written = blocks.map { $0.filter(isWritten) }
      let rest = blocks.indices.filter { !written[$0].isEmpty }
      let secrets = secretsAmong(blocks)
      guard zip(blocks, written).contains(where: { $0.count != $1.count }) else { return secrets }
      return secrets.union(secretsAmong(rest.map { written[$0] }).map { rest[$0] })
    }

    private func secretsAmong(_ blocks: [[Part]]) -> Set<Int> {
      let lines = blocks.map(Self.line)
      var secrets = Set(
        blocks.indices.filter { index in
          // A page can color every few letters of a key, so that they arrive in parts.
          let parts = blocks[index].map(\.text)
          return isSecretText(lines[index]) || (parts.count > 1 && isSecretText(parts.joined()))
        })
      for range in privateKeys(in: lines) + numbersInParts(lines) { secrets.formUnion(range) }
      return secrets
    }

    /// Private keys with one line of the page for each line of the key.
    private func privateKeys(in lines: [String]) -> [Range<Int>] {
      var ranges: [Range<Int>] = []
      var start: Int?
      for (index, line) in lines.enumerated() {
        if line.contains("PRIVATE KEY") && line.contains("-----BEGIN") { start = index }
        guard let first = start else { continue }
        let isEnd = line.contains("-----END")
        // A key without an end is an example, or the page goes on after it.
        if isEnd || index - first >= Self.maxLinesOfAKey {
          ranges.append(first..<index + 1)
          start = nil
        }
      }
      if let start { ranges.append(start..<lines.count) }
      return ranges
    }

    private static let maxLinesOfAKey = 120

    /// The number of a card with every group in a cell of its own, or every digit.
    private func numbersInParts(_ lines: [String]) -> [Range<Int>] {
      let isGroup = lines.map { line in
        (1...8).contains(line.count) && line.allSatisfy(\.isNumber)
      }
      return lines.indices.compactMap { start in
        guard isGroup[start] else { return nil }
        func holdsANumber(_ range: ClosedRange<Int>) -> Bool {
          isSecretText(lines[range].joined(separator: " "))
        }
        func isDigit(_ index: Int) -> Bool { isGroup[index] && lines[index].count == 1 }
        let groups = (start + 1..<min(start + 5, lines.count)).prefix { isGroup[$0] }
        let digits = (start..<min(start + 19, lines.count)).prefix(while: isDigit).dropFirst()
        let ends = Array(groups) + digits
        guard let end = ends.first(where: { holdsANumber(start...$0) }) else { return nil }
        // A cell before the number is no part of it.
        return holdsANumber(start + 1...end) ? nil : start..<end + 1
      }
    }
  }
#endif
