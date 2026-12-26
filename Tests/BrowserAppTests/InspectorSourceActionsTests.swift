// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserTestSupport
import Foundation
import Testing

@testable import ArcusisBrowser

struct InspectorSourceActionsTests {
  @Test @MainActor func cancelledOpenDoesNotStartInspectorRequest() async throws {
    let inspector = InspectorModel(
      target: .init(tabID: UUID(), profileID: UUID(), url: URL(string: "https://example.com")!),
      engine: nil)
    inspector.open()
    defer { inspector.close() }
    try inspector.receive(InspectorPanelTests.fixtureSelection())

    let opening = Task { @MainActor in await inspector.sourceActions.open() }
    opening.cancel()
    await opening.value

    #expect(inspector.sourceActions.failure == nil)
    #expect(inspector.sourceActions.location == nil)
  }

  @Test @MainActor func cancelledAgentCopyDoesNotStartInspectorRequest() async throws {
    let inspector = InspectorModel(
      target: .init(tabID: UUID(), profileID: UUID(), url: URL(string: "https://example.com")!),
      engine: nil)
    inspector.open()
    defer { inspector.close() }
    try inspector.receive(InspectorPanelTests.fixtureSelection())

    let copying = Task { @MainActor in await inspector.sourceActions.copyForAgent() }
    copying.cancel()
    await copying.value

    #expect(inspector.sourceActions.failure == nil)
    #expect(inspector.sourceActions.location == nil)
  }

