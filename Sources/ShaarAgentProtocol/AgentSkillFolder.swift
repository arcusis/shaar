// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The short file that tells an agent about Shaar. The guide itself comes from `shaar skills get`,
/// so it always fits the installed version.
package struct AgentSkillFolder {
  package enum Failure: Error, Equatable {
    /// Something of the user is there.
    case taken(URL)
  }

  /// Codex, Antigravity, Cursor and others read this folder. Claude Code reads only its own.
  let folder: URL
  let claudeLink: URL
  let tool: String

  package init(places: AIProgramPlaces, tool: String) {
    folder = places.home.appending(path: ".agents/skills/shaar")
    claudeLink = places.claudeFolder.appending(path: "skills/shaar")
    self.tool = tool
  }

  package var file: URL { folder.appending(path: "SKILL.md") }

  /// Claude Code cuts a longer description.
  static let longestDescription = 1_024
  static let description = """
    Work in Shaar, the browser of the user on this Mac. Open, read and use web pages in their own \
    tabs and profiles, with the logins that are there. Use it when the user speaks of their browser \
    or of an open tab, when a site needs their account, or when an application should be tried out \
    in a browser. Not for a public page or a download that a simpler tool can get.
    """

  /// Marks the file as ours.
  private static let mark = "<!-- Written by shaar setup skill -->"

  package var text: String {
    """
    ---
    name: shaar
    description: \(Self.description)
    ---
    \(Self.mark)

    Before the first use in a session, run this command and follow what it prints:

    ```sh
    "\(tool)" skills get
    ```

    The guide writes `shaar`. If that command is not found, use this full path in its place.
    """ + "\n"
  }

  // MARK: - Changes

  package func install() throws {
    guard isFreeOrOurs else { throw Failure.taken(folder) }
    guard linkIsFreeOrOurs else { throw Failure.taken(claudeLink) }
    let files = FileManager.default
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(text.utf8).write(to: file, options: .atomic)
    guard !leadsToOurs else { return }
    try files.createDirectory(
      at: claudeLink.deletingLastPathComponent(), withIntermediateDirectories: true)
    try files.createSymbolicLink(at: claudeLink, withDestinationURL: folder)
  }

  /// Leaves everything that Shaar did not write.
  package func remove() throws {
    if isLinked { try FileManager.default.removeItem(at: claudeLink) }
    guard isOurs else { return }
    try FileManager.default.removeItem(at: file)
    if contents(of: folder) == [] { try FileManager.default.removeItem(at: folder) }
  }

  // MARK: - What is there

  package var isInstalled: Bool { isOurs }
  /// Written by another version of Shaar, or by a copy in another place.
  package var isOutdated: Bool { isOurs && writtenText != text }

  private var writtenText: String? { try? String(contentsOf: file, encoding: .utf8) }
  private var isOurs: Bool { writtenText?.contains(Self.mark) ?? false }
  private var isFreeOrOurs: Bool { isOurs || !exists(folder) || contents(of: folder) == [] }
  private var linkIsFreeOrOurs: Bool { leadsToOurs || !exists(claudeLink) }

  /// The link that Shaar makes.
  private var isLinked: Bool { linkTarget == folder.path }

  /// Also if the user linked the two folders, or the folders around them.
  private var leadsToOurs: Bool {
    let parent = claudeLink.deletingLastPathComponent()
    let target = linkTarget.map { URL(filePath: $0, relativeTo: parent) }
    return Self.realPlace(target ?? claudeLink) == Self.realPlace(folder)
  }

  private var linkTarget: String? {
    try? FileManager.default.destinationOfSymbolicLink(atPath: claudeLink.path)
  }

  /// The folder itself may not be there yet, so only the way to it is followed.
  private static func realPlace(_ place: URL) -> String {
    let place = place.standardizedFileURL
    return place.deletingLastPathComponent().resolvingSymlinksInPath()
      .appending(path: place.lastPathComponent).path
  }

  private func exists(_ place: URL) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: place.path)) != nil
  }

  private func contents(of folder: URL) -> [String]? {
    try? FileManager.default.contentsOfDirectory(atPath: folder.path)
  }
}

extension AgentSkillFolder.Failure: CustomStringConvertible {
  package var description: String {
    switch self {
    case .taken(let place): "There is something else at \(place.path). Shaar left it as it is."
    }
  }
}
