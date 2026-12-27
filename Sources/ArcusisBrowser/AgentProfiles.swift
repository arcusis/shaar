// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import Foundation
  import ShaarAgentProtocol

  extension AgentTabs {
    func createProfile(_ request: AgentRequest) throws -> JSONValue {
      let name = try profileName(request)
      let id = try openBrowser().workspace.createProfile(name: name)
      return ["id": .string(id.uuidString), "name": .string(name)]
    }

    func renameProfile(_ request: AgentRequest) throws -> JSONValue {
      let id = try profile(request.text("profile") ?? "").id
      let name = try profileName(request)
      try openBrowser().workspace.renameProfile(id, name: name)
      return ["id": .string(id.uuidString), "name": .string(name)]
    }

    private func profileName(_ request: AgentRequest) throws -> String {
      let name = (request.text("name") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty else { throw AgentError(.invalidArgument, "Give the profile a name.") }
      return name
    }

    /// Use the Settings deletion lifecycle, including the engine, saved copies and preferences.
    func deleteProfile(_ request: AgentRequest) async throws -> JSONValue {
      let browser = try openBrowser()
      let id = try profile(request.text("profile") ?? "").id
      guard browser.workspace.workspace.catalog.profiles.count > 1 else {
        throw AgentError(.unsupported, "The last profile cannot be deleted.")
      }
      let destination = try request.text("moveSpacesTo").map { try profile($0).id }
      guard destination != id else {
        throw AgentError(.invalidArgument, "Move spaces to a different profile.")
      }
      guard let state = browser.settingsController?.state, state.deletingProfileID == nil else {
        throw AgentError(.unsupported, "This profile cannot be deleted now.")
      }
      try checkProfileRemoval(id)
      // Settings serializes deletions. Recheck after its asynchronous engine load, at the
      // point where an interactive deletion would close any newly opened private windows.
      let closeWindows = state.onClosePrivateWindowsForProfile
      state.onClosePrivateWindowsForProfile = { try self.checkProfileRemoval($0) }
      defer { state.onClosePrivateWindowsForProfile = closeWindows }
      try await state.deleteProfile(id, movingSpacesTo: destination)
      return ["deleted": .string(id.uuidString)]
    }

    private func checkProfileRemoval(_ id: UUID) throws {
      let browser = try openBrowser()
      guard !browser.privateWindowOwners.contains(where: { $0.sourceProfileID == id.uuidString })
      else { throw AgentError(.unsupported, "This profile cannot be deleted now.") }
      for window in try openWindows() {
        let session = window.store.session
        let tabs = allTabs(of: window).filter { session.profileID(forTabID: $0) == id }
        if !tabs.isEmpty { try checkShowsNoQuestion(window) }
        for tab in tabs { try inUse.check(tab) }
      }
    }

    func switchSpace(_ request: AgentRequest) throws -> JSONValue {
      guard let window = try request.text("window").map(self.window) ?? frontWindow() else {
        throw AgentError(.windowNotFound, "Open a window first.")
      }
      try checkShowsNoQuestion(window)
      let session = window.store.session
      let target: BrowserSpace
      if let name = request.text("profile") {
        let profile = try self.profile(name)
        if session.selectedSpace.profileID == profile.id { return describe(window) }
        target = try session.spaces.first { $0.profileID == profile.id } ?? firstSpace(of: profile)
      } else {
        target = try space(request.text("space") ?? "", in: session.spaces)
      }
      window.store.perform(.space(target.id))
      return describe(window)
    }
  }
#endif
