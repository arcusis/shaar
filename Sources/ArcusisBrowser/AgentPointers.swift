// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import Observation
  import ShaarAgentProtocol

  /// Where agents work on the pages. Shaar draws it over the page, so the page and the pictures that
  /// agents take know nothing of it.
  @MainActor
  @Observable
  final class AgentPointers {
    static let shared = AgentPointers()
    private static let setting = "AIPointerIsHidden"

    struct Pointer: Identifiable, Equatable {
      /// The name of the agent. Each has one pointer in a tab.
      let id: String
      /// The same in every tab, so that one knows the agent by it.
      let shade: Int
      /// In points of the page, from its top left corner.
      var point: CGPoint
      var clicks = 0
    }

    private(set) var pointers: [UUID: [Pointer]] = [:]
    /// The visible part of the page, in its own points. They are larger on a page that is zoomed in.
    private(set) var pages: [UUID: CGSize] = [:]

    /// The switch in Settings.
    var isOn: Bool {
      didSet {
        defaults.set(!isOn, forKey: Self.setting)
        if !isOn { (pointers, pages) = ([:], [:]) }
      }
    }

    @ObservationIgnored private let defaults: UserDefaults
    /// All agents since the start, in the order in which they came.
    @ObservationIgnored private var agents: [String] = []

    init(defaults: UserDefaults = .standard) {
      self.defaults = defaults
      isOn = !defaults.bool(forKey: Self.setting)
    }

    func measure(_ tab: UUID, _ page: CGSize) {
      if pages[tab] != page { pages[tab] = page }
    }

    /// Nothing for a tab that the user took back meanwhile. It has no measured page any more.
    func move(_ agent: String, in tab: UUID, to point: CGPoint, isClick: Bool) {
      guard pages[tab] != nil else { return }
      var all = pointers[tab] ?? []
      let index = all.firstIndex { $0.id == agent } ?? all.endIndex
      if index == all.endIndex {
        all.append(Pointer(id: agent, shade: shade(of: agent), point: point))
      }
      all[index].point = point
      if isClick { all[index].clicks += 1 }
      pointers[tab] = all
    }

    private func shade(of agent: String) -> Int {
      if let known = agents.firstIndex(of: agent) { return known }
      agents.append(agent)
      return agents.count - 1
    }

    /// Called when the sign of the tab goes away.
    func forget(_ tab: UUID) {
      if pointers[tab] != nil { pointers[tab] = nil }
      if pages[tab] != nil { pages[tab] = nil }
    }
  }

  /// Shows the user what one command does. The command never waits for it.
  @MainActor
  struct AgentPointer {
    let pointers: AgentPointers
    let tab: UUID
    let agent: String

    /// Takes how large the page is now. The user may have zoomed or changed the window.
    func measure(_ facts: JSONValue) {
      let page = CGSize(
        width: facts["width"]?.doubleValue ?? 0, height: facts["height"]?.doubleValue ?? 0)
      if page.width > 0, page.height > 0 { pointers.measure(tab, page) }
    }

    func move(to point: CGPoint, isClick: Bool = false) {
      pointers.move(agent, in: tab, to: point, isClick: isClick)
    }

    func moveToMiddle() {
      guard let page = pointers.pages[tab] else { return }
      move(to: CGPoint(x: page.width / 2, y: page.height / 2))
    }

    /// For what an agent does without the mouse.
    func move(onto element: Int, of page: AgentPageInput) {
      Task {
        guard let point = try? await page.middle(of: element) else { return }
        move(to: point)
      }
    }
  }
#endif
