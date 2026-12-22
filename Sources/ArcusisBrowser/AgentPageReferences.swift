// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  /// What the words `@e1`, `@e2` and so on stand for in one tab. They count only for the last
  /// snapshot, so that an agent never names an element it has not seen as it is now.
  struct AgentPageReferences: Sendable {
    private static let lifetime = Duration.seconds(15 * 60)

    /// Grows with every snapshot and never starts again.
    private(set) var generation = 0
    private var elements: [AgentPageElement] = []
    private var takenAt = ContinuousClock.now

    static func name(of position: Int) -> String { "@e\(position + 1)" }

    mutating func remember(
      _ elements: [AgentPageElement], at now: ContinuousClock.Instant = .now
    ) {
      generation += 1
      takenAt = now
      self.elements = elements
    }

    func element(
      _ name: String, generation: Int, at now: ContinuousClock.Instant = .now
    ) throws(AgentControlError) -> AgentPageElement {
      guard generation == self.generation, takenAt.duration(to: now) < Self.lifetime,
        let position = elements.indices.first(where: { Self.name(of: $0) == name })
      else {
        throw AgentControlError(
          .staleRef, "This ref is not from the last snapshot. Take a new one.")
      }
      return elements[position]
    }
  }

  extension AgentPage {
    /// The rules and the user have judged the element as it was. So nothing of it may be different
    /// when something is done with it.
    ///
    /// - Parameter isChangingEntry: Whether Shaar is typing into it. Many pages count the letters
    ///   beside a field.
    func confirm(
      _ element: AgentPageElement, isChangingEntry: Bool = false
    ) throws(AgentControlError) {
      guard var now = self.element(element.backendNodeId) else {
        throw AgentControlError(.staleRef, "This element is gone. Take a new snapshot.")
      }
      if isChangingEntry {
        now.entry = element.entry
      } else if let entry = element.entry {
        now.entry = self.entry(entry.backendNodeId, of: element.backendNodeId)
      }
      guard now == element else {
        let isOnlyBesideIt = now.entry != element.entry
        now.entry = element.entry
        throw AgentControlError(
          .targetMutated,
          isOnlyBesideIt && now == element
            ? "The row or dialog around this element has changed. Take a new snapshot."
            : "This element has changed. Take a new snapshot.")
      }
    }
  }
#endif
