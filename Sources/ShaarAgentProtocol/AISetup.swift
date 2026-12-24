// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Connects an AI program to Shaar and takes it back again.
package struct AISetup {
  package enum Failure: Error, Equatable {
    case programNotFound(String)
    case commandFailed(String, output: String)
    /// Not JSON, or written in a way that Shaar does not understand. It stays as it is.
    case settingsNotReadable(URL)
    /// The settings are a link to a file that is missing, for example on a disk that is not there.
    case linkLeadsNowhere(URL)
    /// For example a link into a folder that only another user may change.
    case settingsNotWritable(URL)
  }

  /// Ends with the exit code and what the program wrote.
  package typealias Run = (_ program: URL, _ arguments: [String], _ searchPath: String) throws -> (
    code: Int32, output: String
  )

  private let places: AIProgramPlaces
  private let run: Run
  private let pathOfShell: () -> String?

  /// - Parameter pathOfShell: where else to look for a program that is in none of the usual folders.
  package init(
    places: AIProgramPlaces, run: @escaping Run = { try AISetupProcess.run($0, $1, $2) },
    pathOfShell: @escaping () -> String? = { nil }
  ) {
    self.places = places
    self.run = run
    self.pathOfShell = pathOfShell
  }

  /// Looks for every program and at every settings file before the first step changes something.
  package func apply(_ steps: [AISetupStep]) throws {
    for step in steps {
      if let (file, _) = try change(step, isFirstLook: true) { try checkWritable(file) }
    }
    let places = try placesWithPrograms(for: steps)
    for step in steps {
      if case .run(let command, let mayFail) = step {
        try runCommand(command, mayFail: mayFail, in: places)
      }
      if let (file, data) = try change(step, isFirstLook: false) { try replace(file, with: data) }
    }
  }

  // MARK: - Commands of the programs

  /// Asks the shell once, and only if a program is not found without it.
  private func placesWithPrograms(for steps: [AISetupStep]) throws -> AIProgramPlaces {
    let programs = steps.compactMap {
      if case .run(let command, _) = $0 { command.first } else { nil }
    }
    guard programs.contains(where: { places.executable($0) == nil }) else { return places }
    let path = pathOfShell() ?? places.searchPath
    let wider = AIProgramPlaces(
      home: places.home, environment: places.environment.merging(["PATH": path]) { $1 },
      root: places.root)
    if let missing = programs.first(where: { wider.executable($0) == nil }) {
      throw Failure.programNotFound(missing)
    }
    return wider
  }

  private func runCommand(
    _ command: [String], mayFail: Bool, in places: AIProgramPlaces
  ) throws {
    guard let name = command.first else { return }
    guard let program = places.executable(name) else { throw Failure.programNotFound(name) }
    let end = try run(program, Array(command.dropFirst()), places.searchPath)
    guard end.code == 0 || mayFail else {
      throw Failure.commandFailed(command.joined(separator: " "), output: end.output)
    }
  }

  // MARK: - Settings files

  /// What the step writes, or `nil` if it changes no file.
  private func change(_ step: AISetupStep, isFirstLook: Bool) throws -> (URL, Data)? {
    switch step {
    case .run: return nil
    case .set(let value, let path, let file):
      return try edit(file) { try $0.set(value, at: path) }
    case .add(let item, let path, let file):
      return try edit(file) { try $0.add(item, toListAt: path) }
    case .remove(let path, let file):
      return isThere(file) ? try edit(file) { try $0.remove(at: path) } : nil
    case .removeItem(let item, let path, let file, let keepsList):
      guard isThere(file) else { return nil }
      return try edit(file) { try $0.remove(item, fromListAt: path, keepsList: keepsList) }
    case .approveInCodex(let isApproved, let file):
      // At the first look, Codex may not have made the file or the entry yet.
      if isFirstLook, try !isThereOrFree(file) { return nil }
      guard var settings = CodexSettings(contentsOf: file) else {
        throw Failure.settingsNotReadable(file)
      }
      guard isFirstLook || settings.hasServer else {
        throw Failure.commandFailed(
          "codex mcp add \(AIProgramPlaces.server)", output: "\(file.path) has no entry for Shaar.")
      }
      settings.setApproval(isApproved)
      return (file, Data(settings.text.utf8))
    }
  }

  private func edit(
    _ file: URL, _ change: (inout JSONTextEdit) throws -> Void
  ) throws -> (URL, Data)? {
    let before = try isThereOrFree(file) ? Data(contentsOf: file) : nil
    do {
      var text = try JSONTextEdit(before)
      try change(&text)
      // Reads the result once more, so that a mistake here never reaches the file.
      let after = try JSONTextEdit(text.data).data
      return after == before ? nil : (file, after)
    } catch is JSONTextEdit.Failure {
      throw Failure.settingsNotReadable(file)
    }
  }

  private func isThere(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }

  /// `false` if a new file can be made there. Fails for a link to a file that is missing.
  private func isThereOrFree(_ file: URL) throws -> Bool {
    if isThere(file) { return true }
    guard (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) == nil else {
      throw Failure.linkLeadsNowhere(file)
    }
    return false
  }

  /// A new version of the file is put in the place of the old one, so its folder counts too.
  private func checkWritable(_ file: URL) throws {
    let files = FileManager.default
    let place = file.resolvingSymlinksInPath()
    var folder = place.deletingLastPathComponent()
    while !isThere(folder), folder.path != "/" { folder.deleteLastPathComponent() }
    let needed = isThere(place) ? [folder, place] : [folder]
    guard needed.allSatisfy({ files.isWritableFile(atPath: $0.path) }) else {
      throw Failure.settingsNotWritable(file)
    }
  }

  /// Keeps a link to a file that is somewhere else, and the permissions of the file.
  private func replace(_ file: URL, with data: Data) throws {
    let files = FileManager.default
    let place = file.resolvingSymlinksInPath()
    let rights = try? files.attributesOfItem(atPath: place.path)[.posixPermissions]
    try files.createDirectory(
      at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: place, options: .atomic)
    try files.setAttributes([.posixPermissions: rights ?? 0o600], ofItemAtPath: place.path)
  }
}

