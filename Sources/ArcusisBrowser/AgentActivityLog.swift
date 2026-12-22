// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Foundation
  import ShaarAgentProtocol
  import Synchronization

  /// What agents did, for the user to read in Settings.
  ///
  /// It says which sites an agent visited, so it is part of the history of a profile: whoever
  /// clears the history or deletes the profile has to call `remove(profileID:)`.
  ///
  /// Every action is one line of JSON. There are two files, so that the older half can be dropped
  /// without writing the newer one again.
  final class AgentActivityLog: Sendable {
    static let filename = "activity.jsonl"
    static let olderFilename = "activity.1.jsonl"
    private static let endOfLine: UInt8 = 0x0A

    private let folder: URL
    private let maxFileBytes: Int
    private let turn = Mutex(())
    /// One entry can make a file a little too large, but not this much.
    private var maxReadBytes: Int { 4 * maxFileBytes }

    init(folder: URL, maxFileBytes: Int = 2 * 1024 * 1024) {
      self.folder = folder
      self.maxFileBytes = maxFileBytes
    }

    func append(_ record: AgentActivityRecord) throws {
      let line = try Self.line(for: Self.withoutPrivateFacts(record))
      try turn.withLock { _ in
        let folder = try AgentPrivateFolder(at: folder)
        if let file = try open(Self.filename, in: folder),
          Int(try file.seekToEnd()) + line.count > maxFileBytes
        {
          try folder.rename(Self.filename, to: Self.olderFilename)
        }
        let file = try folder.openForAppending(Self.filename, maxBytes: maxReadBytes)
        // A crash can leave half a line. It must not swallow the next one.
        let isWhole = try endsWithWholeLine(file)
        try file.write(contentsOf: isWhole ? line : [Self.endOfLine] + line)
      }
    }

    /// The oldest first.
    func records(profileID: UUID? = nil, limit: Int = .max) throws -> [AgentActivityRecord] {
      try turn.withLock { _ in
        guard let folder = try AgentPrivateFolder(ifPresentAt: folder) else { return [] }
        let all = try [Self.olderFilename, Self.filename].flatMap {
          Self.records(in: try lines(of: $0, in: folder))
        }
        return all.filter { profileID == nil || $0.profileID == profileID }.suffix(max(0, limit))
      }
    }

    func remove(profileID: UUID) throws {
      try turn.withLock { _ in
        guard let folder = try AgentPrivateFolder(ifPresentAt: folder) else { return }
        for name in [Self.olderFilename, Self.filename] {
          // It could hold entries that an earlier attempt wanted to keep.
          try folder.remove(folder.draft(of: name))
          let lines = try lines(of: name, in: folder)
          // Nobody can say whose a line is that cannot be read. So it goes too.
          let kept = Self.records(in: lines).filter { $0.profileID != profileID }
          guard kept.count < lines.count else { continue }
          try folder.replace(name, with: kept.map(Self.line).reduce(Data(), +))
        }
      }
    }

    /// Also the way out if somebody put something else in the place of a file. A link is removed,
    /// not what it leads to.
    func clear() throws {
      try turn.withLock { _ in
        guard let folder = try AgentPrivateFolder(ifPresentAt: folder) else { return }
        for name in [Self.filename, Self.olderFilename].flatMap({ [$0, folder.draft(of: $0)] }) {
          try folder.remove(name)
        }
      }
    }

    /// Reading, clearing and removing fail until somebody moves it away. The log does not delete a
    /// folder with something in it.
    var folderInTheWay: URL? {
      guard let place = try? AgentPrivateFolder(ifPresentAt: folder) else { return nil }
      return [Self.filename, Self.olderFilename].flatMap { [$0, place.draft(of: $0)] }
        .map { folder.appendingPathComponent($0, isDirectory: false) }
        .first { file in
          var facts = stat()
          return lstat(file.path, &facts) == 0 && facts.st_mode & S_IFMT == S_IFDIR
        }
    }

    // MARK: - Lines

    /// Only the site is kept, never the address. An agent must not learn that a profile exists
    /// that it may not use, and nobody should learn of a private window from this file. So these
    /// look the same as a profile that does not exist.
    private static func withoutPrivateFacts(_ record: AgentActivityRecord) -> AgentActivityRecord {
      let hidden: [AgentErrorCode?] = [.profileDisabled, .privateWindowRefused, .profileNotFound]
      let isHidden = hidden.contains(record.errorCode)
      return AgentActivityRecord(
        id: record.id, timestamp: record.timestamp, agentID: record.agentID,
        agentDisplayName: record.agentDisplayName, trustTier: record.trustTier,
        profileID: isHidden ? nil : record.profileID, action: record.action,
        originHost: isHidden ? nil : record.originHost.flatMap(site),
        outcome: record.outcome, errorCode: isHidden ? .profileNotFound : record.errorCode,
        durationMs: record.durationMs)
    }

    private static func site(_ address: String) -> String? {
      AgentActivityRecord.sanitizedOriginHost(
        from: address.contains("://") ? address : "https://\(address)")
    }

    private static func line(for record: AgentActivityRecord) throws -> Data {
      let encoder = JSONEncoder()
      encoder.outputFormatting = .sortedKeys
      return try encoder.encode(record) + [endOfLine]
    }

    private func lines(of name: String, in folder: AgentPrivateFolder) throws -> [Data] {
      try (open(name, in: folder)?.readToEnd() ?? Data()).split(separator: Self.endOfLine)
    }

    /// A line that cannot be read is left out.
    private static func records(in lines: [Data]) -> [AgentActivityRecord] {
      let decoder = JSONDecoder()
      return lines.compactMap { try? decoder.decode(AgentActivityRecord.self, from: $0) }
    }

    private func open(_ name: String, in folder: AgentPrivateFolder) throws -> FileHandle? {
      try folder.openForReading(name, maxBytes: maxReadBytes)
    }

    private func endsWithWholeLine(_ file: FileHandle) throws -> Bool {
      let end = try file.seekToEnd()
      guard end > 0 else { return true }
      try file.seek(toOffset: end - 1)
      return try file.read(upToCount: 1)?.first == Self.endOfLine
    }
  }
#endif
