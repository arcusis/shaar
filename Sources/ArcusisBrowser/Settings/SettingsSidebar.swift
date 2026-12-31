// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI

/// The pages, or what the search found. A system list, so the arrow keys, VoiceOver and Hebrew work
/// as in every other sidebar of macOS.
struct SettingsSidebar: View {
  let navigation: SettingsNavigationModel
  let results: [SettingsSearchRegistry.Entry]

  var body: some View {
    Group {
      if navigation.isSearching { found } else { pages }
    }
    .listStyle(.sidebar)
    .background {
      SidebarListFocusBridge()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    .task(id: navigation.query) { await speakResults() }
  }

  private var pages: some View {
    List(
      selection: Binding(
        get: { Optional(navigation.section) },
        set: { if let section = $0 { navigation.show(section) } })
    ) {
      ForEach(BrowserSettingsSection.Group.allCases) { group in
        Section {
          ForEach(group.sections, content: row)
        } header: {
          if let title = group.title { Text(title) }
        }
      }
    }
  }

  private func row(_ section: BrowserSettingsSection) -> some View {
    Label {
      Text(section.title)
    } icon: {
      SettingsSectionBadge(section: section)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(section.title)
    .accessibilityAddTraits(navigation.section == section ? .isSelected : [])
    .accessibilityIdentifier("settings.section.\(section.rawValue)")
    .tag(section)
  }

  @ViewBuilder
  private var found: some View {
    if results.isEmpty {
      ContentUnavailableView.search(text: navigation.query)
    } else {
      List(
        selection: Binding(
          get: { navigation.destination?.row },
          set: { if let row = $0 { navigation.show(row) } })
      ) {
        ForEach(results, content: row)
      }
    }
  }

  private func row(_ entry: SettingsSearchRegistry.Entry) -> some View {
    Label {
      VStack(alignment: .leading, spacing: 1) {
        Text(entry.title).lineLimit(2)
        Text(entry.row.section.title).font(.caption).foregroundStyle(.secondary)
      }
    } icon: {
      SettingsSectionBadge(section: entry.row.section)
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("settings.search.\(entry.row.rawValue)")
    .tag(entry.row)
  }

  /// Once the typing rests. VoiceOver would otherwise read a number for every letter.
  private func speakResults() async {
    guard navigation.isSearching else { return }
    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
    AccessibilityNotification.Announcement(
      SettingsL10n.plural("%lld results", count: results.count)
    ).post()
  }
}

/// Keeps keyboard focus on the sidebar list when a row is clicked or chosen, so Up/Down Arrow keys
/// navigate pages and search results on macOS 27 where clicking a SwiftUI sidebar list leaves first
/// responder on the window.
private struct SidebarListFocusBridge: NSViewRepresentable {
  func makeNSView(context: Context) -> SidebarListFocusView { SidebarListFocusView() }
  func updateNSView(_ nsView: SidebarListFocusView, context: Context) {}

  static func dismantleNSView(_ nsView: SidebarListFocusView, coordinator: ()) {
    nsView.tearDown()
  }
}

@MainActor
final class SidebarListFocusView: NSView {
  private var clickMonitor: Any?
  private var selectionObservers: [NSObjectProtocol] = []

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil { tearDown() }
    super.viewWillMove(toWindow: newWindow)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { installObservers() } else { tearDown() }
  }

  func tearDown() {
    if let clickMonitor {
      NSEvent.removeMonitor(clickMonitor)
      self.clickMonitor = nil
    }
    for observer in selectionObservers {
      NotificationCenter.default.removeObserver(observer)
    }
    selectionObservers.removeAll()
  }

  /// Focuses the sidebar list after a click inside it, even when re-clicking the selected row.
  func handleSidebarClick(at locationInWindow: NSPoint) {
    guard let window, let table = sidebarTable(),
      window.contentView?.hitTest(locationInWindow)?.isDescendant(of: table) == true
    else { return }
    // Default run loop mode waits for NSTableView mouseDown event tracking to finish.
    RunLoop.main.perform(inModes: [.default]) { [weak self] in
      MainActor.assumeIsolated {
        self?.focusTable(force: true)
      }
    }
  }

  private func installObservers() {
    tearDown()
    clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
      MainActor.assumeIsolated {
        guard let self, event.window === self.window else { return }
        self.handleSidebarClick(at: event.locationInWindow)
      }
      return event
    }
    selectionObservers = [
      NSOutlineView.selectionDidChangeNotification,
      NSTableView.selectionDidChangeNotification,
    ].map { name in
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
        [weak self] notification in
        let changedTable = notification.object as? NSTableView
        MainActor.assumeIsolated {
          guard let self, let changedTable, changedTable === self.sidebarTable() else { return }
          self.focusTable(force: false)
        }
      }
    }
  }

  private func focusTable(force: Bool) {
    guard let window, window.attachedSheet == nil, let table = sidebarTable() else { return }
    guard window.firstResponder !== table else { return }
    if !force, window.firstResponder !== window { return }
    _ = window.makeFirstResponder(table)
  }

  private func sidebarTable() -> NSTableView? {
    var container: NSView? = superview
    while let view = container, !(view is NSSplitView) {
      if let table = Self.firstTable(in: view) { return table }
      container = view.superview
    }
    return nil
  }

  private static func firstTable(in view: NSView) -> NSTableView? {
    if let table = view as? NSTableView { return table }
    return view.subviews.lazy.compactMap(firstTable(in:)).first
  }
}