extension AIProgramPlaces {
  /// An app that was not started from a terminal has only the folders of the system.
  var searchPath: String {
    let known =
      Self.personalFolders.map { home.appending(path: $0) }
      + Self.commonFolders.map { root.appending(path: $0) }
    let folders = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
    return (folders + known.map(\.path)).joined(separator: ":")
  }

  func executable(_ name: String) -> URL? {
    searchPath.split(separator: ":").lazy
      .filter { $0.hasPrefix("/") }
      .map { URL(fileURLWithPath: String($0)).appending(path: name) }
      .first { FileManager.default.isExecutableFile(atPath: $0.path) }
  }

  /// The last four belong to pnpm (older and newer), bun and volta. nvm has no fixed folder.
  private static let personalFolders = [
    ".local/bin", ".claude/local", "Library/pnpm", "Library/pnpm/bin", ".bun/bin", ".volta/bin",
  ]

  /// The last one is the command that comes with the ChatGPT app.
  private static let commonFolders = [
    "opt/homebrew/bin", "usr/local/bin", "usr/bin", "bin",
    "Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS",
  ]
}

extension AISetup.Failure {
  /// These are found before the first step.
  package var changedNothing: Bool {
    switch self {
    case .programNotFound, .settingsNotReadable, .linkLeadsNowhere, .settingsNotWritable: true
    case .commandFailed: false
    }
  }

  static let longestWords = 200

  /// What the command wrote, short enough for one line of a page and without colours.
  package static func short(_ output: String) -> String {
    let plain = output.replacing(/\u{1B}\[[0-9;]*[A-Za-z]/, with: "")
    let words = plain.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return words.count > longestWords ? words.prefix(longestWords) + "…" : words
  }
}

extension AISetup.Failure: CustomStringConvertible {
  package var description: String {
    switch self {
    case .programNotFound(let name): "The command '\(name)' was not found on this Mac."
    case .commandFailed(let command, let output): "This did not work: \(command)\n\(output)"
    case .settingsNotReadable(let file):
      "Shaar cannot read \(file.path) and left it as it is."
    case .linkLeadsNowhere(let file):
      "\(file.path) is a link to a file that is missing. Shaar left it as it is."
    case .settingsNotWritable(let file):
      "You do not have permission to change \(file.path). Shaar left it as it is."
    }
  }
}

package enum AISetupProcess {
  static let longestRun: TimeInterval = 30
  static let longestQuestion: TimeInterval = 5

  /// The folders in which the shell of the user looks for commands. An app does not know them, and
  /// some people have their AI programs only there. `nil` if the shell does not say it in time.
  ///
  /// Not for the tool: a shell like this one would take the terminal away from it.
  package static func pathOfShell() -> String? {
    let shell = getpwuid(getuid()).map { String(cString: $0.pointee.pw_shell) }
    return pathOfShell(URL(fileURLWithPath: shell ?? "/bin/zsh"))
  }

  static func pathOfShell(_ shell: URL, limit: TimeInterval = longestQuestion) -> String? {
    let question = ["-l", "-i", "-c", "/usr/bin/printenv PATH"]
    guard let end = try? run(shell, question, "/usr/bin:/bin:/usr/sbin:/sbin", limit: limit),
      end.code == 0
    else { return nil }
    // The files of the shell can write something of their own before it.
    return end.output.split(separator: "\n").last.map(String.init)
  }

  /// Waits for the command itself, not for something that it left running. What it writes goes to a
  /// file, because the end of a pipe comes only when everybody has let go of it.
  static func run(
    _ program: URL, _ arguments: [String], _ searchPath: String, limit: TimeInterval = longestRun
  ) throws -> (code: Int32, output: String) {
    let written = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data().write(to: written, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: written) }
    let output = try FileHandle(forWritingTo: written)
    defer { try? output.close() }
    let process = Process()
    process.executableURL = program
    process.arguments = arguments
    process.environment = ProcessInfo.processInfo.environment.merging(["PATH": searchPath]) { $1 }
    // Some of these programs also look for settings in the folder where they are started.
    process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = output
    process.standardError = output
    let hasEnded = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in hasEnded.signal() }
    try process.run()
    let isInTime = hasEnded.wait(timeout: .now() + limit) == .success
    if !isInTime { kill(process.processIdentifier, SIGKILL) }
    let text = (try? Data(contentsOf: written)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    guard isInTime else { return (-1, text + "It did not end in \(Int(limit)) seconds.") }
    return (process.terminationStatus, text)
  }
}
