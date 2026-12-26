// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Foundation
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  /// Everything happens in a folder of its own. The real folders of commands are never touched.
  @MainActor @Suite final class ShaarCommandInstallerTests {
    private let root: URL
    private let app: URL
    private let system: URL
    private let personal: URL
    private let installer: ShaarCommandInstaller
    private let files = FileManager.default

    init() throws {
      root = URL(fileURLWithPath: "/private/tmp/shaar-command-\(UUID().uuidString.prefix(8))")
      app = root.appending(path: "Shaar.app")
      system = root.appending(path: "system")
      personal = root.appending(path: "home/.local/bin")
      installer = ShaarCommandInstaller(
        app: app, folders: [system, personal], isInPassingPlace: false)
      try Self.writeTool(in: app)
    }

    deinit {
      chmod(system.path, 0o755)
      try? FileManager.default.removeItem(at: root)
    }

    private static func writeTool(in app: URL) throws {
      let folder = app.appending(path: "Contents/MacOS")
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let tool = folder.appending(path: "shaar")
      try Data("tool".utf8).write(to: tool)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
    }

    private func makeSystemFolder(_ mode: Int = 0o755) throws {
      try files.createDirectory(at: system, withIntermediateDirectories: true)
      try files.setAttributes([.posixPermissions: mode], ofItemAtPath: system.path)
    }

    private func writeApp(_ name: String, identifier: String) throws -> String {
      let app = root.appending(path: name)
      try Self.writeTool(in: app)
      try PropertyListSerialization.data(
        fromPropertyList: ["CFBundleIdentifier": identifier], format: .xml, options: 0
      ).write(to: app.appending(path: "Contents/Info.plist"))
      return app.appending(path: "Contents/MacOS/shaar").path
    }

    private func link(in folder: URL, to target: String) throws {
      try files.createDirectory(at: folder, withIntermediateDirectories: true)
      try files.createSymbolicLink(
        atPath: folder.appending(path: "shaar").path, withDestinationPath: target)
    }

    private func target(in folder: URL) -> String? {
      try? files.destinationOfSymbolicLink(atPath: folder.appending(path: "shaar").path)
    }

    // MARK: - Installing and removing

    @Test func lookingChangesNothing() {
      #expect(installer.state() == .notInstalled)
      #expect(!installer.canRemove)
      #expect(!files.fileExists(atPath: personal.path))
    }

    @Test func aFolderThatIsThereComesFirst() throws {
      try makeSystemFolder()
      try installer.install()
      #expect(installer.state() == .installed(at: system.appending(path: "shaar").path))
      #expect(target(in: system) == installer.tool.path)
      #expect(!files.fileExists(atPath: personal.path))
    }

    @Test func otherwiseThePersonalFolderIsCreated() throws {
      try installer.install()
      #expect(target(in: personal) == installer.tool.path)
      #expect(!files.fileExists(atPath: system.path))
      try installer.remove()
      #expect(installer.state() == .notInstalled)
      #expect(files.fileExists(atPath: personal.path))
      #expect(files.fileExists(atPath: installer.tool.path))
    }

    @Test func aLinkToAnotherCopyIsReplacedOnlyOnRequest() throws {
      let old = "/nowhere/Shaar.app/Contents/MacOS/shaar"
      try link(in: personal, to: old)
      let place = personal.appending(path: "shaar").path
      #expect(installer.state() == .otherCopy(at: place, tool: old))
      #expect(target(in: personal) == old)
      try installer.install()
      #expect(installer.state() == .installed(at: place))
    }

    // MARK: - What belongs to others

    @Test func aProgramWithThisNameStays() throws {
      try makeSystemFolder()
      let program = system.appending(path: "shaar")
      try Data("other".utf8).write(to: program)
      #expect(installer.state() == .taken(at: program.path))
      try installer.install()
      try installer.remove()
      #expect(try Data(contentsOf: program) == Data("other".utf8))
      #expect(!files.fileExists(atPath: personal.path))
    }

    @Test(arguments: [
      "/usr/bin/true", "Shaar.app/Contents/MacOS/shaar", "/tool/Contents/MacOS/shaar",
      "/Shaar.app/../x.app/Contents/MacOS/shaar", "/Shaar.app/Contents/MacOS/other",
    ])
    func aLinkOfSomebodyElseStays(to foreign: String) throws {
      try link(in: personal, to: foreign)
      #expect(installer.state() == .taken(at: personal.appending(path: "shaar").path))
      #expect(!installer.canRemove)
      try installer.install()
      try installer.remove()
      #expect(target(in: personal) == foreign)
    }

    @Test(arguments: ["com.arcusis.browser", "com.arcusis.browser.engine-preview"])
    func aCopyOfShaarIsRecognizedByItsIdentifier(identifier: String) throws {
      let old = try writeApp("Any name.app", identifier: identifier)
      try link(in: personal, to: old)
      #expect(
        installer.state() == .otherCopy(at: personal.appending(path: "shaar").path, tool: old))
      try installer.install()
      #expect(target(in: personal) == installer.tool.path)
    }

    /// Another app can have a program with this name too. Not even the name of the app helps.
    @Test(arguments: ["Gate.app", "Shaar Shell.app"])
    func aLinkIntoTheAppOfSomebodyElseStays(name: String) throws {
      let foreign = try writeApp(name, identifier: "com.example.gate")
      try link(in: personal, to: foreign)
      #expect(installer.state() == .taken(at: personal.appending(path: "shaar").path))
      try installer.remove()
      try installer.install()
      #expect(target(in: personal) == foreign)
    }

    @Test func anAppThatIsGoneIsOursOnlyWithANameOfShaar() throws {
      let foreign = "/nowhere/Gate.app/Contents/MacOS/shaar"
      try link(in: personal, to: foreign)
      try installer.remove()
      #expect(target(in: personal) == foreign)
    }

    @Test func anAppSignedByAnotherTeamIsNotOurs() {
      #expect(ShaarAppCopy.isOurs("OURTEAM", ourTeam: "OURTEAM"))
      #expect(ShaarAppCopy.isOurs(nil, ourTeam: "OURTEAM"))
      #expect(!ShaarAppCopy.isOurs("OTHER", ourTeam: "OURTEAM"))
      #expect(!ShaarAppCopy.isOurs("OTHER", ourTeam: nil))
    }

    /// An old link there does not make the folder any better.
    @Test func anOldLinkIsNotReplacedInAFolderThatEverybodyCanWriteTo() throws {
      try makeSystemFolder(0o777)
      try link(in: system, to: "/nowhere/Shaar.app/Contents/MacOS/shaar")
      try installer.install()
      #expect(target(in: system) == nil)
      #expect(installer.state() == .installed(at: personal.appending(path: "shaar").path))
    }

    @Test func aFolderThatEverybodyCanWriteToIsNotUsed() throws {
      try makeSystemFolder(0o777)
      try installer.install()
      #expect(target(in: system) == nil)
      #expect(target(in: personal) == installer.tool.path)
    }

    // MARK: - Folders of an administrator

    @Test func aLinkThatCannotBeRemovedDoesNotStopTheOthers() throws {
      let place = system.appending(path: "shaar").path
      for folder in [system, personal] { try link(in: folder, to: installer.tool.path) }
      try makeSystemFolder(0o555)
      #expect(throws: ShaarCommandInstaller.Failure.needsAdministrator(at: place)) {
        try installer.remove()
      }
      #expect(target(in: personal) == nil)
      #expect(!installer.canRemove)
    }

    /// The buttons could never work there, so the page says who can help and where.
    @Test func thePageSaysWhereAnAdministratorIsNeeded() throws {
      let old = "/nowhere/Shaar.app/Contents/MacOS/shaar"
      try link(in: system, to: old)
      try makeSystemFolder(0o555)
      let model = SettingsShaarCommandModel(installer: installer) { _ in }
      #expect(!model.canInstall && !model.canRemove)
      let place = system.appending(path: "shaar").path
      #expect(model.administratorText?.contains(place) == true)
      model.install()
      #expect(!model.changeFailed)
      #expect(target(in: system) == old && target(in: personal) == nil)
    }

    // MARK: - When it is not possible

    @Test func withoutTheToolNothingIsInstalled() throws {
      try files.removeItem(at: installer.tool)
      #expect(installer.state() == .toolMissing)
      try installer.install()
      #expect(target(in: personal) == nil)
    }

    @Test func aLinkStaysRemovableAfterTheToolIsGone() throws {
      try installer.install()
      try files.removeItem(at: app)
      #expect(installer.canRemove)
      try installer.remove()
      #expect(target(in: personal) == nil)
    }

    @Test func anAppInAPassingPlaceInstallsNothing() throws {
      let passing = ShaarCommandInstaller(
        app: app, folders: [system, personal], isInPassingPlace: true)
      #expect(passing.state() == .moveNeeded)
      try passing.install()
      #expect(target(in: personal) == nil)
    }

    @Test func passingPlacesAreRecognized() {
      let passing = [
        "/private/var/folders/ab/cd/T/AppTranslocation/1234/d/Shaar.app",
        "/Users/someone/AppTranslocation/1234/d/Shaar.app",
        "/Volumes/Shaar/Shaar.app", "/tmp/Shaar.app", "/private/tmp/Shaar.app",
      ]
      for path in passing {
        #expect(AppPlace.isPassing(URL(fileURLWithPath: path)), "\(path)")
      }
      for path in ["/Applications/Shaar.app", "/Users/someone/Applications/Shaar.app"] {
        #expect(!AppPlace.isPassing(URL(fileURLWithPath: path)), "\(path)")
      }
    }

    // MARK: - The page

    @Test func thePageOffersOnlyWhatIsPossible() throws {
      var copied: [String] = []
      let model = SettingsShaarCommandModel(installer: installer) { copied.append($0) }
      #expect(model.canInstall && !model.canRemove && !model.needsSearchPathLine)
      model.install()
      #expect(!model.canInstall && model.canRemove && model.needsSearchPathLine)
      model.copySetup()
      #expect(model.copied == .setup)
      model.remove()
      #expect(model.copied == nil)

      let setup = try #require(copied.first)
      let json = try JSONSerialization.jsonObject(with: Data(setup.utf8)) as? NSDictionary
      let tool: NSDictionary = ["command": installer.tool.path, "args": ["mcp"]]
      #expect(json == ["mcpServers": ["shaar": tool]])
    }

    /// Whoever made a link chose where it leads, and the page shows it.
    @Test func thePathOfALinkIsOneCleanLine() throws {
      let folder =
        "/nowhere/Installed.\nPart of Shaar\u{202E}/" + String(repeating: "a", count: 200)
      try link(in: personal, to: folder + "/Shaar.app/Contents/MacOS/shaar")
      let path = try #require(installer.state().path)
      #expect(!path.contains("\n") && !path.contains("\u{202E}"))
      #expect(path.hasSuffix("/Shaar.app/Contents/MacOS/shaar"))
    }

    /// The switch gives agents everything, so the page must say it before somebody turns it on.
    @Test func thePageSaysThatShaarDoesNotAsk() {
      #expect(SettingsAIAgentsPane.notice.contains { $0.text.contains("does not ask") })
      #expect(!SettingsShaarCommandRows.footer.contains("permission"))
    }

    @Test func aFailureIsShown() throws {
      // A file lies where the folder should be.
      try Data().write(to: root.appending(path: "home"))
      let model = SettingsShaarCommandModel(installer: installer) { _ in }
      model.install()
      #expect(model.changeFailed)
      #expect(model.state == .notInstalled)
    }

    @Test func withoutTheToolThereIsNoSetupToCopy() throws {
      try files.removeItem(at: installer.tool)
      let model = SettingsShaarCommandModel(installer: installer) { _ in
        Issue.record("Copied a setup that cannot work")
      }
      model.copySetup()
      #expect(!model.canCopySetup)
    }
  }
#endif
