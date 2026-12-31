// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import Foundation
  import ShaarAgentProtocol

  // Goes from page to page in a tab, and answers what a page asks.
  extension AgentTabs {
    func navigate(_ request: AgentRequest) async throws -> JSONValue {
      let url = try request.text("url").map(address)
      return try await navigate(request, in: place(of: request.text("tab")).tab.id, to: url)
    }

    func navigate(_ request: AgentRequest, in tab: UUID, to url: URL?) async throws -> JSONValue {
      try await turn(in: tab, by: request.agent) { [self] tab in
        let place = try await wake(tab, forGoto: request.method == .goto)
        let load = AgentPageLoad(of: tab, in: place.context.engine)
        inUse.recordAgentInput(in: tab)
        try start(request, to: url, in: place)
        try await load.wait(request.patience)
        var described = try describe(self.place(of: tab))
        let notes = inUse.takeNotes(in: tab)
        if !notes.isEmpty, case .object(var facts) = described {
          facts["note"] = .string(notes.joined(separator: " "))
          described = .object(facts)
        }
        return described
      }
    }

    private func start(_ request: AgentRequest, to url: URL?, in place: AgentTabPlace) throws {
      let (tab, engine) = (place.tab.id, place.context.engine)
      let page = engine.pages[tab]
      switch request.method {
      case .back:
        guard engine.tabEngines[tab]?.pageCanGoBack == true else {
          throw Self.nothing("before this one")
        }
        engine.goBack(tab)
      case .forward:
        guard page?.canGoForward == true else { throw Self.nothing("after this one") }
        engine.goForward(tab)
      case .reload:
        let mode: PageReloadMode = request.isSet("hard") ? .bypassingCache : .normal
        guard place.context.store.reloadPage(tab, mode: mode) else { throw Self.notLoading }
      default:
        guard let url else { throw Self.notLoading }
        let started: Bool
        if place.usesWebKit {
          started = engine.navigateFromWebKitForAgent(tab, to: url)
        } else if place.usesNativeFileViewer {
          started = engine.navigateFromNativeFileForAgent(tab, to: url)
        } else {
          started = engine.navigateIsolatedPage(tab, to: url)
        }
        guard started else { throw Self.notLoading }
      }
    }

    private static var notLoading: AgentError {
      AgentError(.pageError, "The page did not begin to load.")
    }

    private static func nothing(_ place: String) -> AgentError {
      AgentError(.pageError, "This tab has no page \(place).")
    }

    /// Reads an address as a person writes it. A server on this Mac seldom has a certificate.
    func address(_ text: String) throws -> URL {
      if text == "about:blank", let url = URL(string: text) { return url }
      let host = text.lowercased().prefix { !":/?#".contains($0) }
      let isOfThisMac = host == "localhost" || host == "127.0.0.1" || text.hasPrefix("[::1]")
      let isBare = isOfThisMac && !text.contains("://")
      guard let url = NavigationInput.address(for: isBare ? "http://\(text)" : text) else {
        throw AgentError(
          .invalidArgument, "\(text) is not an address of the web, such as https://example.com.")
      }
      return url
    }

    /// Does not wait for the turn: the one who has it may wait for this answer.
    func answerDialog(_ request: AgentRequest) throws -> JSONValue {
      let tab = try place(of: request.text("tab")).tab.id
      try inUse.checkNotStopped(tab)
      let accepts = request.text("answer") == "accept"
      let text = request.text("text")
      // The engine takes no more, and the page would wait for an answer that never comes.
      guard (text?.utf8.count ?? 0) <= 4096 else {
        throw AgentError(.invalidArgument, "The text is too long. A dialog takes up to 4096 bytes.")
      }
      guard
        let dialog = inUse.answerDialog(in: tab, accepting: accepts, text: text)
      else { throw AgentError(.invalidRequest, "This tab shows no dialog.") }
      inUse.recordAgentInput(in: tab)
      inUse.mark(tab, by: request.agent)
      return ["kind": .string(dialog.kind.rawValue), "message": .string(dialog.message)]
    }
  }
#endif
