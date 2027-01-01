// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import OSLog
import SwiftUI

/// Hands AppKit first responder from non-SwiftUI views (such as Chromium's page view)
/// back to a SwiftUI `TextField` when a new focus request arrives.
struct WindowTextFieldFocusAnchor: NSViewRepresentable {
  let focusRequest: UUID
  let identifier: String
  let label: String
  let canFocus: @MainActor () -> Bool
  /// What the field shows once it is settled. SwiftUI leaves the old text in a field that is asked for
  /// again if the text was typed and cleared between two of its updates.
  var expectedText: (@MainActor () -> String)? = nil
  enum Selection { case all, end }
  var selection: (@MainActor () -> Selection?)? = nil
  var onFocused: (@MainActor () -> Void)? = nil
  /// Hold keys through a loss of focus. Wait for SwiftUI to settle before the first replay.
  var onFieldFocus: (@MainActor (EarlyKeys.FieldFocus) -> Void)? = nil

  func makeCoordinator() -> Coordinator {
    Coordinator()
  }

  func makeNSView(context: Context) -> AnchorView {
    let view = AnchorView()
    view.onMoveToWindow = { [weak coordinator = context.coordinator, weak view] in
      guard let coordinator, let view else { return }
      coordinator.windowChanged(for: view)
    }
    return view
  }

  func updateNSView(_ view: AnchorView, context: Context) {
    context.coordinator.configure(
      focusRequest: focusRequest,
      identifier: identifier,
      label: label,
      canFocus: canFocus,
      expectedText: expectedText,
      selection: selection,
      onFocused: onFocused,
      onFieldFocus: onFieldFocus,
      view: view
    )
  }

  static func dismantleNSView(_ view: AnchorView, coordinator: Coordinator) {
    view.onMoveToWindow = nil
    coordinator.cancel()
  }

  final class AnchorView: NSView {
    var onMoveToWindow: (@MainActor () -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      onMoveToWindow?()
    }
  }

  @MainActor
  final class Coordinator {
    private static let maxRetryAttempts = 120
    private static let retryInterval: Duration = .milliseconds(16)
    private static let live = NSHashTable<Coordinator>.weakObjects()

    private var pendingFocusRequest: UUID?
    private var handledFocusRequest: UUID?
    private var identifier = ""
    private var label = ""
    private var canFocus: (@MainActor () -> Bool)?
    private var expectedText: (@MainActor () -> String)?
    private var selection: (@MainActor () -> Selection?)?
    private var onFocused: (@MainActor () -> Void)?
    private var onFieldFocus: (@MainActor (EarlyKeys.FieldFocus) -> Void)?
    private var settleTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    /// The field's text when it took the keyboard. Nil once another view has the keyboard.
    private var heldText: String?
    private weak var heldField: NSTextField?
    private var restoreTask: Task<Void, Never>?
    private(set) var restoreAttempts = 0
    /// The view under the current click may take the keyboard, but only for a moment.
    private var takesFocusBack = false
    private weak var anchorView: AnchorView?
    private weak var observedWindow: NSWindow?
    private var windowObservers: [NSObjectProtocol] = []
    private var responderObservation: NSKeyValueObservation?

    init() {
      Self.live.add(self)
    }

    isolated deinit {
      cancel()
    }

    /// Call before a click reaches a view that would take the keyboard from the window's open field.
    static func keepFocusThroughClick(in window: NSWindow) {
      for coordinator in live.allObjects
      where coordinator.observedWindow === window && coordinator.canFocus?() == true {
        coordinator.takesFocusBack = true
        coordinator.scheduleRestore()
      }
    }