  @Test @MainActor func backendFailuresUseLocalizedSourceRecoveryCopy() {
    let error = NSError(
      domain: "DevTools", code: 1, userInfo: [NSLocalizedDescriptionKey: "The engine refused."])
    #expect(
      InspectorSourceActions.failureMessage(for: error)
        == InspectorL10n.string("Could not get the source details. Try again."))
    let known = InspectorFailure("This source is no longer available.")
    #expect(
      InspectorSourceActions.failureMessage(for: known)
        == InspectorL10n.display(known.localizedDescription))
  }

  @Test func parsesSourceLocationsAndBuildsEditorURLs() throws {
    let location = try #require(InspectorSourceLocation.parse(" /workspace/App.swift:18:4 "))
    #expect(location.path == "/workspace/App.swift")
    #expect(location.line == 18)
    #expect(location.column == 4)
    #expect(location.editorURL(.vscode)?.absoluteString == "vscode://file/workspace/App.swift:18:4")
    #expect(location.editorURL(.idea)?.scheme == "idea")
    #expect(location.editorURL(.idea)?.host == "open")
    let ideaComponents = try #require(
      location.editorURL(.idea).flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
    #expect(ideaComponents.queryItems?.map(\.name) == ["file", "line", "column"])
    #expect(location.editorURL(.showOnly) == nil)
  }

  @Test func rejectsMalformedOrUnsafeSourceLocations() {
    for value in [
      "relative/App.swift:18", "/workspace/App.swift:0", "/workspace/App.swift:18:0",
      "/workspace/App.swift:12345678", "/workspace/App.swift?secret=1:18",
      "/workspace/App.swift#fragment:18", "/workspace/App.swift:18\n/other.swift",
      "C:\\workspace\\App.swift:18", "file:///workspace/App.swift:18:4:7",
    ] {
      #expect(InspectorSourceLocation.parse(value) == nil, "\(value)")
    }
  }

  /// A temporary project folder with one source file, and an isolated store for confirmed roots.
  private struct Workspace {
    let folder: URL
    let file: URL
    private let settings: TemporaryDefaults

    init() throws {
      let base = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        .resolvingSymlinksInPath()
      folder = base.appending(path: "project", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      file = folder.appending(path: "App.tsx")
      try Data().write(to: file)
      settings = try TemporaryDefaults()
    }

    func remove() {
      settings.remove()
      try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
    }

    var defaults: UserDefaults { settings.defaults }
    var location: InspectorSourceLocation { .init(path: file.path, line: 3, column: 1) }
  }

  @MainActor private func actions(_ workspace: Workspace) -> InspectorSourceActions {
    let inspector = InspectorModel(
      target: .init(tabID: UUID(), profileID: UUID(), url: URL(string: "https://example.com")!),
      engine: nil)
    let actions = InspectorSourceActions(inspector: inspector)
    actions.workspaceRoots = InspectorWorkspaceRoots(defaults: workspace.defaults)
    return actions
  }

  @Test @MainActor func unconfirmedPathsNeverReachTheEditor() throws {
    let workspace = try Workspace()
    defer { workspace.remove() }
    let actions = actions(workspace)
    var prompted = 0
    var opened: [InspectorSourceLocation] = []
    actions.chooseWorkspaceFolder = { _ in
      prompted += 1
      return nil
    }
    actions.openEditor = { location, _ in
      opened.append(location)
      return true
    }

    #expect(!actions.openInWorkspace(workspace.location, editor: .vscode))

    #expect(prompted == 1)
    #expect(opened.isEmpty)
    #expect(actions.failure != nil)
  }

  @Test @MainActor func confirmingTheProjectFolderOpensThenRemembersIt() throws {
    let workspace = try Workspace()
    defer { workspace.remove() }
    let actions = actions(workspace)
    var prompted = 0
    var opened: [InspectorSourceLocation] = []
    actions.chooseWorkspaceFolder = { _ in
      prompted += 1
      return workspace.folder
    }
    actions.openEditor = { location, _ in
      opened.append(location)
      return true
    }

    #expect(actions.openInWorkspace(workspace.location, editor: .vscode))
    #expect(actions.openInWorkspace(workspace.location, editor: .vscode))

    #expect(prompted == 1)
    #expect(opened.count == 2)
    #expect(opened.first?.path == workspace.file.path)
    #expect(opened.first?.line == 3)
  }

  @Test @MainActor func aFolderThatDoesNotContainTheFileIsNotAccepted() throws {
    let workspace = try Workspace()
    defer { workspace.remove() }
    let other = workspace.folder.deletingLastPathComponent().appending(path: "other")
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    let actions = actions(workspace)
    var opened = 0
    actions.chooseWorkspaceFolder = { _ in other }
    actions.openEditor = { _, _ in
      opened += 1
      return true
    }

    #expect(!actions.openInWorkspace(workspace.location, editor: .vscode))

    #expect(opened == 0)
    #expect(actions.workspaceRoots.roots.isEmpty)
  }

  @Test @MainActor func showLocationNeverAsksOrOpens() throws {
    let workspace = try Workspace()
    defer { workspace.remove() }
    let actions = actions(workspace)
    actions.chooseWorkspaceFolder = { _ in
      Issue.record("Show location must not prompt")
      return nil
    }
    actions.openEditor = { _, _ in
      Issue.record("Show location must not open an editor")
      return true
    }

    #expect(!actions.openInWorkspace(workspace.location, editor: .showOnly))
  }

  @Test @MainActor func sourceCaseFollowsTheWorkspaceVolume() throws {
    let workspace = try Workspace()
    defer { workspace.remove() }
    let actions = actions(workspace)
    let sibling = workspace.folder.deletingLastPathComponent().appending(path: "PROJECT")
    let alternate = InspectorSourceLocation(
      path: sibling.appending(path: "APP.tsx").path, line: 3, column: 1)
    let confirmed = actions.workspaceRoots.confirm(workspace.folder, containing: workspace.location)
    try #require(confirmed)
    if FileManager.default.fileExists(atPath: alternate.path) {
      // Also cover confirmations saved with a different spelling of the folder.
      workspace.defaults.set([sibling.path], forKey: InspectorWorkspaceRoots.defaultsKey)
      actions.chooseWorkspaceFolder = { _ in
        Issue.record("A case variant of a confirmed file must not prompt")
        return nil
      }
      actions.openEditor = { location, _ in
        #expect(location == workspace.location)
        return true
      }
      #expect(actions.openInWorkspace(alternate, editor: .vscode))
      let confirmedAgain = actions.workspaceRoots.confirm(sibling, containing: alternate)
      #expect(confirmedAgain)
      #expect(actions.workspaceRoots.roots.count == 1)
    } else {
      try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: false)
      try Data().write(to: URL(fileURLWithPath: alternate.path))
      #expect(actions.workspaceRoots.confirmedPath(for: alternate) == nil)
    }
  }

  @Test func missingFilesAndSiblingPrefixesNeverAuthorizeAWorkspace() throws {
    let workspace = try Workspace()
    defer { workspace.remove() }
    let sibling = workspace.folder.deletingLastPathComponent().appending(path: "project-other")
    try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: false)
    let file = sibling.appending(path: "file")
    try Data().write(to: file)
    let link = workspace.folder.appending(path: "escape")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: sibling)
    var roots = InspectorWorkspaceRoots(defaults: workspace.defaults)
    let confirmed = roots.confirm(workspace.folder, containing: workspace.location)
    try #require(confirmed)
    for path in [file.path, link.path + "/missing", link.path + "/file", workspace.folder.path] {
      #expect(roots.confirmedPath(for: .init(path: path, line: nil, column: nil)) == nil)
    }
  }

  @Test func symlinksCannotLeaveAConfirmedRoot() throws {
    let workspace = try Workspace()
    defer { workspace.remove() }
    let outside = workspace.folder.deletingLastPathComponent().appending(path: "secret.txt")
    try Data().write(to: outside)
    let link = workspace.folder.appending(path: "link.txt")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
    var roots = InspectorWorkspaceRoots(defaults: workspace.defaults)
    let confirmed = roots.confirm(workspace.folder, containing: workspace.location)

    #expect(confirmed)

    #expect(roots.confirmedPath(for: workspace.location) == workspace.file.path)
    #expect(roots.confirmedPath(for: .init(path: link.path, line: nil, column: nil)) == nil)
    #expect(
      roots.confirmedPath(
        for: .init(path: workspace.folder.path + "/../secret.txt", line: nil, column: nil)) == nil)
  }

  @Test func broadFoldersCannotBeConfirmed() throws {
    let workspace = try Workspace()
    defer { workspace.remove() }
    let home = workspace.folder.deletingLastPathComponent()
    var roots = InspectorWorkspaceRoots(defaults: workspace.defaults, homeDirectory: home)

    let filesystemRoot = roots.confirm(URL(fileURLWithPath: "/"), containing: workspace.location)
    let homeFolder = roots.confirm(home, containing: workspace.location)

    #expect(!filesystemRoot)
    #expect(!homeFolder)
    #expect(roots.roots.isEmpty)
  }

  @Test func projectFoldersExcludeSystemLibraryAndHiddenHomeFolders() {
    let home = "/Users/example"
    let rejected = [
      "/", "/Users", "/opt", home, home + "/Library", home + "/Library/Caches/app",
      home + "/.ssh", home + "/.config/tool", "/System/Library", "/usr/local",
      "/private/tmp", "/private/var", "/private/etc/ssh", "/Applications/Editor.app",
      "/Users/Shared", "/USERS/SHARED", "/USERS/Example", "/users/example/LIBRARY/Keys",
      "/Users/Example/.ssh", "/sYsTeM/Library", "/etc/ssh",
    ]
    for root in rejected {
      #expect(!InspectorWorkspaceRoots.isProjectFolder(root, homeDirectory: home), "\(root)")
    }
    let accepted = [home + "/Code/app", home + "/Projects/site/web", "/Volumes/Work/app"]
    for root in accepted {
      #expect(InspectorWorkspaceRoots.isProjectFolder(root, homeDirectory: home), "\(root)")
    }
  }

  @Test func privateConfirmationsStayInMemory() throws {
    let workspace = try Workspace()
    defer { workspace.remove() }
    var roots = InspectorWorkspaceRoots(
      defaults: workspace.defaults, persistsConfirmations: false)

    let confirmed = roots.confirm(workspace.folder, containing: workspace.location)

    #expect(confirmed)
    #expect(roots.confirmedPath(for: workspace.location) == workspace.file.path)
    #expect(workspace.defaults.stringArray(forKey: InspectorWorkspaceRoots.defaultsKey) == nil)
    #expect(InspectorWorkspaceRoots(defaults: workspace.defaults).roots.isEmpty)
  }
}
