// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Observation
import SwiftUI

@MainActor @Observable
final class TabSwitcherController {
  private var recency = TabRecency()
  private(set) var choices: [UUID] = []
  private(set) var index = 0
  private var spaceID: UUID?
  private var lastReverse = false

  func record(store: BrowserStore) {
    let favoriteIDsByProfile = Dictionary(
      grouping: store.session.favorites, by: \.profileID
    ).mapValues { Set($0.map(\.id)) }
    let availableBySpace = Dictionary(
      uniqueKeysWithValues: store.session.spaces.map { space in
        let favoriteIDs = favoriteIDsByProfile[space.profileID] ?? []
        let favoritePageIDs = store.session.favoritePages.compactMap { page in
          favoriteIDs.contains(page.favoriteID) ? page.tab.id : nil
        }
        return (space.id, space.tabs.map(\.id) + favoritePageIDs)
      })
    recency.reconcile(availableBySpace: availableBySpace)
    if let tab = store.session.selectedPage?.tab.id {
      recency.record(tab, in: store.session.selectedSpaceID)
    }
    if spaceID != nil && spaceID != store.session.selectedSpaceID {
      cancel()
      return
    }
    guard !choices.isEmpty else { return }
    let available = Set(availableTabIDs(store: store))
    let highlighted = choices.indices.contains(index) ? choices[index] : nil
    choices.removeAll { !available.contains($0) }
    if choices.count < 2 {
      cancel()
    } else {
      index = highlighted.flatMap { choices.firstIndex(of: $0) } ?? min(index, choices.count - 1)
    }
  }

  func advance(store: BrowserStore, reverse: Bool) {
    record(store: store)
    let space = store.session.selectedSpace
    if choices.isEmpty {
      let available = availableTabIDs(store: store)
      guard available.count > 1 else { return }
      choices = recency.ordered(in: space.id, available: available)
      spaceID = space.id
      index = 0
    }
    lastReverse = reverse
    index = TabRecency.cycle(index, count: choices.count, reverse: reverse)
  }

  func commit(store: BrowserStore) {
    record(store: store)
    guard let spaceID, choices.indices.contains(index), store.session.selectedSpaceID == spaceID
    else {
      cancel()
      return
    }
    let available = Set(availableTabIDs(store: store))
    var tab: UUID?
    var candidateIndex = index
    for _ in choices {
      let candidate = choices[candidateIndex]
      if available.contains(candidate) {
        tab = candidate
        break
      }
      candidateIndex = TabRecency.cycle(
        candidateIndex, count: choices.count, reverse: lastReverse)
    }
    cancel()
    if let tab { store.perform(.tab(space: spaceID, tab: tab)) }
  }

  func cancel() {
    choices = []
    spaceID = nil
    index = 0
    lastReverse = false
  }

  private func availableTabIDs(store: BrowserStore) -> [UUID] {
    let available = store.selectedSpacePageIDs
    guard let selected = store.session.selectedPage?.tab.id, !available.contains(selected) else {
      return available
    }
    return [selected] + available
  }
}

struct TabSwitcherPanel: View {
  private struct VisibleChoice: Identifiable {
    let index: Int
    let id: UUID
  }

  static let maxVisibleChoices = 20

  let store: BrowserStore
  private var controller: TabSwitcherController { store.tabSwitcher }

  var body: some View {
    ZStack {
      TabSwitcherMonitor(store: store)
        .frame(width: 0, height: 0)
      if !controller.choices.isEmpty {
        let visibleRange = Self.visibleChoiceRange(
          count: controller.choices.count, selectedIndex: controller.index)
        let visibleChoices = visibleRange.map {
          VisibleChoice(index: $0, id: controller.choices[$0])
        }
        let visibleTabs = Self.tabsByID(for: visibleChoices.map(\.id), in: store.session)
        VStack(alignment: .leading, spacing: 3) {
          ForEach(visibleChoices) { choice in
            if let tab = visibleTabs[choice.id] {
              HStack(spacing: 10) {
                if let icon = store.engine?.favicons[choice.id] {
                  Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                } else {
                  Image(systemName: "globe").frame(width: 16, height: 16)
                }
                Text(tab.displayName).lineLimit(1)
                Spacer(minLength: 0)
              }
              .padding(8)
              .background(
                choice.index == controller.index ? Color.accentColor.opacity(0.25) : .clear,
                in: RoundedRectangle(cornerRadius: 6)
              )
              .accessibilityElement(children: .combine)
              .accessibilityLabel(tab.displayName)
              .accessibilityAddTraits(choice.index == controller.index ? .isSelected : [])
            }
          }
        }
        .padding(10)
        .frame(width: 340)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .shadow(radius: 20)
        .allowsHitTesting(false)
      }
    }
    .onAppear { controller.record(store: store) }
    .onChange(of: store.session.selectedSpaceID) { _, _ in controller.record(store: store) }
    .onChange(of: store.session.selectedPage?.tab.id) { _, _ in controller.record(store: store) }
    .onChange(of: store.session.selectedSpace.tabs.map(\.id)) { _, _ in
      controller.record(store: store)
    }
  }

