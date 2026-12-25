// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Reads the file in which Chrome and Edge note what happens to their tabs. It is a list of changes:
/// only what the last changes leave is open. A change that is unknown or broken is passed over.
struct ChromiumSessionReader {
  /// The kinds of changes that matter here, with the numbers of the file.
  private enum Change: UInt8 {
    case tabWindow = 0
    case tabIndex = 2
    case pagesRemovedFromEnd = 5
    case page = 6
    case selectedPage = 7
    case windowKind = 9
    case pagesRemovedFromStart = 11
    case pinned = 12
    case tabClosed = 16
    case windowClosed = 17
    case pagesRemoved = 24
    case tabGroup = 25
    case groupName = 27
  }

  private struct Page {
    let address: String
    let title: String
  }

  private struct Tab {
    var window: Int32?
    var index: Int32 = 0
    var pages: [Int32: Page] = [:]
    var selectedPage: Int32 = 0
    var isPinned = false
    var group: String?

    /// The page in front, or the nearest one that the file still has.
    var page: Page? {
      if let page = pages[selectedPage] { return page }
      let next = pages.keys.filter { $0 > selectedPage }.min()
      return (next ?? pages.keys.max()).flatMap { pages[$0] }
    }

    mutating func removePages(from start: Int32, count: Int32) {
      guard start >= 0, count > 0 else { return }
      let end = Int64(start) + Int64(count)
      var kept: [Int32: Page] = [:]
      for (index, page) in pages where index < start || Int64(index) >= end {
        kept[index < start ? index : index - count] = page
      }
      pages = kept
      if Int64(selectedPage) >= end {
        selectedPage -= count
      } else if selectedPage >= start {
        selectedPage = start - 1
      }
    }
  }

  private static let signature: UInt32 = 0x5353_4E53
  /// The other version is encrypted with a key that belongs to the browser.
  private static let readableVersion: Int32 = 3
  private static let ordinaryWindow: Int32 = 0
  /// Far more than a browser keeps for one tab, and few enough to stay quick with any file.
  private static let maximumPages = 1_000

  private var tabs: [Int32: Tab] = [:]
  private var windowKinds: [Int32: Int32] = [:]
  private var groupNames: [String: String] = [:]

  static func read(_ data: Data) throws -> ForeignTabs {
    var file = ForeignBytes(data)
    guard file.number(UInt32.self) == signature, file.number(Int32.self) == readableVersion else {
      throw BrowserImport.ImportError.unsupported
    }
    var reader = ChromiumSessionReader()
    while let size = file.number(UInt16.self), size > 0, let kind = file.number(UInt8.self),
      let content = file.bytes(Int(size) - 1)
    {
      if let change = Change(rawValue: kind) { reader.apply(change, ForeignBytes(content)) }
    }
    return reader.openTabs()
  }

  private mutating func apply(_ change: Change, _ content: ForeignBytes) {
    var content = content
    switch change {
    case .page: addPage(content)
    case .groupName: nameGroup(content)
    case .tabWindow:
      guard let window = content.number(Int32.self), let tab = content.number(Int32.self) else {
        return
      }
      tabs[tab, default: Tab()].window = window
    case .windowKind:
      guard let window = content.number(Int32.self), let kind = content.number(Int32.self) else {
        return
      }
      windowKinds[window] = kind
    case .tabClosed:
      if let tab = content.number(Int32.self) { tabs[tab] = nil }
    case .windowClosed:
      if let window = content.number(Int32.self) { windowKinds[window] = nil }
    case .tabIndex: changeTab(content) { tab, value, _ in tab.index = value }
    case .selectedPage: changeTab(content) { tab, value, _ in tab.selectedPage = value }
    // The state is the first byte; the others fill up.
    case .pinned: changeTab(content) { tab, value, _ in tab.isPinned = value & 0xFF != 0 }
    case .pagesRemovedFromEnd:
      changeTab(content) { tab, value, _ in tab.pages = tab.pages.filter { $0.key < value } }
    case .pagesRemovedFromStart:
      changeTab(content) { tab, value, _ in tab.removePages(from: 0, count: value) }
    case .pagesRemoved:
      changeTab(content) { tab, value, rest in
        if let count = rest.number(Int32.self) { tab.removePages(from: value, count: count) }
      }
    // Here the value fills up, and the identity of the group follows.
    case .tabGroup: changeTab(content) { tab, _, rest in tab.group = Self.group(&rest) }
    }
  }

  /// Most changes name a tab and a value.
  private mutating func changeTab(
    _ content: ForeignBytes, _ change: (inout Tab, Int32, inout ForeignBytes) -> Void
  ) {
    var content = content
    guard let id = content.number(Int32.self), let value = content.number(Int32.self) else {
      return
    }
    change(&tabs[id, default: Tab()], value, &content)
  }

  /// The two halves of the identity, and whether there is a group at all.
  private static func group(_ content: inout ForeignBytes) -> String? {
    guard let high = content.number(UInt64.self), let low = content.number(UInt64.self),
      let hasGroup = content.number(UInt8.self), hasGroup != 0
    else { return nil }
    return groupID(high, low)
  }

  private static func groupID(_ high: UInt64, _ low: UInt64) -> String { "\(high)-\(low)" }

  private mutating func addPage(_ content: ForeignBytes) {
    var content = content
    guard content.bytes(4) != nil, let id = content.number(Int32.self),
      let index = content.number(Int32.self), let address = content.text(),
      let title = content.wideText()
    else { return }
    var tab = tabs[id, default: Tab()]
    guard tab.pages[index] != nil || tab.pages.count < Self.maximumPages else { return }
    tab.pages[index] = Page(address: address, title: title)
    tabs[id] = tab
  }

  private mutating func nameGroup(_ content: ForeignBytes) {
    var content = content
    guard content.bytes(4) != nil, let high = content.number(UInt64.self),
      let low = content.number(UInt64.self), let name = content.wideText()
    else { return }
    groupNames[Self.groupID(high, low)] = name
  }

  /// Windows in the order in which they were opened. Popups and windows of web apps stay out.
  private func openTabs() -> ForeignTabs {
    let open = tabs.compactMap { id, tab -> (window: Int32, id: Int32, tab: Tab, page: Page)? in
      guard let window = tab.window, windowKinds[window] == Self.ordinaryWindow, let page = tab.page
      else { return nil }
      return (window, id, tab, page)
    }
    let sorted = open.sorted {
      ($0.window, $0.tab.index, $0.id) < ($1.window, $1.tab.index, $1.id)
    }
    return ForeignTabs(
      tabs: sorted.map {
        ForeignTabs.Tab(
          address: $0.page.address, title: $0.page.title, isPinned: $0.tab.isPinned,
          group: $0.tab.group)
      }, groupNames: groupNames)
  }
}