    func configure(
      focusRequest: UUID,
      identifier: String,
      label: String,
      canFocus: @escaping @MainActor () -> Bool,
      expectedText: (@MainActor () -> String)?,
      selection: (@MainActor () -> Selection?)?,
      onFocused: (@MainActor () -> Void)?,
      onFieldFocus: (@MainActor (EarlyKeys.FieldFocus) -> Void)?,
      view: AnchorView
    ) {
      self.anchorView = view
      self.identifier = identifier
      self.label = label
      self.canFocus = canFocus
      self.expectedText = expectedText
      self.selection = selection
      self.onFocused = onFocused
      self.onFieldFocus = onFieldFocus
      attachWindowObserversIfNeeded(to: view.window)

      guard handledFocusRequest != focusRequest else { return }
      if pendingFocusRequest != focusRequest {
        settleTask?.cancel()
        stopHoldingFocus()
        pendingFocusRequest = focusRequest
        scheduleFocusAttempt(from: view, attempt: 0)
      } else if retryTask == nil {
        scheduleFocusAttempt(from: view, attempt: 0)
      }
    }

    func windowChanged(for view: AnchorView) {
      anchorView = view
      attachWindowObserversIfNeeded(to: view.window)
      guard view.window != nil,
        let request = pendingFocusRequest,
        handledFocusRequest != request
      else { return }
      scheduleFocusAttempt(from: view, attempt: 0)
    }

    func cancel() {
      retryTask?.cancel()
      retryTask = nil
      stopHoldingFocus()
      detachWindowObservers()
      pendingFocusRequest = nil
      canFocus = nil
      expectedText = nil
      selection = nil
      onFocused = nil
      onFieldFocus = nil
      settleTask?.cancel()
      settleTask = nil
      anchorView = nil
    }

