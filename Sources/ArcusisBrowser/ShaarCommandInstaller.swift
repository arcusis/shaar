// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Foundation

  /// Makes the tool inside the app available in a terminal as `shaar`.
  ///
  /// It only sets a link to the tool. It never asks for an administrator, changes no settings of a
  /// shell, and leaves everything alone that is not such a link.
  struct ShaarCommandInstaller {
    enum State: Equatable {
      /// This copy of Shaar does not contain the tool.
      case toolMissing
      /// The app runs from a place that will be gone, so a link to it would soon lead nowhere.
      case moveNeeded
      case notInstalled
      case installed(at: String)
      /// The link leads to another copy of Shaar.
      case otherCopy(at: String, tool: String)
      /// Something else has the name. It stays as it is.
      case taken(at: String)
    }

    enum Failure: Error, Equatable {
      case noFolder
      /// This account may not change the folder of the link.
      case needsAdministrator(at: String)
      case failed(errno: Int32)
    }

    private enum Entry: Equatable {
      case nothing
      case link(to: String)
      case somethingElse
    }

    static let name = "shaar"

    /// Folders where terminals look for commands. Only the last one is created if it is missing.
    let folders: [URL]
    let tool: URL
    private let isInPassingPlace: Bool
    private let ourTeam: String?

    init(
      app: URL = Bundle.main.bundleURL,
      home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
      self.init(
        app: app,
        folders: [
          URL(fileURLWithPath: "/usr/local/bin"), URL(fileURLWithPath: "/opt/homebrew/bin"),
          home.appending(path: ".local/bin"),
        ],
        isInPassingPlace: Self.isPassingPlace(app),
        ourTeam: AgentPeerVerifier.currentProcessTeamID())
    }

    init(app: URL, folders: [URL], isInPassingPlace: Bool, ourTeam: String? = nil) {
      self.folders = folders
      self.ourTeam = ourTeam
      self.isInPassingPlace = isInPassingPlace
      tool = app.standardizedFileURL.appending(path: "Contents/MacOS/\(Self.name)")
    }

    /// macOS starts an app that was just downloaded from a copy that it deletes later. A disk image
    /// and a temporary folder do not stay either.
    static func isPassingPlace(_ app: URL) -> Bool {
      let paths = [app.standardizedFileURL.path, app.resolvingSymlinksInPath().path].map {
        ($0.hasPrefix("/private/") ? String($0.dropFirst("/private".count)) : $0).lowercased()
      }
      let beginnings = ["/volumes/", "/tmp/", "/var/tmp/", "/var/folders/"]
      return paths.contains { path in
        path.contains("/apptranslocation/") || beginnings.contains(where: path.hasPrefix)
      }
    }

    // MARK: - What is there

    func state() -> State {
      guard !isInPassingPlace else { return .moveNeeded }
      guard isTool(tool) else { return .toolMissing }
      let entries = links.map { ($0, entry(at: $0)) }
      // A terminal could find the other command first.
      if let (place, _) = entries.first(where: { !isFree($0.1) && !isOurs($0.1) }) {
        return .taken(at: place.path)
      }
      for case (let place, .link(let other)) in entries where other != tool.path {
        return .otherCopy(at: place.path, tool: other)
      }
      let ours = entries.first { !isFree($0.1) }
      return ours.map { .installed(at: $0.0.path) } ?? .notInstalled
    }

    /// Also when the app was moved or the tool is gone.
    var canRemove: Bool { ourLinks.contains(where: mayChange) }

    var canInstall: Bool {
      switch state() {
      case .notInstalled: true
      case .otherCopy: linkOfAdministrator == nil
      case .toolMissing, .moveNeeded, .installed, .taken: false
      }
    }

    /// One of our links in a folder that this account may not change.
    var linkOfAdministrator: String? { ourLinks.first { !mayChange($0) }?.path }

    // MARK: - Changes

    func install() throws {
      guard canInstall else { return }
      let folder = try folderForInstalling()
      try remove()
      try link(at: folder.appending(path: Self.name))
    }

    /// A link that cannot be removed does not stop the others. The first failure is reported.
    func remove() throws {
      var failure: (any Error)?
      for place in ourLinks {
        do { try removeOurLink(at: place) } catch { failure = failure ?? error }
      }
      if let failure { throw failure }
    }

    /// Fails if something appeared there meanwhile, instead of writing over it.
    private func link(at place: URL) throws {
      guard symlink(tool.path, place.path) == 0 else { throw Failure.failed(errno: errno) }
    }

    private func removeOurLink(at place: URL) throws {
      guard mayChange(place) else { throw Failure.needsAdministrator(at: place.path) }
      guard unlink(place.path) == 0 else { throw Failure.failed(errno: errno) }
    }

    private func folderForInstalling() throws -> URL {
      if let folder = folders.first(where: isSafeFolder) { return folder }
      guard let last = folders.last else { throw Failure.noFolder }
      try FileManager.default.createDirectory(at: last, withIntermediateDirectories: true)
      guard isSafeFolder(last) else { throw Failure.noFolder }
      return last
    }

    // MARK: - Files

    private var links: [URL] { folders.map { $0.appending(path: Self.name) } }
    private var ourLinks: [URL] { links.filter { isOurs(entry(at: $0)) } }

    private func mayChange(_ place: URL) -> Bool {
      access(place.deletingLastPathComponent().path, W_OK) == 0
    }

    private func entry(at place: URL) -> Entry {
      var facts = stat()
      guard lstat(place.path, &facts) == 0 else {
        return errno == ENOENT || errno == ENOTDIR ? .nothing : .somethingElse
      }
      guard facts.st_mode & S_IFMT == S_IFLNK,
        let target = try? FileManager.default.destinationOfSymbolicLink(atPath: place.path)
      else { return .somethingElse }
      return .link(to: target)
    }

    private func isFree(_ entry: Entry) -> Bool { entry == .nothing }

    /// A link to the tool in any copy of Shaar, also one that is not there any more.
    private func isOurs(_ entry: Entry) -> Bool {
      guard case .link(let target) = entry else { return false }
      return target == tool.path
        || Self.leadsIntoApp(target)
          && ShaarAppCopy.isCopy(
            URL(fileURLWithPath: target).deletingLastPathComponent().deletingLastPathComponent()
              .deletingLastPathComponent(), ourTeam: ourTeam)
    }

    private static func leadsIntoApp(_ target: String) -> Bool {
      guard target.hasPrefix("/") else { return false }
      let parts = target.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
      return parts.suffix(3) == ["Contents", "MacOS", name[...]]
        && parts.dropLast(3).last?.hasSuffix(".app") == true
        && !parts.contains("..") && !parts.contains(".")
    }

    private func isTool(_ file: URL) -> Bool {
      var facts = stat()
      return lstat(file.path, &facts) == 0 && facts.st_mode & S_IFMT == S_IFREG
        && access(file.path, X_OK) == 0
    }

    /// In a folder that everybody can write to, another user could put a program under our name.
    private func isSafeFolder(_ folder: URL) -> Bool {
      var facts = stat()
      return stat(folder.path, &facts) == 0 && facts.st_mode & S_IFMT == S_IFDIR
        && facts.st_mode & S_IWOTH == 0 && [0, geteuid()].contains(facts.st_uid)
        && access(folder.path, W_OK) == 0
    }
  }

  extension ShaarCommandInstaller {
    /// Terminals of macOS do not look into `~/.local/bin` on their own.
    static let searchPathLine = #"export PATH="$HOME/.local/bin:$PATH""#

    /// What an AI app needs to start the tool. It names the tool itself, so it works without the
    /// command.
    func setupForAIApps() throws -> String {
      struct Setup: Encodable {
        struct Server: Encodable {
          let command: String
          let args: [String]
        }
        let mcpServers: [String: Server]
      }
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      let setup = Setup(mcpServers: [Self.name: .init(command: tool.path, args: ["mcp"])])
      return String(decoding: try encoder.encode(setup), as: UTF8.self)
    }
  }
#endif
