// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  /// What an agent gets when it reads a page: everything it can click or fill in, one line each,
  /// and below that the text.
  struct AgentSnapshot: Equatable, Sendable {
    static let maxElements = 1_000

    /// Without the parts in which addresses carry secrets.
    let address: String
    let origin: String?
    let generation: Int
    let elementCount: Int
    let withheldCount: Int
    /// Frames of other sites that were not read.
    let skippedFrames: Int
    /// The sites the text comes from besides the page itself, for the rules about what an agent
    /// has read.
    let sites: Set<String>
    let hasUnknownSite: Bool
    let isCut: Bool
    /// It comes from the page, so it has to be marked as such wherever it goes.
    let text: String
  }

  extension AgentPage {
    /// Remembers in `references` what it offers. `title` is the one of the tab.
    func snapshot(
      _ references: inout AgentPageReferences, title: String, withOtherSites: Bool = false,
      maxBytes: Int = .max
    ) -> AgentSnapshot {
      let offered = elements(withOtherSites: withOtherSites)
      let elements = Array(offered.prefix(AgentSnapshot.maxElements))
      references.remember(elements)

      let header =
        [sendable(tree.title ?? title, maxBytes: 256)]
        + elements.enumerated().map { line(for: $1, AgentPageReferences.name(of: $0)) }
        + (offered.count > elements.count ? ["(More elements are not listed.)"] : []) + ["---"]
      let top = header.joined(separator: "\n") + "\n"
      let text = text(
        withOtherSites: withOtherSites, maxBytes: max(0, maxBytes - top.utf8.count))
      return AgentSnapshot(
        address: AgentURLPolicy.redactedHrefForSnapshot(tree.address), origin: tree.origin,
        generation: references.generation, elementCount: elements.count,
        withheldCount: text.withheldCount,
        skippedFrames: tree.foreignFrames.count {
          !(withOtherSites && $0.place == .otherSite
            && tree.nodes[$0.elementIndex].contentIndex != nil)
        },
        sites: text.sites.union(elements.compactMap(\.origin)).subtracting([tree.origin ?? ""]),
        hasUnknownSite: text.hasUnknownSite || elements.contains { $0.origin == nil },
        isCut: text.isCut || top.utf8.count > maxBytes || offered.count > elements.count,
        text: AgentStringSanitizer.truncateUTF8(
          top + text.lines.joined(separator: "\n"), maxBytes: maxBytes))
    }

    private func line(for element: AgentPageElement, _ reference: String) -> String {
      let name = sendable(element.facts.accessibleName ?? "", maxBytes: 160)
      let parts = [reference, "[\(element.role)]", name]
      let isRepeated = name == AgentPageText.withheld
      return (parts + (element.isSecret && !isRepeated ? [AgentPageText.withheld] : []))
        .filter { !$0.isEmpty }.joined(separator: " ")
    }
  }
#endif
