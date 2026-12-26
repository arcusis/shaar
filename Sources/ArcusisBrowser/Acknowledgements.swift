// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore

struct Acknowledgements: Decodable {
  struct Component: Decodable {
    let name: String
    let text: String
  }

  let distribution: String
  let components: [Component]
  let chromium: [Component]

  static func load(_ url: URL, channel: DistributionChannel = .current) throws -> Self {
    let index = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    guard index.distribution == channel.rawValue, !index.components.isEmpty,
      index.components.contains(where: { $0.name == "Sparkle" }) == channel.includesUpdater,
      index.components.allSatisfy({ !$0.name.isEmpty && !$0.text.isEmpty }),
      index.chromium.allSatisfy({ !$0.name.isEmpty && !$0.text.isEmpty })
    else { throw CocoaError(.fileReadCorruptFile) }
    return index
  }
}

@MainActor
final class AcknowledgementsWindow: NSWindow, NSTableViewDataSource, NSTableViewDelegate,
  NSSearchFieldDelegate
{
  let search = NSSearchField()
  let table = NSTableView()
  let detail = NSTextView()
  private let components: [Acknowledgements.Component]
  private var results: [Acknowledgements.Component] = []

  init(index: Acknowledgements?) {
    components = (index?.components ?? []) + (index?.chromium ?? [])
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 880, height: 570),
      styleMask: [.titled, .resizable, .closable, .miniaturizable], backing: .buffered, defer: false
    )
    isReleasedWhenClosed = false
    title = ShellL10n.string("Acknowledgements")
    contentMinSize = NSSize(width: 610, height: 340)
    center()
    guard let contentView else { return }
    let rtl = BrowserLanguage.currentLaunchLanguage.isRightToLeft
    search.placeholderString = ShellL10n.string("Search components")
    search.setAccessibilityLabel(search.placeholderString)
    search.userInterfaceLayoutDirection = rtl ? .rightToLeft : .leftToRight
    search.delegate = self
    let column = NSTableColumn(identifier: .init("component"))
    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.headerView = nil
    table.style = .sourceList
    table.allowsEmptySelection = false
    table.dataSource = self
    table.delegate = self
    table.setAccessibilityLabel(ShellL10n.string("Components"))
    let list = NSScrollView()
    list.hasVerticalScroller = true
    list.documentView = table

    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    detail.isEditable = false
    detail.isSelectable = true
    detail.isRichText = false
    detail.isVerticallyResizable = true
    detail.autoresizingMask = [.width]
    detail.textContainer?.widthTracksTextView = true
    detail.textContainerInset = NSSize(width: 16, height: 16)
    detail.font = .preferredFont(forTextStyle: .body)
    scroll.documentView = detail
    for view in [search, list, scroll] {
      view.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(view)
    }
    NSLayoutConstraint.activate([
      search.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
      search.leftAnchor.constraint(equalTo: list.leftAnchor, constant: 10),
      search.rightAnchor.constraint(equalTo: list.rightAnchor, constant: -10),
      list.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 10),
      list.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      list.widthAnchor.constraint(equalToConstant: 260),
      scroll.topAnchor.constraint(equalTo: contentView.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      (rtl ? list : scroll).rightAnchor.constraint(equalTo: contentView.rightAnchor),
      (rtl ? scroll : list).leftAnchor.constraint(equalTo: contentView.leftAnchor),
      (rtl ? scroll : list).rightAnchor.constraint(equalTo: (rtl ? list : scroll).leftAnchor),
    ])
    initialFirstResponder = search
    search.nextKeyView = table
    table.nextKeyView = detail
    detail.nextKeyView = search
    filter()
  }

  func controlTextDidChange(_ notification: Notification) { filter() }

  private func filter() {
    let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    results =
      query.isEmpty ? components : components.filter { $0.name.localizedStandardContains(query) }
    table.reloadData()
    if !results.isEmpty {
      table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
      table.scrollRowToVisible(0)
    }
    displaySelection()
  }

  func numberOfRows(in tableView: NSTableView) -> Int { results.count }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView?
  {
    let label = NSTextField(labelWithString: results[row].name)
    label.lineBreakMode = .byTruncatingTail
    label.toolTip = label.stringValue
    return label
  }

  func tableViewSelectionDidChange(_ notification: Notification) { displaySelection() }

  private func displaySelection() {
    if results.indices.contains(table.selectedRow) {
      let component = results[table.selectedRow]
      detail.setAccessibilityLabel(component.name)
      let heading = component.name + "\n"
      detail.string =
        component.text.hasPrefix(heading) ? component.text : heading + "\n" + component.text
      detail.font = .preferredFont(forTextStyle: .body)
      detail.textStorage?.addAttribute(
        .font, value: NSFont.preferredFont(forTextStyle: .title2),
        range: NSRange(location: 0, length: component.name.utf16.count))
      detail.baseWritingDirection = .leftToRight
    } else {
      detail.setAccessibilityLabel(title)
      detail.string =
        components.isEmpty
        ? ShellL10n.string("The bundled notices could not be opened.")
        : ShellL10n.string("No matching components")
      detail.font = .preferredFont(forTextStyle: .body)
      detail.baseWritingDirection = .natural
    }
    detail.setSelectedRange(NSRange(location: 0, length: 0))
    detail.scrollToBeginningOfDocument(nil)
  }

  // NSTableView can consume Tab to navigate its cells. This list has just one column.
  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, event.keyCode == 48,
      event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
      let view = firstResponder === search.currentEditor() ? search : firstResponder as? NSView,
      view === search || view === table || view === detail,
      let next = event.modifierFlags.contains(.shift) ? view.previousKeyView : view.nextKeyView,
      makeFirstResponder(next)
    {
      return
    }
    super.sendEvent(event)
  }

  override func cancelOperation(_ sender: Any?) { close() }
}
