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
    /// The number of the snapshot in its tab, which counts for the names of the elements.
    var generation = 0
    let elementCount: Int
    let withheldCount: Int
    /// Frames of other sites that were not read.
    let skippedFrames: Int
    /// The sites the text comes from besides the page itself, for the rules about what an agent
    /// has read.
    let sites: Set<String>
    let hasUnknownSite: Bool
    /// Whether something is missing, because it was too much or could not be read.
    let isCut: Bool
    /// It comes from the page, so it has to be marked as such wherever it goes.
    let text: String
  }

  extension AgentPage {
    /// Together with the elements it names. `title` is the one of the tab.
    func snapshot(
      title: String, withOtherSites: Bool = false, maxBytes: Int = .max
    ) -> (snapshot: AgentSnapshot, elements: [AgentPageElement]) {
      let offered = elements(
        withOtherSites: withOtherSites, atMost: AgentSnapshot.maxElements + 1)
      let elements = Array(offered.prefix(AgentSnapshot.maxElements))
      let isComplete = isComplete(withOtherSites: withOtherSites)
      let notes =
        (offered.count > elements.count ? ["(More elements are not listed.)"] : [])
        + (isComplete ? [] : ["(Parts of this page could not be read.)"])
      let header =
        ["title: " + quoted(tree.title ?? title, maxBytes: 256)]
        + elements.enumerated().map { line(for: $1, AgentPageReferences.name(of: $0)) }
        + notes + ["---"]
      let top = header.joined(separator: "\n") + "\n"
      let text = text(
        withOtherSites: withOtherSites, maxBytes: max(0, maxBytes - top.utf8.count))
      let snapshot = AgentSnapshot(
        address: AgentURLPolicy.redactedHrefForSnapshot(tree.address), origin: tree.origin,
        elementCount: elements.count,
        withheldCount: text.withheldCount,
        skippedFrames: tree.foreignFrames.count {
          !(withOtherSites && $0.place == .otherSite
            && tree.nodes[$0.elementIndex].contentIndex != nil)
        },
        sites: text.sites.union(elements.compactMap(\.origin)).subtracting([tree.origin ?? ""]),
        hasUnknownSite: text.hasUnknownSite || elements.contains { $0.origin == nil },
        isCut: text.isCut || top.utf8.count > maxBytes || !notes.isEmpty,
        text: AgentStringSanitizer.truncateUTF8(
          top + text.signedLines.joined(separator: "\n"), maxBytes: maxBytes))
      return (snapshot, elements)
    }

    /// Whatever a page wrote is in quotation marks. A role can be the tag of an element, which a
    /// page can invent.
    private func line(for element: AgentPageElement, _ reference: String) -> String {
      let role = element.role.filter { $0.isLetter || $0.isNumber || "-_:".contains($0) }
      let name = quoted(element.facts.accessibleName ?? "", maxBytes: 160)
      let shown = quoted(element.shownText ?? "", maxBytes: 160)
      let isRepeated = name == AgentPageText.withheld
      let parts = [
        reference, "[\(role)]", name, shown.isEmpty ? "" : "shows " + shown,
        element.isSecret && !isRepeated ? AgentPageText.withheld : "",
      ]
      return parts.filter { !$0.isEmpty }.joined(separator: " ")
    }
  }
#endif