  static func visibleChoiceRange(
    count: Int, selectedIndex: Int, limit: Int = maxVisibleChoices
  ) -> Range<Int> {
    guard count > 0, limit > 0 else { return 0..<0 }
    guard count > limit else { return 0..<count }
    let clampedIndex = min(max(selectedIndex, 0), count - 1)
    let start = min(max(0, clampedIndex - limit / 2), count - limit)
    return start..<(start + limit)
  }

  static func tabsByID(
    for ids: [UUID], in session: BrowserSession
  ) -> [UUID: BrowserTab] {
    guard !ids.isEmpty else { return [:] }
    let needed = Set(ids)
    var result: [UUID: BrowserTab] = [:]
    result.reserveCapacity(needed.count)

    let selectedSpaceID = session.selectedSpaceID
    for tab in session.selectedSpace.tabs where needed.contains(tab.id) {
      if result[tab.id] == nil { result[tab.id] = tab }
      if result.count == needed.count { return result }
    }
    for page in session.favoritePages where needed.contains(page.tab.id) {
      if result[page.tab.id] == nil { result[page.tab.id] = page.tab }
      if result.count == needed.count { return result }
    }
    for space in session.spaces where space.id != selectedSpaceID {
      for tab in space.tabs where needed.contains(tab.id) {
        if result[tab.id] == nil { result[tab.id] = tab }
        if result.count == needed.count { return result }
      }
    }
    return result
  }
}

private struct TabSwitcherMonitor: NSViewRepresentable {
  let store: BrowserStore

  func makeNSView(context: Context) -> TabSwitcherMonitorView {
    let view = TabSwitcherMonitorView()
    view.store = store
    return view
  }

  func updateNSView(_ view: TabSwitcherMonitorView, context: Context) {
    view.store = store
  }

  static func dismantleNSView(_ view: TabSwitcherMonitorView, coordinator: ()) {
    view.detach()
  }
}

@MainActor
enum TabSwitching {
  /// Whether Control-Tab may change the page, or something in front of the page has the keyboard.
  static func isAllowed(in store: BrowserStore, window: NSWindow) -> Bool {
    !store.commandIsOpen && store.sheet == nil && store.libraryDrawerSection == nil
      && window.attachedSheet == nil && NSApp.modalWindow == nil
  }
}

/// Finishes the switch that Control-Tab started: releasing Control selects the tab, Escape cancels.
/// The keyboard may still be in a floating window or an extension popup of this window.
@MainActor
final class TabSwitcherMonitorView: NSView {
  weak var store: BrowserStore?
  private var monitor: Any?
  private var resignObserver: NSObjectProtocol?

  isolated deinit { detach() }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if window !== newWindow { detach() }
    super.viewWillMove(toWindow: newWindow)
  }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard let window, monitor == nil else { return }
    resignObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.didResignKeyNotification, object: window, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.store?.tabSwitcher.cancel() }
    }
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) {
      [weak self] event in
      guard let self else { return event }
      return self.route(event)
    }
  }
  func detach() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
    resignObserver = nil
    store?.tabSwitcher.cancel()
  }
  func route(_ event: NSEvent) -> NSEvent? {
    guard let window, let store, !store.tabSwitcher.choices.isEmpty else {
      return event
    }
    if !TabSwitching.isAllowed(in: store, window: window) {
      store.tabSwitcher.cancel()
    } else if event.type == .flagsChanged && !event.modifierFlags.contains(.control) {
      store.tabSwitcher.commit(store: store)
    } else if event.type == .keyDown && event.keyCode == 53 {
      store.tabSwitcher.cancel()
      return nil
    }
    return event
  }
}
