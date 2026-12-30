// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Observation
import SwiftUI

@MainActor
protocol InspectorToastCancellation {
  func cancel()
}

@MainActor
protocol InspectorToastScheduling {
  func schedule(_ clear: @escaping @MainActor () -> Void) -> any InspectorToastCancellation
}

@MainActor
private struct InspectorToastTask: InspectorToastCancellation {
  let task: Task<Void, Never>

  func cancel() { task.cancel() }
}

@MainActor
struct SystemInspectorToastScheduler: InspectorToastScheduling {
  func schedule(_ clear: @escaping @MainActor () -> Void) -> any InspectorToastCancellation {
    let task = Task {
      do { try await Task.sleep(for: .seconds(2.5)) } catch { return }
      guard !Task.isCancelled else { return }
      clear()
    }
    return InspectorToastTask(task: task)
  }
}

@MainActor @Observable final class InspectorPresentation {
  struct ScrollTarget: Equatable {
    let sectionID: String
    let nonce: Int
  }

  struct SearchPreloadKey: Equatable {
    let selectionID: Int
    let generation: Int
  }

  static let defaultCollapsedSections: Set<String> = [
    "Design:Flex and grid",
    "Design:Visual overlays",
    "Code:Force state",
    "Code:Element overrides",
    "Code:Computed values",
    "Component:State",
    "Component:Hook state slots",
    "A11y:ARIA attributes",
    "A11y:Checks",
    "A11y:Accessibility audit",
    "Assets:SVG",
    "Assets:Fonts",
  ]

  var collapsedSections: Set<String> = InspectorPresentation.defaultCollapsedSections
  var showCodeView = false
  var searchQuery = "" {
    didSet {
      if oldValue != searchQuery {
        searchExpandedOverrides.removeAll()
      }
    }
  }
  var searchExpandedOverrides: [String: Bool] = [:]
  var isSearchFocused = false
  private(set) var searchFocusNonce = 0
  private(set) var scrollTarget: ScrollTarget?
  @ObservationIgnored private var scrollNonce = 0
  @ObservationIgnored private var lastSearchPreload: SearchPreloadKey?
  var copyMenuOpen = false
  private(set) var toast: String?
  @ObservationIgnored weak var hostView: NSView?

  var trimmedSearchQuery: String {
    searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  var isSearching: Bool {
    !trimmedSearchQuery.isEmpty
  }

  func requestSearchFocus() {
    searchFocusNonce += 1
  }

  func scrollToSection(_ key: String) {
    scrollNonce += 1
    scrollTarget = ScrollTarget(sectionID: key, nonce: scrollNonce)
  }

  func beginSearchPreload(selectionID: Int, generation: Int) -> Bool {
    let key = SearchPreloadKey(selectionID: selectionID, generation: generation)
    guard lastSearchPreload != key else { return false }
    lastSearchPreload = key
    return true
  }

  func resetSearchPreload() {
    lastSearchPreload = nil
  }

  func isSectionCollapsed(_ key: String, searchMatches: @autoclosure () -> Bool) -> Bool {
    if isSearching {
      if let expanded = searchExpandedOverrides[key] {
        return !expanded
      }
      return !searchMatches()
    }
    return collapsedSections.contains(key)
  }

  func toggleSection(_ key: String, currentlyCollapsed: Bool) {
    if isSearching {
      searchExpandedOverrides[key] = currentlyCollapsed
    } else if currentlyCollapsed {
      collapsedSections.remove(key)
    } else {
      collapsedSections.insert(key)
    }
  }
  @ObservationIgnored private let toastScheduler: any InspectorToastScheduling
  @ObservationIgnored private var toastTimeout: (any InspectorToastCancellation)?
  @ObservationIgnored private var toastGeneration = 0

  init(toastScheduler: any InspectorToastScheduling = SystemInspectorToastScheduler()) {
    self.toastScheduler = toastScheduler
  }

  func copied(_ subject: String) {
    toastGeneration += 1
    let generation = toastGeneration
    toastTimeout?.cancel()
    toast = InspectorL10n.format(
      "Copied %@ to clipboard", arguments: [.string(InspectorL10n.string(subject))])
    toastTimeout = toastScheduler.schedule { [weak self] in
      guard let self, self.toastGeneration == generation else { return }
      self.toast = nil
      self.toastTimeout = nil
    }
  }

  func dismiss() {
    copyMenuOpen = false
    searchQuery = ""
    searchExpandedOverrides.removeAll()
    isSearchFocused = false
    scrollTarget = nil
    lastSearchPreload = nil
    toastGeneration += 1
    toastTimeout?.cancel()
    toastTimeout = nil
    toast = nil
  }
}

@MainActor
enum InspectorFindRouting {
  static func isResponderInsideInspector(
    _ responder: NSResponder?,
    inspectorView: NSView?,
    searchFocused: Bool = false
  ) -> Bool {
    if searchFocused { return true }
    guard let inspectorView, let window = inspectorView.window,
      let responderView = responder as? NSView,
      responderView.window === window
    else { return false }
    if responderView === inspectorView || responderView.isDescendant(of: inspectorView) {
      return true
    }
    // SwiftUI places background views as siblings in the same NSHostingView; reject ancestor/root
    // views so page/address focus never falsely counts as inside the Inspector.
    guard !inspectorView.isDescendant(of: responderView) else { return false }
    let inspectorRect = inspectorView.convert(inspectorView.bounds, to: nil)
    guard !inspectorRect.isEmpty else { return false }
    let responderRect = responderView.convert(responderView.bounds, to: nil)
    guard !responderRect.isEmpty else { return false }
    return inspectorRect.contains(NSPoint(x: responderRect.midX, y: responderRect.midY))
  }

  static func shouldRouteFindToInspector(_ inspector: InspectorModel?, window: NSWindow?) -> Bool {
    guard let inspector, inspector.isOpen, inspector.panelMode == .element else { return false }
    return isResponderInsideInspector(
      window?.firstResponder,
      inspectorView: inspector.presentation.hostView,
      searchFocused: inspector.presentation.isSearchFocused)
  }

  @discardableResult
  static func routeFind(inspector: InspectorModel?, window: NSWindow?) -> Bool {
    guard shouldRouteFindToInspector(inspector, window: window), let inspector else {
      return false
    }
    inspector.presentation.requestSearchFocus()
    return true
  }
}

struct InspectorFocusHost: NSViewRepresentable {
  let presentation: InspectorPresentation

  func makeNSView(context: Context) -> NSView {
    let view = InspectorFocusAnchorView()
    presentation.hostView = view
    return view
  }

  func updateNSView(_ nsView: NSView, context: Context) {
    presentation.hostView = nsView
  }

  static func dismantleNSView(_ nsView: NSView, coordinator: ()) {}
}

private final class InspectorFocusAnchorView: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor final class InspectorLayoutSnapshot {
  var panelSize = CGSize.zero
  var contentFrame = CGRect.zero
  var breadcrumbFrames: [Int: CGRect] = [:]
  var tabFrames: [String: CGRect] = [:]
  var copyMenuFrame = CGRect.zero
}

extension EnvironmentValues {
  @Entry var inspectorPresentation: InspectorPresentation? = nil
  @Entry var inspectorSectionScope: String = "Design"
}
