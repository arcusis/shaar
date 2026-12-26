// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import BrowserCore
  import ShaarAgentProtocol
  import SwiftUI
  import XCTest

  @testable import ArcusisBrowser

  /// What a user sees and can press to install the command. The windows are never put on a screen.
  /// `SHAAR_AI_AGENTS_CAPTURE` names a folder for pictures. For Hebrew, `BrowserLanguage.selection`
  /// is `he`.
  @MainActor final class SettingsShaarCommandVisualTests: XCTestCase {
    private let root = URL(
      fileURLWithPath: "/private/tmp/shaar-page-\(UUID().uuidString.prefix(8))")

    override func setUp() async throws {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
      try? FileManager.default.removeItem(at: root)
    }

    func testCommand() throws {
      var copied: [String] = []
      let installer = try installer()
      let command = SettingsShaarCommandModel(installer: installer) { copied.append($0) }
      let page = try open(command)
      defer { page.close() }
      assertShows([string("Not installed"), SettingsShaarCommandRows.footer], in: page)
      XCTAssertEqual(page.button(string("Remove Command"))?.isEnabled, false)
      try press(string("Install Command"), in: page)
      XCTAssertEqual(installer.state(), .installed(at: personal.appending(path: "shaar").path))
      assertShows(
        [
          string("Installed"), personal.appending(path: "shaar").path,
          ShaarCommandInstaller.searchPathLine,
        ], in: page)
      XCTAssertEqual(page.button(string("Install Command"))?.isEnabled, false)
      try save(page.host, as: "command")

      let copyButtons = page.elements.filter { $0.role == .button && $0.text == string("Copy") }
      XCTAssertEqual(copyButtons.count, 2)
      copyButtons.first.map { page.press($0) { !copied.isEmpty } }
      XCTAssertEqual(copied, [ShaarCommandInstaller.searchPathLine])
      try press(string("Copy"), in: page)
      XCTAssertEqual(copied.last, AIProgramPlaces.entry(tool: installer.tool.path))
      XCTAssertNotNil(page.button(string("Copied")))

      try press(string("Remove Command"), in: page)
      XCTAssertEqual(installer.state(), .notInstalled)
      assertShows([string("Not installed")], in: page)
    }

    func testTheSwitchAndThePrograms() async throws {
      let home = root.appending(path: "home")
      for folder in [".cursor", ".codex"] {
        try FileManager.default.createDirectory(
          at: home.appending(path: folder), withIntermediateDirectories: true)
      }
      let installer = try installer()
      let programs = SettingsAIProgramsModel(
        tool: "/Applications/Shaar.app/Contents/MacOS/shaar",
        places: AIProgramPlaces(home: home, environment: [:], root: home))
      let command = SettingsShaarCommandModel(installer: installer) { _ in }
      func openPage(isOn: Bool) throws -> UnseenPage {
        try open(
          SettingsAIAgentsPane(
            isOn: .constant(isOn), showsPointer: .constant(true), isListening: false,
            programs: programs, command: command),
          height: 900)
      }
      let off = try openPage(isOn: false)
      defer { off.close() }
      let footer = SettingsAIProgramsSection.footer(for: [.codex, .cursor])
      assertShows(
        SettingsAIAgentsPane.notice.map(\.text) + [string("Off"), footer, "Cursor", "Codex"],
        in: off)
      XCTAssertFalse(off.has(SettingsAIAgentsPane.notListening))
      XCTAssertFalse(off.has("Antigravity"))
      XCTAssertEqual(off.button(SettingsAIProgramsSection.connect)?.isEnabled, true)
      try save(off.host, as: "page-off")

      await programs.connect(.cursor)
      let on = try openPage(isOn: true)
      defer { on.close() }
      assertShows(
        [
          string("Not reachable"), SettingsAIAgentsPane.notListening,
          SettingsAIProgramsSection.connected,
          SettingsAIProgramsSection.isConnected(.cursor),
        ], in: on)
      try save(on.host, as: "page-on")
    }

    /// Only looks at the page. Nothing in it is pressed, because it has the real programs.
    func testThePageIsInSettings() throws {
      let controller = BrowserSettingsController(
        workspace: try BrowserWorkspaceStore(initialSession: .fresh()),
        preferences: BrowserPreferencesStore(), presentation: .hiddenProbe)
      controller.state.navigation.show(.aiAgents)
      let page = UnseenPage(
        BrowserSettingsView(state: controller.state).settingsLocalization(),
        size: NSSize(width: 860, height: 900))
      defer { page.close() }
      assertShows(
        SettingsAIAgentsPane.notice.map(\.text) + [SettingsShaarCommandRows.footer], in: page)
      try save(page.host, as: "settings")
    }

    func testACopyThatDoesNotStayConnectsNothing() throws {
      let home = root.appending(path: "home")
      try FileManager.default.createDirectory(
        at: home.appending(path: ".cursor"), withIntermediateDirectories: true)
      let programs = SettingsAIProgramsModel(
        tool: "/Volumes/Shaar/Shaar.app/Contents/MacOS/shaar",
        places: AIProgramPlaces(home: home, environment: [:], root: home))
      let moving = ShaarCommandInstaller(
        app: root.appending(path: "Shaar.app"), folders: [personal], isInPassingPlace: true)
      let page = try open(
        SettingsAIAgentsPane(
          isOn: .constant(true), showsPointer: .constant(true), isListening: true,
          programs: programs,
          command: SettingsShaarCommandModel(installer: moving) { _ in }), height: 900)
      defer { page.close() }
      XCTAssertNil(page.button(SettingsAIProgramsSection.connect))
      assertShows([try XCTUnwrap(moving.state().explanation)], in: page)
    }

    func testACommandThatCannotBeInstalledSaysWhy() throws {
      let missing = ShaarCommandInstaller(
        app: root.appending(path: "Other.app"), folders: [personal], isInPassingPlace: false)
      let moving = ShaarCommandInstaller(
        app: root.appending(path: "Shaar.app"), folders: [personal], isInPassingPlace: true)
      let taken = try installer()
      try FileManager.default.createDirectory(at: personal, withIntermediateDirectories: true)
      try Data("other".utf8).write(to: personal.appending(path: "shaar"))
      for installer in [missing, moving, taken] {
        let command = SettingsShaarCommandModel(installer: installer) { _ in }
        let page = try open(command)
        defer { page.close() }
        let state = installer.state()
        assertShows([state.title, try XCTUnwrap(state.explanation)], in: page)
        XCTAssertEqual(page.button(string("Install Command"))?.isEnabled, false)
        XCTAssertEqual(page.button(string("Remove Command"))?.isEnabled, false)
        XCTAssertEqual(
          page.button(string("Copy"))?.isEnabled, installer.state() == taken.state(),
          "The setup needs a tool that stays where it is")
      }
    }

    func testAFolderThatCannotBeChanged() throws {
      let installer = try installer()
      let command = SettingsShaarCommandModel(installer: installer) { _ in }
      let page = try open(command)
      defer { page.close() }
      let parent = personal.deletingLastPathComponent()
      try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
      chmod(parent.path, 0o555)
      try press(string("Install Command"), in: page)
      chmod(parent.path, 0o755)
      assertShows([string("This did not work. Try again."), string("Not installed")], in: page)

      try press(string("Install Command"), in: page)
      XCTAssertFalse(page.has(string("This did not work. Try again.")))
      chmod(personal.path, 0o555)
      command.refresh()
      page.settle()
      assertShows([try XCTUnwrap(command.administratorText)], in: page)
      XCTAssertEqual(page.button(string("Remove Command"))?.isEnabled, false)
      chmod(personal.path, 0o755)
    }

    // MARK: - Opening the page

    private func open(_ command: SettingsShaarCommandModel) throws -> UnseenPage {
      try open(
        Form {
          Section {
            SettingsShaarCommandRows(model: command)
          } footer: {
            Text(SettingsShaarCommandRows.footer)
          }
        }.formStyle(.grouped), height: 400)
    }

    private func open(_ view: some View, height: CGFloat) throws -> UnseenPage {
      let page = UnseenPage(
        view
          .background(Color(nsColor: .windowBackgroundColor))
          .settingsLocalization(),
        size: NSSize(width: 560, height: height))
      let picture = try VisualCapture.bitmap(of: page.host)
      XCTAssertEqual(page.invisibleTexts(in: picture), [])
      XCTAssertEqual(page.cutOffTexts, [])
      return page
    }

    private func save(_ view: NSView, as name: String) throws {
      guard let path = ProcessInfo.processInfo.environment["SHAAR_AI_AGENTS_CAPTURE"] else {
        return
      }
      let folder = URL(fileURLWithPath: path)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let language = BrowserLanguage.currentLaunchLanguage.localeIdentifier
      _ = try VisualCapture.render(view, to: folder.appending(path: "\(name)-\(language).png"))
    }

    // MARK: - Reading and pressing

    private func assertShows(
      _ texts: [String], in page: UnseenPage, file: StaticString = #filePath, line: UInt = #line
    ) {
      let missing = texts.filter { !page.has($0) }
      XCTAssertEqual(missing, [], "The page has: \(page.texts)", file: file, line: line)
    }

    private func press(
      _ button: String, in page: UnseenPage, file: StaticString = #filePath, line: UInt = #line
    ) throws {
      let found = try XCTUnwrap(page.button(button), "No button \(button)", file: file, line: line)
      XCTAssertTrue(found.isEnabled, "\(button) is off", file: file, line: line)
      page.press(found)
    }

    private func string(_ key: String) -> String { SettingsL10n.string(key) }

    private var personal: URL { root.appending(path: ".local/bin") }

    private func installer() throws -> ShaarCommandInstaller {
      let app = root.appending(path: "Shaar.app")
      let programs = app.appending(path: "Contents/MacOS")
      try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: true)
      XCTAssertTrue(
        FileManager.default.createFile(
          atPath: programs.appending(path: "shaar").path, contents: Data(),
          attributes: [.posixPermissions: 0o755]))
      return ShaarCommandInstaller(app: app, folders: [personal], isInPassingPlace: false)
    }
  }
#endif
