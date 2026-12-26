// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import FoundationModels

struct SidebarTidyGroup: Equatable, Sendable {
  let topic: String
  let tabIDs: [UUID]
}

protocol SidebarTidyGrouping {
  func groups(for tabs: [BrowserTab]) async -> [SidebarTidyGroup]
}

struct SidebarSiteGrouping: SidebarTidyGrouping, Sendable {
  func groups(for tabs: [BrowserTab]) async -> [SidebarTidyGroup] {
    var groups: [String: [UUID]] = [:]
    for tab in tabs {
      let site: String
      if let host = tab.url.host()?.lowercased() {
        let shownHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        site = tab.url.port.map { "\(shownHost):\($0)" } ?? shownHost
      } else {
        site = ShellL10n.string("Other")
      }
      groups[site, default: []].append(tab.id)
    }
    return groups.keys.sorted().map { SidebarTidyGroup(topic: $0, tabIDs: groups[$0]!) }
  }
}

struct SidebarTopicGrouping: SidebarTidyGrouping, Sendable {
  static let maxPromptTabCount = 60
  static let maxTitleCharacters = 80
  static let maxHostCharacters = 64
  static let maxPromptCharacters = 6_000

  private static let promptHeader = """
    Group these browser tabs by topic. Return only a JSON array of objects with keys \
    "topic" (short string) and "indices" (array of integers). Include every index exactly once.
    """

  static func prompt(for tabs: [BrowserTab]) -> String? {
    guard !tabs.isEmpty, tabs.count <= maxPromptTabCount else { return nil }
    var result = promptHeader
    var totalLength = promptHeader.count
    result.reserveCapacity(min(maxPromptCharacters, totalLength + tabs.count * 64))
    for (index, tab) in tabs.enumerated() {
      let title = sanitizedField(tab.title, maxLength: maxTitleCharacters)
      let host = sanitizedField(tab.url.host() ?? "", maxLength: maxHostCharacters)
      let line = "\n\(index): \(title) (\(host))"
      let lineLength = line.count
      guard totalLength + lineLength <= maxPromptCharacters else { return nil }
      result.append(line)
      totalLength += lineLength
    }
    return result
  }

  func groups(for tabs: [BrowserTab]) async -> [SidebarTidyGroup] {
    let fallback = SidebarSiteGrouping()
    guard case .available = SystemLanguageModel.default.availability,
      let prompt = Self.prompt(for: tabs)
    else {
      return await fallback.groups(for: tabs)
    }
    do {
      let response = try await LanguageModelSession().respond(to: prompt)
      let data = Data(response.content.utf8)
      let proposed = try JSONDecoder().decode([Proposal].self, from: data)
      let indices = proposed.flatMap(\.indices)
      let normalized = proposed.map {
        (topic: $0.topic.trimmingCharacters(in: .whitespacesAndNewlines), indices: $0.indices)
      }
      guard indices.count == tabs.count, Set(indices) == Set(tabs.indices),
        normalized.allSatisfy({ !$0.topic.isEmpty && !$0.indices.isEmpty })
      else { return await fallback.groups(for: tabs) }
      return normalized.sorted {
        $0.topic.localizedStandardCompare($1.topic) == .orderedAscending
      }.map { SidebarTidyGroup(topic: $0.topic, tabIDs: $0.indices.map { tabs[$0].id }) }
    } catch {
      return await fallback.groups(for: tabs)
    }
  }

  private static func sanitizedField(_ raw: String, maxLength: Int) -> String {
    var result = ""
    var length = 0
    var pendingSpace = false
    for character in raw {
      let isSpaceOrControl =
        character.isWhitespace || character.isNewline
        || character.unicodeScalars.allSatisfy { $0.properties.generalCategory == .control }
      if isSpaceOrControl {
        if length > 0 { pendingSpace = true }
        continue
      }
      if pendingSpace {
        if length + 1 >= maxLength { break }
        result.append(" ")
        length += 1
        pendingSpace = false
      }
      if length >= maxLength { break }
      result.append(character)
      length += 1
    }
    return result
  }

  private struct Proposal: Decodable {
    let topic: String
    let indices: [Int]
  }
}

extension BrowserSession {
  /// Applies tidy groups to unpinned tabs in one atomic session mutation, preserving unpinned
  /// splits whose tabs move together into the same folder. Returns `true` if any folder was
  /// created or tab was moved.
  @discardableResult
  mutating func applyTidyGroups(_ groups: [SidebarTidyGroup], in spaceID: UUID) -> Bool {
    guard let space = spaces.first(where: { $0.id == spaceID }) else { return false }
    var todayIDs: Set<UUID> = []
    var tabsByID: [UUID: BrowserTab] = [:]
    tabsByID.reserveCapacity(space.tabs.count)
    var tabIDsByFolderID: [UUID: Set<UUID>] = [:]
    for tab in space.tabs {
      tabsByID[tab.id] = tab
      if !tab.isPinned { todayIDs.insert(tab.id) }
      if let folderID = tab.folderID { tabIDsByFolderID[folderID, default: []].insert(tab.id) }
    }
    let foldersByID = Dictionary(uniqueKeysWithValues: space.folders.map { ($0.id, $0) })

    let byTopic = Dictionary(grouping: groups) {
      $0.topic.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let combined = byTopic.map { topic, topicGroups -> SidebarTidyGroup in
      var seen: Set<UUID> = []
      let uniqueTabIDs = topicGroups.flatMap(\.tabIDs).filter { seen.insert($0).inserted }
      return SidebarTidyGroup(topic: topic, tabIDs: uniqueTabIDs)
    }.sorted { $0.topic.localizedStandardCompare($1.topic) == .orderedAscending }

    var handled: Set<UUID> = []
    var changed = false
    for group in combined where !group.topic.isEmpty && group.tabIDs.count > 1 {
      let ids = Set(group.tabIDs)
      guard ids.isSubset(of: todayIDs), ids.isDisjoint(with: handled) else { continue }
      if Self.tidyGroupIsCurrent(
        group, ids: ids, tabsByID: tabsByID, foldersByID: foldersByID,
        tabIDsByFolderID: tabIDsByFolderID)
      {
        handled.formUnion(ids)
        continue
      }
      guard let folder = addFolder(name: group.topic, in: spaceID, section: .today) else {
        continue
      }
      guard
        moveTabs(
          group.tabIDs,
          to: TabDestination(space: spaceID, isPinned: false, folder: .inside(folder)))
      else {
        removeFolder(folder, in: spaceID)
        continue
      }
      handled.formUnion(ids)
      changed = true
    }
    return changed
  }

  private static func tidyGroupIsCurrent(
    _ group: SidebarTidyGroup, ids: Set<UUID>, tabsByID: [UUID: BrowserTab],
    foldersByID: [UUID: BrowserFolder], tabIDsByFolderID: [UUID: Set<UUID>]
  ) -> Bool {
    guard let first = group.tabIDs.first,
      let folderID = tabsByID[first]?.folderID,
      let folder = foldersByID[folderID], !folder.isPinned,
      folder.name == group.topic
    else { return false }
    return tabIDsByFolderID[folderID] == ids
  }
}
