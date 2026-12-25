// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite(.timeLimit(.minutes(1))) @MainActor
struct BookmarkExportCommandTests {
  private let folder = FileManager.default.temporaryDirectory.appending(
    path: "bookmark-export-\(UUID())")

  init() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  @Test func theChosenFileHoldsTheBookmarksAndNothingIsSaid() async throws {
    let place = folder.appending(path: "Bookmarks.html")
    let user = ExportingUser(place: place)
    try await user.export(bookmarkPayload(["https://a.example/"]))

    #expect(user.alerts.isEmpty)
    #expect(try BrowserImport.read(place).map(\.address) == ["https://a.example/"])
    let panel = try #require(user.panels.first)
    #expect(panel.allowedContentTypes == [.html])
    #expect(panel.nameFieldStringValue.hasPrefix("Bookmarks - Work 2"))
    #expect(panel.message.contains("Work / 2"))
    #expect(panel.accessoryView == nil)
    #expect(panel.prompt == "Export" && panel.canCreateDirectories && !panel.isExtensionHidden)
  }

  @Test(arguments: [true, false]) func theCheckBoxDecidesAboutFavoritesAndPinnedTabs(
    included: Bool
  ) async throws {
    let place = folder.appending(path: "Bookmarks.html")
    let user = ExportingUser(place: place, includesSidebar: included)
    try await user.export(bookmarkPayload(["https://a.example/"]), sidebar: try sidebar())
    let addresses = try BrowserImport.read(place).filter { $0.kind == .bookmark }.map(\.address)
    #expect(addresses == ["https://a.example/"] + (included ? ["https://favorite.example/"] : []))
    #expect(user.boxes.map(\.title) == ["Include Favorites and pinned tabs"])
  }

  @Test func favoritesAloneCanBeExportedButNotNothing() async throws {
    let place = folder.appending(path: "Bookmarks.html")
    let without = ExportingUser(place: place, includesSidebar: false)
    try await without.export(bookmarkPayload([]), sidebar: try sidebar())
    #expect(without.alerts.map(\.messageText) == ["There are no bookmarks to export"])
    #expect(!FileManager.default.fileExists(atPath: place.path))

    let with = ExportingUser(place: place)
    try await with.export(bookmarkPayload([]), sidebar: try sidebar())
    #expect(with.alerts.isEmpty && FileManager.default.fileExists(atPath: place.path))
  }

  private func sidebar() throws -> [BookmarkFileEntry] {
    var session = BrowserSession.fresh()
    let profile = session.selectedSpace.profileID
    session.addFavorite(
      profileID: profile, originalURL: URL(string: "https://favorite.example/")!, title: "Favorite")
    return try BrowserWorkspace(session: session).catalog.bookmarkFileEntries(for: profile)
  }

  @Test func aCancelledPanelWritesNothing() async throws {
    let user = ExportingUser(place: nil)
    try await user.export(bookmarkPayload(["https://a.example/"]))
    #expect(user.panels.count == 1 && user.alerts.isEmpty)
  }

  @Test func leftOutBookmarksAreCounted() async throws {
    let place = folder.appending(path: "Bookmarks.html")
    let user = ExportingUser(place: place)
    try await user.export(bookmarkPayload(["https://a.example/", "javascript:a()", "file:///x"]))
    #expect(user.alerts.map(\.messageText) == ["2 bookmarks were left out"])
    #expect(FileManager.default.fileExists(atPath: place.path))
  }

  @Test func aProfileWithoutBookmarksIsToldBeforeThePanel() async throws {
    let user = ExportingUser(place: folder.appending(path: "Bookmarks.html"))
    try await user.export(bookmarkPayload([]))
    #expect(user.panels.isEmpty)
    #expect(user.alerts.map(\.messageText) == ["There are no bookmarks to export"])
  }

  @Test func unreadableBookmarksAreToldBeforeThePanel() async throws {
    let user = ExportingUser(place: folder.appending(path: "Bookmarks.html"))
    try await user.export(nil)
    #expect(user.panels.isEmpty)
    #expect(user.alerts.map(\.messageText) == ["The bookmarks could not be read"])
  }

