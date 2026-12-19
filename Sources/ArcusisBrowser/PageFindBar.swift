// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI

struct PageFindBar: View {
  static let closeShortcut = KeyboardShortcut.cancelAction
  static let queryFieldIdentifier = "page-find-query"

  let store: BrowserStore
  let state: PageFindState
  @FocusState private var queryIsFocused: Bool

  var body: some View {
    let prompt = PanelsL10n.string("Find in page")
    HStack(spacing: 10) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      TextField(
        prompt,
        text: Binding(
          get: { isCurrent ? store.pageFind?.query ?? "" : "" },
          set: { updateQuery($0) })
      )
      .textFieldStyle(.roundedBorder)
      .accessibilityLabel(prompt)
      .accessibilityIdentifier(Self.queryFieldIdentifier)
      .focused($queryIsFocused)
      .background(
        PageFindFocusAnchor(
          focusRequest: state.focusRequest,
          label: prompt,
          canFocus: { [store, state] in Self.canFocus(store: store, state: state) }
        )
      )
      .onSubmit { move(forward: true) }
      .onExitCommand { close() }
      Text(state.status)
        .font(.caption.monospacedDigit())
        .foregroundStyle(state.matchCount == 0 && !state.searching ? .primary : .secondary)
        .lineLimit(1)
        .accessibilityLabel(state.status)
        .accessibilityAddTraits(.updatesFrequently)
      Button {
        move(forward: false)
      } label: {
        Image(systemName: "chevron.up")
      }
      .disabled(!state.canMove)
      .accessibilityLabel(PanelsL10n.string("Previous match"))
      .help(PanelsL10n.string("Previous match (Shift-Command-G)"))
      Button {
        move(forward: true)
      } label: {
        Image(systemName: "chevron.down")
      }
      .disabled(!state.canMove)
      .accessibilityLabel(PanelsL10n.string("Next match"))
      .help(PanelsL10n.string("Next match (Command-G)"))
      Button(PanelsL10n.string("Done"), role: .cancel) { close() }
        .keyboardShortcut(Self.closeShortcut)
        .help(PanelsL10n.string("Close find (Escape)"))
    }
    .controlSize(.small)
    .padding(.horizontal, 14).padding(.vertical, 8)
    .background(.bar)
    .task(id: state.focusRequest) {
      await Task.yield()
      guard Self.canFocus(store: store, state: state) else { return }
      queryIsFocused = true
    }
  }

  private var isCurrent: Bool { store.pageFind?.id == state.id && state.matches(store.session) }

  private static func canFocus(store: BrowserStore, state: PageFindState) -> Bool {
    store.pageFind?.id == state.id
      && store.pageFind?.focusRequest == state.focusRequest
      && state.matches(store.session)
      && !store.commandIsOpen
      && store.sheet == nil
      && !store.isHTMLFullscreen
      && store.libraryDrawerSection == nil
      && store.savePrompt == nil
      && store.spacePendingDeletion == nil
      && store.privatePage?.pendingHTTP == nil
  }

  func updateQuery(_ query: String) {
    guard isCurrent else { return }
    store.updatePageFindQuery(query)
  }

  func move(forward: Bool) {
    guard isCurrent else { return }
    store.movePageFind(forward: forward)
  }

  func close() {
    guard isCurrent else { return }
    store.dismissPageFind()
    if state.matches(store.session), store.sheet == nil, !store.commandIsOpen {
      if let privatePage = store.privatePage {
        privatePage.focusPage(state.tabID)
      } else {
        store.engine?.focusPage(state.tabID)
      }
    }
  }
}

/// Hands AppKit first responder from Chromium's non-SwiftUI page view back to the find field.
private struct PageFindFocusAnchor: NSViewRepresentable {
  let focusRequest: UUID
  let label: String
  let canFocus: @MainActor () -> Bool

  func makeCoordinator() -> Coordinator {
    Coordinator()
  }

  func makeNSView(context: Context) -> AnchorView {
    let view = AnchorView()
    view.onMoveToWindow = { [weak coordinator = context.coordinator, weak view] in
      guard let coordinator, let view else { return }
      coordinator.scheduleFocusIfNeeded(from: view)
    }
    return view
  }

  func updateNSView(_ view: AnchorView, context: Context) {
    context.coordinator.configure(
      focusRequest: focusRequest, label: label, canFocus: canFocus, view: view)
  }

  static func dismantleNSView(_ view: AnchorView, coordinator: Coordinator) {
    view.onMoveToWindow = nil
    coordinator.cancel()
  }

  final class AnchorView: NSView {
    var onMoveToWindow: (() -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window != nil { onMoveToWindow?() }
    }
  }

  @MainActor
  final class Coordinator {
    private var pendingFocusRequest: UUID?
    private var handledFocusRequest: UUID?
    private var label = ""
    private var canFocus: (() -> Bool)?
    private var scheduled = false

    func configure(
      focusRequest: UUID, label: String, canFocus: @escaping @MainActor () -> Bool,
      view: AnchorView
    ) {
      self.label = label
      self.canFocus = canFocus
      guard handledFocusRequest != focusRequest else { return }
      pendingFocusRequest = focusRequest
      scheduleFocusIfNeeded(from: view)
    }

    func cancel() {
      pendingFocusRequest = nil
      canFocus = nil
    }

    func scheduleFocusIfNeeded(from view: AnchorView) {
      guard let request = pendingFocusRequest, handledFocusRequest != request, !scheduled else {
        return
      }
      scheduled = true
      DispatchQueue.main.async { [weak self, weak view] in
        guard let self else { return }
        self.scheduled = false
        guard let view, let activeRequest = self.pendingFocusRequest,
          self.handledFocusRequest != activeRequest,
          self.canFocus?() == true,
          let window = view.window,
          window.attachedSheet == nil,
          NSApp.modalWindow == nil,
          let field = Self.findField(near: view, in: window, label: self.label)
        else { return }
        self.handledFocusRequest = activeRequest
        if let editor = field.currentEditor(), window.firstResponder === editor {
          return
        }
        _ = window.makeFirstResponder(field)
      }
    }

    private static func findField(
      near anchor: NSView, in window: NSWindow, label: String
    ) -> NSTextField? {
      let anchorFrame = anchor.convert(anchor.bounds, to: nil)
      var container: NSView? = anchor.superview
      while let current = container {
        let matches = editableFields(in: current, label: label)
        if let best = bestMatch(matches, near: anchorFrame) {
          return best
        }
        if current === window.contentView { break }
        container = current.superview
      }
      guard let contentView = window.contentView else { return nil }
      return bestMatch(editableFields(in: contentView, label: label), near: anchorFrame)
    }

    private static func editableFields(in root: NSView, label: String) -> [NSTextField] {
      var results: [NSTextField] = []
      var stack: [NSView] = [root]
      while let current = stack.popLast() {
        if let field = current as? NSTextField,
          field.isEditable, field.acceptsFirstResponder, !field.isHiddenOrHasHiddenAncestor,
          field.identifier?.rawValue == PageFindBar.queryFieldIdentifier
            || field.accessibilityIdentifier() == PageFindBar.queryFieldIdentifier
            || field.placeholderString == label
            || field.accessibilityLabel() == label
        {
          results.append(field)
        }
        stack.append(contentsOf: current.subviews)
      }
      return results
    }

    private static func bestMatch(_ candidates: [NSTextField], near anchorFrame: NSRect)
      -> NSTextField?
    {
      if candidates.count <= 1 { return candidates.first }
      return candidates.first { $0.convert($0.bounds, to: nil).intersects(anchorFrame) }
        ?? candidates.first
    }
  }
}
