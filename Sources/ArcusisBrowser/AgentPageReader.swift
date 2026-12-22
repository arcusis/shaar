// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  /// The fields of one tab that hid their content at some time. "Show password" makes such a field
  /// an ordinary one. A user or an agent can come back to a page, so nothing is forgotten as long
  /// as the tab is open.
  @MainActor
  final class AgentPasswordFields {
    /// The engine can give the same numbers again on another page.
    private struct Page: Hashable {
      let number: Int?
      let origin: String?
    }

    private var fields: [Page: Set<Int>] = [:]

    /// Adds the ones that are there now, and gives the numbers of all of them.
    func remember(_ tree: AgentPageTree) -> Set<Int> {
      let page = Page(number: tree.rootDocumentId, origin: tree.origin)
      let now = tree.nodes.filter { $0.inputType == "password" }.compactMap(\.backendNodeId)
      if !now.isEmpty { fields[page, default: []].formUnion(now) }
      return fields[page] ?? []
    }
  }

  /// Reads the page of a tab from the engine.
  @MainActor
  struct AgentPageReader {
    /// The most the engine allows.
    private static let depth = 64

    let engine: any AgentEngine
    let target: AgentEngineTarget
    let passwordFields: AgentPasswordFields

    func read(withOtherSites: Bool = false) async throws -> AgentPage {
      _ = try await engine.call(.enablePageTree, in: target)
      _ = try await engine.call(.enableAccessibilityTree, in: target)
      let tree = try await pageTree(depth: Self.depth)
      guard case .allow = AgentURLPolicy.validateTabURL(tree.address) else {
        throw AgentControlError(.restrictedURLRefused, "Agents cannot read this page.")
      }
      let formerPasswordFields = passwordFields.remember(tree)
      let accessibility = try await accessibility(of: tree, withOtherSites: withOtherSites)
      let after = try await pageTree(depth: 1)
      guard let id = tree.rootDocumentId, after.rootDocumentId == id, after.origin == tree.origin
      else {
        throw AgentControlError(.staleRef, "The page changed while Shaar read it. Try again.")
      }
      return AgentPage(
        tree: tree, accessibility: accessibility, formerPasswordFields: formerPasswordFields)
    }

    private func pageTree(depth: Int) async throws -> AgentPageTree {
      let reply = try await engine.call(.pageTree, ["depth": depth, "pierce": true], in: target)
      guard let tree = AgentPageTree(reply: reply) else {
        throw AgentControlError(.engineError, "The page cannot be read.")
      }
      return tree
    }

    /// The engine answers for one frame at a time. A frame that is gone by now counts as empty.
    private func accessibility(
      of tree: AgentPageTree, withOtherSites: Bool
    ) async throws -> [Int: AgentAccessibilityTree] {
      var result: [Int: AgentAccessibilityTree] = [:]
      for (index, document) in tree.documents.sorted(by: { $0.key < $1.key }) {
        let place = tree.nodes[index].place
        guard place == .page || place == .otherSite && withOtherSites else { continue }
        var params: [String: Any] = ["depth": Self.depth]
        if index != 0 {
          guard let frame = document.frameId else { continue }
          params["frameId"] = frame
        }
        do {
          let reply = try await engine.call(.accessibilityTree, params, in: target)
          result[index] = AgentAccessibilityTree(reply: reply)
        } catch  where index != 0 && AgentEngineFailure(error) == .chromiumError {
          continue
        }
      }
      return result
    }
  }
#endif