  @Test func aWindowThatIsGoneOrBusyIsLeftAlone() async throws {
    let user = ExportingUser(place: folder.appending(path: "Bookmarks.html"))
    try await user.export(bookmarkPayload(["https://a.example/"]), mayAsk: false)
    #expect(user.panels.isEmpty && user.alerts.isEmpty)
  }

  /// The file that was there stays whole, and nothing else is left in the folder.
  @Test func aFailedSaveIsToldAndKeepsTheOldFile() async throws {
    let place = folder.appending(path: "Bookmarks.html")
    try Data("old".utf8).write(to: place)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    }
    let user = ExportingUser(place: place)
    try await user.export(bookmarkPayload(["https://a.example/"]))

    #expect(user.alerts.map(\.messageText) == ["The bookmarks could not be saved"])
    #expect(user.alerts.first?.informativeText.hasPrefix("No file was written.") == true)
    #expect(try Data(contentsOf: place) == Data("old".utf8))
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["Bookmarks.html"])
  }

  @Test func everyTextHasHebrew() {
    for key in [
      "Export Bookmarks…", "Export", "Include Favorites and pinned tabs",
      "There are no bookmarks to export",
      "This profile has no bookmarks yet.", "The bookmarks could not be read",
      "Nothing was exported. Try again.", "The bookmarks could not be saved",
      "Only web addresses can be exported. Everything else was saved.",
      "No file was written. Check that the disk has space and that you can save in this folder, then try again.",
      "The bookmarks of the profile %@ are saved in one file. Other browsers can import it.",
    ] {
      #expect(BrowserLocalization.string(key, table: "Shell", language: .hebrew) != key)
    }
    #expect(BrowserLocalization.string("Export…", table: "Panels", language: .hebrew) == "ייצוא…")
    #expect(
      BrowserLocalization.plural(
        "%d bookmarks were left out", count: 1, table: "Shell", language: .hebrew)
        == "סימנייה אחת לא נכללה")
  }

  // MARK: In the app

  /// Each profile has a bookmark of its own, so the file shows whose bookmarks were exported.
  @Test func theMenuAndTheBookmarksWindowExportTheProfileInFront() async throws {
    let fixture = try ExportHostFixture()
    defer { fixture.cleanUp() }
    let place = folder.appending(path: "Bookmarks.html")
    let user = ExportingUser(place: place)
    fixture.host.bookmarkExport = user.command
    let store = try #require(fixture.host.contexts.values.first).store
    func address(_ profile: UUID) -> String {
      "https://\(profile.uuidString.lowercased()).example/"
    }
    store.library.onLoad = { key, _, done in
      done(.success(bookmarkPayload([address(key.profileID)])))
    }
    let expected = [address(store.session.selectedSpace.profileID)]

    #expect(fixture.host.canPerform(.exportBookmarks))
    fixture.host.perform(.exportBookmarks)
    #expect(await reaches { FileManager.default.fileExists(atPath: place.path) })
    #expect(try BrowserImport.read(place).map(\.address) == expected)

    try FileManager.default.removeItem(at: place)
    store.onExportBookmarks?()
    #expect(await reaches { FileManager.default.fileExists(atPath: place.path) })
    #expect(try BrowserImport.read(place).map(\.address) == expected)
    #expect(user.panels.count == 2 && user.alerts.isEmpty)
  }

  @Test func aHiddenHostOpensNoPanel() throws {
    let fixture = try ExportHostFixture()
    defer { fixture.cleanUp() }
    var asked = false
    let store = try #require(fixture.host.contexts.values.first).store
    store.library.onLoad = { _, _, _ in asked = true }
    #expect(fixture.host.bookmarkExport == nil)
    fixture.host.perform(.exportBookmarks)
    #expect(!asked)
  }

  @Test func privateWindowsDoNotOfferIt() {
    #expect(!PrivateBrowserHost.supportsPrivateCommand(.exportBookmarks))
  }

  @Test func theLauncherOffersIt() {
    let command = LauncherCommands.catalog.first {
      $0.id == BrowserMenuCommand.exportBookmarks.rawValue
    }
    #expect(command?.title == "Export Bookmarks" && command?.symbol == "square.and.arrow.up")
  }

  @Test func theLibraryAsksTheEngineAndRefusesABadAnswer() async throws {
    let library = BrowserLibraryModel()
    let profile = UUID()
    await #expect(throws: LibraryDataError.self) { try await library.currentBookmarks(profile) }

    library.onLoad = { _, _, done in done(.success(["unexpected"])) }
    await #expect(throws: LibraryDataError.self) { try await library.currentBookmarks(profile) }

    library.onLoad = { _, _, done in done(.success(bookmarkPayload(["https://a.example/"]))) }
    let tree = try await library.currentBookmarks(profile)
    #expect(tree.profileID == profile && tree.items.count == 3)
    #expect(library.bookmarks[profile] == nil)
  }

  private func reaches(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    return condition()
  }
}