    private func attachWindowObserversIfNeeded(to window: NSWindow?) {
      guard observedWindow !== window else { return }
      detachWindowObservers()
      guard let window else { return }
      observedWindow = window
      let center = NotificationCenter.default
      for name in [NSWindow.didEndSheetNotification, NSWindow.didBecomeKeyNotification] {
        windowObservers.append(
          center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
              guard let self, let view = self.anchorView else { return }
              self.scheduleFocusAttempt(from: view, attempt: 0)
              self.scheduleRestore()
            }
          }
        )
      }
      responderObservation = window.observe(\.firstResponder) { [weak self] window, _ in
        MainActor.assumeIsolated {
          self?.responderChanged(in: window)
        }
      }
    }

    private func responderChanged(in window: NSWindow) {
      if let field = heldField, window.isKeyWindow, canFocus?() == true {
        if window.firstResponder === window {
          onFieldFocus?(.lost)
        } else if !takesFocusBack, window.firstResponder != nil, !Self.isFocused(field, in: window)
        {
          // A click or Tab has chosen another view. Its first key may arrive before the next turn.
          onFieldFocus?(.transferred)
        }
      }
      scheduleRestore()
    }

    private func detachWindowObservers() {
      for observer in windowObservers {
        NotificationCenter.default.removeObserver(observer)
      }
      windowObservers.removeAll()
      responderObservation = nil
      observedWindow = nil
    }

    private func scheduleFocusAttempt(from view: AnchorView, attempt: Int) {
      guard let request = pendingFocusRequest, handledFocusRequest != request else { return }
      guard attempt < Self.maxRetryAttempts else {
        retryTask?.cancel()
        retryTask = nil
        return
      }
      retryTask?.cancel()
      retryTask = Task { @MainActor [weak self, weak view] in
        if attempt == 0 {
          await Task.yield()
        } else {
          do { try await Task.sleep(for: Self.retryInterval) } catch { return }
        }
        guard !Task.isCancelled, let self, let view else { return }
        self.retryTask = nil
        self.attemptFocus(from: view, attempt: attempt)
      }
    }

    private func attemptFocus(from view: AnchorView, attempt: Int) {
      guard let activeRequest = pendingFocusRequest,
        handledFocusRequest != activeRequest
      else { return }
      guard canFocus?() == true else {
        pendingFocusRequest = nil
        return
      }
      guard let window = view.window else {
        scheduleFocusAttempt(from: view, attempt: attempt + 1)
        return
      }
      attachWindowObserversIfNeeded(to: window)
      if window.attachedSheet != nil {
        // Wait for NSWindow.didEndSheetNotification rather than stealing focus from a sheet.
        return
      }
      if NSApp?.modalWindow != nil {
        scheduleFocusAttempt(from: view, attempt: attempt + 1)
        return
      }
      guard
        let field = Self.findField(
          near: view, in: window, identifier: identifier, label: label)
      else {
        scheduleFocusAttempt(from: view, attempt: attempt + 1)
        return
      }

      guard focus(field, in: window) else {
        scheduleFocusAttempt(from: view, attempt: attempt + 1)
        return
      }
      applySelectionIfNeeded(to: field)
      handledFocusRequest = activeRequest
      pendingFocusRequest = nil
      heldField = field
      heldText = field.stringValue
      onFocused?()
      settle(field, in: window)
    }

    private func settle(_ field: NSTextField, in window: NSWindow) {
      settleTask?.cancel()
      settleTask = Task { @MainActor [weak self, weak field, weak window] in
        defer { if !Task.isCancelled { self?.settleTask = nil } }
        for _ in 0..<Self.maxRetryAttempts {
          do { try await Task.sleep(for: Self.retryInterval) } catch { return }
          guard let self, let field, let window else { return }
          if Self.isFocused(field, in: window) {
            if let text = self.expectedText?(), field.stringValue != text {
              field.stringValue = text
              self.applySelectionIfNeeded(to: field)
            }
            self.onFieldFocus?(.ready)
            return
          }
        }
      }
    }

    private func focus(_ field: NSTextField, in window: NSWindow) -> Bool {
      if Self.isFocused(field, in: window) { return true }
      return window.makeFirstResponder(field) && Self.isFocused(field, in: window)
    }

    private func stopHoldingFocus() {
      restoreAttempts = 0
      heldField = nil
      heldText = nil
      takesFocusBack = false
      restoreTask?.cancel()
      restoreTask = nil
    }

    /// Waits for the current change to finish. The window is briefly its own first responder each
    /// time the keyboard moves from one view to another.
    private func scheduleRestore() {
      guard heldText != nil || takesFocusBack, restoreTask == nil else { return }
      let retry = restoreAttempts >= 2
      restoreTask = Task { @MainActor [weak self] in
        if retry {
          do { try await Task.sleep(for: Self.retryInterval) } catch { return }
        }
        guard !Task.isCancelled, let self else { return }
        self.restoreTask = nil
        self.restoreFocusIfLost(afterDelay: retry)
      }
    }

    private func traceRestore(_ branch: String, in window: NSWindow?) {
      let responder = window?.firstResponder.map { String(describing: type(of: $0)) } ?? "nil"
      let attempts = restoreAttempts
      let takes = takesFocusBack
      Logger(subsystem: "com.arcusis.browser", category: "key-trace").notice(
        "restore \(branch, privacy: .public) restoreAttempts=\(attempts) takesFocusBack=\(takes) responder=\(responder, privacy: .public)"
      )
    }

    /// Takes the keyboard back when no view has it. SwiftUI text fields in all windows share one
    /// field editor, so a field in another window takes it out of this one (#4101). Only the key
    /// window may take it back; the others wait until they become key.
    private func restoreFocusIfLost(afterDelay: Bool) {
      guard let view = anchorView, let window = view.window else {
        traceRestore("detached", in: nil)
        return
      }
      let field = Self.findField(near: view, in: window, identifier: identifier, label: label)
      if field.map({ Self.isFocused($0, in: window) }) == true {
        // An immediate check can precede another loss on the next main queue turn.
        // Losses spaced beyond the retry interval already leave the main thread free.
        traceRestore(afterDelay ? "focused-delayed" : "focused", in: window)
        if afterDelay { restoreAttempts = 0 }
        takesFocusBack = false
        if settleTask == nil, window.isKeyWindow, canFocus?() == true { onFieldFocus?(.ready) }
        return
      }
      guard window.firstResponder === window || takesFocusBack else {
        traceRestore("another-view", in: window)
        // Another view has the keyboard, so leave it there from now on.
        stopHoldingFocus()
        onFieldFocus?(.abandoned)
        return
      }
      guard window.isKeyWindow, canFocus?() == true, window.attachedSheet == nil,
        NSApp?.modalWindow == nil,
        let field
      else {
        traceRestore("ineligible", in: window)
        return
      }
      guard restoreAttempts < Self.maxRetryAttempts else {
        traceRestore("retry-limit", in: window)
        stopHoldingFocus()
        onFieldFocus?(.abandoned)
        return
      }
      // AppKit can report another change inside makeFirstResponder. Count it before
      // that call and only reset once the editor still holds focus on the delayed check.
      restoreAttempts += 1
      traceRestore("attempt", in: window)
      guard focus(field, in: window) else {
        traceRestore("rejected", in: window)
        return
      }
      traceRestore("restored", in: window)
      takesFocusBack = false
      if field.stringValue == heldText {
        traceRestore("restore-selection", in: window)
        applySelectionIfNeeded(to: field)
      } else {
        traceRestore("move-to-end", in: window)
        heldText = heldText ?? ""
        // Focusing selects everything, and the next key would replace what was typed.
        field.currentEditor()?.selectedRange = NSRange(
          location: (field.stringValue as NSString).length, length: 0)
      }
      if settleTask == nil { onFieldFocus?(.ready) }
    }

    private func applySelectionIfNeeded(to field: NSTextField) {
      guard let selection = selection?(), let expectedText = expectedText?(), !expectedText.isEmpty,
        let editor = field.currentEditor() as? NSTextView,
        editor.string == expectedText
      else { return }
      let fullLength = (expectedText as NSString).length
      switch selection {
      case .all:
        if editor.selectedRange().length != fullLength { editor.selectAll(nil) }
      case .end:
        editor.setSelectedRange(NSRange(location: fullLength, length: 0))
      }
    }

    static func isFocused(_ field: NSTextField, in window: NSWindow) -> Bool {
      if window.firstResponder === field { return true }
      if let editor = field.currentEditor(), window.firstResponder === editor { return true }
      return false
    }

    static func findField(
      near anchor: NSView, in window: NSWindow, identifier: String, label: String
    ) -> NSTextField? {
      let anchorFrame = anchor.convert(anchor.bounds, to: nil)
      var container: NSView? = anchor.superview
      while let current = container {
        let matches = editableFields(in: current, identifier: identifier, label: label)
        if let best = bestMatch(matches, near: anchorFrame) {
          return best
        }
        if current === window.contentView { break }
        container = current.superview
      }
      guard let contentView = window.contentView else { return nil }
      return bestMatch(
        editableFields(in: contentView, identifier: identifier, label: label),
        near: anchorFrame)
    }

    private static func editableFields(
      in root: NSView, identifier: String, label: String
    ) -> [NSTextField] {
      var results: [NSTextField] = []
      var stack: [NSView] = [root]
      while let current = stack.popLast() {
        if let field = current as? NSTextField,
          field.isEditable, field.acceptsFirstResponder, !field.isHiddenOrHasHiddenAncestor,
          field.identifier?.rawValue == identifier
            || field.accessibilityIdentifier() == identifier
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
      candidates.min { lhs, rhs in
        score(lhs, near: anchorFrame) < score(rhs, near: anchorFrame)
      }
    }

    private static func score(_ field: NSTextField, near anchorFrame: NSRect) -> CGFloat {
      let frame = field.convert(field.bounds, to: nil)
      let dx = frame.midX - anchorFrame.midX
      let dy = frame.midY - anchorFrame.midY
      let dw = frame.width - anchorFrame.width
      let dh = frame.height - anchorFrame.height
      let intersectsPenalty: CGFloat =
        !anchorFrame.isEmpty && frame.intersects(anchorFrame) ? 0 : 1_000_000
      return intersectsPenalty + hypot(dx, dy) + hypot(dw, dh)
    }
  }
}