private func bookmarkPayload(_ addresses: [String]) -> [String: Any] {
  let pages = addresses.map { ["id": UUID().uuidString, "k": "u", "t": "Page", "u": $0] }
  return [
    "bar": ["id": UUID().uuidString, "k": "f", "t": "Bookmarks bar", "c": [[String: Any]]()],
    "other": ["id": UUID().uuidString, "k": "f", "t": "Other bookmarks", "c": pages],
  ]
}

/// Answers the panel and the messages without showing either.
@MainActor
private final class ExportingUser {
  private(set) var panels: [NSSavePanel] = []
  private(set) var alerts: [NSAlert] = []
  private(set) var boxes: [NSButton] = []
  private let place: URL?
  private let includesSidebar: Bool

  init(place: URL?, includesSidebar: Bool = true) {
    self.place = place
    self.includesSidebar = includesSidebar
  }

  var command: BookmarkExportCommand {
    BookmarkExportCommand(
      choosePlace: { panel, _ in
        self.panels.append(panel)
        let box = panel.accessoryView?.subviews.compactMap { $0 as? NSButton }.first
        if !self.includesSidebar { box?.state = .off }
        if let box { self.boxes.append(box) }
        return self.place
      },
      show: { alert, _ in self.alerts.append(alert.kept()) })
  }

  func export(
    _ payload: [String: Any]?, sidebar: [BookmarkFileEntry] = [], mayAsk: Bool = true
  ) async throws {
    let window = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: true)
    let tree = try payload.map { try BookmarkTree(profileID: UUID(), payload: $0) }
    await command.run(
      profileName: "Work / 2", sidebar: sidebar, in: window, mayAsk: { mayAsk },
      read: {
        guard let tree else { throw LibraryDataError.invalidBookmarks }
        return tree
      })
  }
}

@MainActor
private final class ExportHostFixture {
  let host: NativeBrowserHost
  private let runtime = ExportWindowRuntime()

  init() throws {
    host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: try BrowserWorkspaceStore(),
      presentation: .hiddenProbe, usesPrimaryWindow: false, keyWindow: { nil })
    try host.restore()
  }

  func cleanUp() {
    host.detach()
    for window in runtime.windows.values { window.close() }
  }
}

/// Gives the host a window that is never shown.
private final class ExportWindowRuntime: ARCShaarRuntime, @unchecked Sendable {
  var windows: [String: NSWindow] = [:]

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    completion(nil)
  }

  /// The toolbar of the window asks for the extensions of the profile.
  override func submitExtensionsOperation(
    _ operation: UInt32, profileID: String, argumentsJSON: Data,
    completion: @escaping (Data?, Int) -> Void
  ) {
    completion(Data(#"{"schemaVersion":1,"extensions":[]}"#.utf8), 0)
  }

  override func isWindowOpenID(_ windowID: String) -> Bool { windows[windowID] != nil }

  override func createWindowID(_ windowID: String) throws {
    MainActor.assumeIsolated {
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720),
        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      windows[windowID] = window
    }
  }

  override func window(forID windowID: String) -> NSWindow? { windows[windowID] }

  override func hostView(forWindowID windowID: String) -> NSView? {
    MainActor.assumeIsolated { windows[windowID]?.contentView }
  }
}
