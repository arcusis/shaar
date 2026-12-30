// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Foundation
import InspectorScripts
import Observation

@MainActor
protocol InspectorClipboard: AnyObject {
  func clearContents()
  func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool
  func writeObjects(_ objects: [NSPasteboardWriting]) -> Bool
}

@MainActor
private final class SystemInspectorClipboard: InspectorClipboard {
  private let pasteboard: NSPasteboard

  init(_ pasteboard: NSPasteboard) { self.pasteboard = pasteboard }

  func clearContents() { pasteboard.clearContents() }
  func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool {
    pasteboard.setString(string, forType: type)
  }
  func writeObjects(_ objects: [NSPasteboardWriting]) -> Bool {
    pasteboard.writeObjects(objects)
  }
}

@MainActor @Observable
final class InspectorAICopyModel {
  typealias Formatter = InspectorAIFormatter
  @ObservationIgnored weak var inspector: InspectorModel?
  @ObservationIgnored var screenshotCache = InspectorScreenshotCache()
  enum CopyKind { case element, withNotes, image }
  var detailed = false
  var intent = Formatter.Intent.change
  var feedback = ""
  private(set) var notes: [Formatter.Note] = []
  private(set) var clearedNotes: [Formatter.Note] = []
  private(set) var busy = false
  private(set) var failure: String?
  private(set) var status: String?
  @ObservationIgnored private var revision = 0
  var canCopy: Bool {
    inspector?.isOpen == true && inspector?.selection?.locked == true && inspector?.mode == .locked
      && !Formatter.formTags.contains(inspector?.selection?.tag ?? "") && !busy
  }

  init(inspector: InspectorModel) { self.inspector = inspector }
  func cancel() {
    revision += 1
    status = nil
    failure = nil
  }

  func context(captureDetails: Bool? = nil) async throws -> Formatter.Context {
    let includeDetails = captureDetails ?? detailed
    guard let inspector, inspector.isOpen, let selection = inspector.selection, selection.locked
    else {
      throw InspectorFailure(InspectorL10n.string("Lock an element first."))
    }
    let generation = inspector.documentGeneration
    _ = try await inspector.evaluate(InspectorAICopyScript.install)
    guard
      let raw = try await inspector.evaluate(
        "globalThis.__shaarInspectorCopy.context(\(selection.id))")
    else {
      throw InspectorFailure(InspectorL10n.string("Element context is unavailable."))
    }
    let data = try JSONSerialization.data(withJSONObject: raw)
    guard data.count < 524_288 else {
      throw InspectorFailure(InspectorL10n.string("Element context exceeds the copy limit."))
    }
    var context = try JSONDecoder().decode(Formatter.Context.self, from: data)
    guard context.valid else {
      throw InspectorFailure(InspectorL10n.string("Choose an element outside form controls."))
    }
    if inspector.details.selectedID == selection.id {
      context.source = inspector.details.component?.source ?? context.source
      if let tree = inspector.details.tree, let selected = tree.selected {
        var chain: [String] = []
        var current: Int? = selected
        while let id = current, chain.count < 32,
          let node = tree.nodes.first(where: { $0.id == id })
        {
          chain.insert(node.name, at: 0)
          current = node.parent
        }
        if !chain.isEmpty { context.components = chain }
      }
    }
    context.details.technologies = ["React", "Vue", "Svelte"].filter { framework in
      context.components.contains { $0.hasPrefix(framework + ": ") }
    }
    if includeDetails {
      // Keep the collected page diagnostics from changing while style collection awaits the engine.
      let pageDiagnostics:
        (
          consoleErrors: [String], networkErrors: [String], technologies: [String]
        )
      if let tools = inspector.pageTools {
        pageDiagnostics = (
          tools.console.filter { ["error", "unhandledrejection"].contains($0.level) }
            .suffix(30).map(\.message),
          tools.requests.filter { $0.status >= 400 }.suffix(30)
            .map { "\($0.method) \($0.url) — status \($0.status)" },
          tools.signals.map { $0.name + ($0.version.map { " \($0)" } ?? "") }
        )
      } else {
        pageDiagnostics = (
          ["Unavailable: Page diagnostics have not been enabled."],
          ["Unavailable: Page diagnostics have not been enabled."], []
        )
      }
      await inspector.styles.refresh(force: true)
      guard inspector.styles.selectedID == selection.id, inspector.styles.failure == nil else {
        throw InspectorFailure(
          inspector.styles.failure ?? InspectorL10n.string("Computed styles are unavailable."))
      }
      context.details.computed = inspector.styles.computed.map {
        .init(name: $0.name, value: $0.value)
      }
      context.details.rules = inspector.styles.rules.map { rule in
        .init(
          selector: rule.selector, source: rule.source,
          declarations: rule.declarations.map { .init(name: $0.name, value: $0.value) })
      }
      context.details.consoleErrors = pageDiagnostics.consoleErrors
      context.details.networkErrors = pageDiagnostics.networkErrors
      context.details.technologies = pageDiagnostics.technologies
    }
    // Enrichments use existing Inspector data, then pass through the page's current form-value scrubber.
    let full = try JSONSerialization.jsonObject(
      with: JSONEncoder().encode(Envelope(context: context, details: context.details)))
    let rawLiteral = String(
      data: try JSONSerialization.data(withJSONObject: full), encoding: .utf8)!
    let literal =
      rawLiteral
      .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
      .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    guard literal.utf8.count <= 2_097_152,
      let safe = try await inspector.evaluate(
        "globalThis.__shaarInspectorCopy.sanitize(\(literal))")
    else {
      throw InspectorFailure(InspectorL10n.string("Detailed context exceeds the copy limit."))
    }
    let envelope = try JSONDecoder().decode(
      Envelope.self, from: JSONSerialization.data(withJSONObject: safe))
    context = envelope.context
    context.details = envelope.details
    guard inspector.isOpen, inspector.documentGeneration == generation,
      inspector.selection?.id == selection.id, context.valid
    else { throw CancellationError() }
    return context
  }

  func liveDiff(selectionID: Int) async throws -> InspectorCSSDiff {
    guard let inspector else { throw CancellationError() }
    // The form scrubber exempts structural selector fields. Rule text needs the full scrub.
    let raw = try await inspector.evaluate(
      """
      (()=>{
        const selection=globalThis.__shaarInspectorV2.read().selection;
        if(!selection?.locked||selection.id!==\(selectionID))return null;
        const rows=globalThis.__shaarInspectorStyles.diff();
        if(!rows.length)return [];
        return globalThis.__shaarInspectorCopy.sanitize(
          rows.map(({selector,...row})=>({...row,scope:selector}))
        ).map(({scope,...row})=>({...row,selector:scope}));
      })()
      """)
    guard let raw else { throw CancellationError() }
    return try InspectorCSSDiff.decode(raw)
  }

  func diagnostics() async throws -> InspectorAgentBundle.Diagnostics? {
    guard let inspector, let tools = inspector.pageTools, tools.active else { return nil }
    let rows = InspectorAgentBundle.Diagnostics(console: tools.console, requests: tools.requests)
    let literal = String(decoding: try JSONEncoder().encode(rows), as: UTF8.self)
    guard literal.utf8.count <= 524_288,
      let safe = try await inspector.evaluate(
        "globalThis.__shaarInspectorCopy.sanitize(\(literal))")
    else {
      throw InspectorFailure(InspectorL10n.string("Detailed context exceeds the copy limit."))
    }
    return try JSONDecoder().decode(
      InspectorAgentBundle.Diagnostics.self, from: JSONSerialization.data(withJSONObject: safe))
  }

  private struct Envelope: Codable {
    let context: Formatter.Context
    let details: Formatter.Details
  }

  func copyElement(to pasteboard: NSPasteboard = .general) async {
    await copy(.element, to: SystemInspectorClipboard(pasteboard))
  }

  func copyElement(to pasteboard: any InspectorClipboard) async {
    await copy(.element, to: pasteboard)
  }

  func copy(_ kind: CopyKind, to pasteboard: NSPasteboard = .general) async {
    await copy(kind, to: SystemInspectorClipboard(pasteboard))
  }

  func copy(_ kind: CopyKind, to pasteboard: any InspectorClipboard) async {
    guard !Task.isCancelled, !busy else { return }
    busy = true
    failure = nil
    status = nil
    defer { busy = false }
    let operation = revision
    let includeDetails = detailed
    do {
      let context = try await context(captureDetails: kind == .image ? false : includeDetails)
      guard let inspector else { throw CancellationError() }
      let generation = inspector.documentGeneration
      let png = try await privateScreenshot(of: context, required: kind == .image)
      guard operation == revision, inspector.isOpen, inspector.documentGeneration == generation,
        inspector.selection?.id == context.id
      else { throw CancellationError() }
      let file = try cachedScreenshot(png, tag: context.tag, isPrivate: inspector.isPrivate)
      var markdown = Formatter.element(
        context, detailed: includeDetails, screenshotPath: file?.path)
      if kind == .withNotes, !notes.isEmpty {
        markdown += "\n" + Formatter.notes(notes, detailed: includeDetails)
      }
      try Self.write(kind == .image ? nil : markdown, png: png, to: pasteboard)
      status = InspectorL10n.string(copiedStatus(kind: kind, hasImage: png != nil))
      inspector.presentation.copied(kind == .image ? "image" : "element")
    } catch {
      if operation == revision { failure = Self.failureMessage(for: error) }
    }
  }

  /// Text-only clients get a local path to the image. Private sessions skip the disk cache and
  /// send the image through the pasteboard only.
  func cachedScreenshot(_ png: Data?, tag: String, isPrivate: Bool) throws -> URL? {
    guard let png, !isPrivate else { return nil }
    return try screenshotCache.save(png, tag: tag)
  }

  private func copiedStatus(kind: CopyKind, hasImage: Bool) -> String {
    if kind == .image { return "Copied image to clipboard" }
    return hasImage ? "Copied element to clipboard" : "Copied element without a screenshot"
  }

  /// Captures the selected element with form controls masked. When the image is optional, a
  /// failed capture returns nil so the text context still reaches the clipboard; the image is
  /// dropped whenever the mask could not be verified, so private form values never leak into it.
  private func privateScreenshot(
    of context: Formatter.Context, required: Bool
  ) async throws -> Data? {
    guard let inspector else { throw CancellationError() }
    do {
      guard
        let token = try await inspector.evaluate(
          "globalThis.__shaarInspectorCopy.begin(\(context.id))") as? String
      else {
        throw InspectorFailure(InspectorL10n.string("The private element capture could not start."))
      }
      let tokenJSON = String(data: try JSONEncoder().encode(token), encoding: .utf8)!
      let png: Data
      do { png = try await inspector.styles.screenshot() } catch {
        _ = try? await inspector.evaluate(
          "globalThis.__shaarInspectorCopy?.end(\(tokenJSON)); true")
        throw error
      }
      guard
        try await inspector.evaluate("globalThis.__shaarInspectorCopy?.end(\(tokenJSON))") as? Bool
          == true
      else {
        throw InspectorFailure(
          InspectorL10n.string("The page changed during the private capture. Try again."))
      }
      return png
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      if required { throw error }
      return nil
    }
  }

  func addNote() async {
    guard !Task.isCancelled, !busy, notes.count < 50,
      !feedback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return }
    busy = true
    failure = nil
    status = nil
    defer { busy = false }
    let operation = revision
    let comment = feedback
    let selectedIntent = intent
    do {
      let value = try await context(captureDetails: true)
      guard operation == revision else { throw CancellationError() }
      append(context: value, feedback: comment, intent: selectedIntent)
      if feedback == comment { feedback = "" }
      status = InspectorL10n.string("Note added")
    } catch {
      if operation == revision { failure = Self.failureMessage(for: error) }
    }
  }

  func append(context: Formatter.Context, feedback: String, intent: Formatter.Intent) {
    guard context.valid, notes.count < 50,
      !feedback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return }
    notes.append(
      .init(
        id: UUID(), context: context, intent: intent,
        feedback: Formatter.text(feedback, limit: 2000)))
  }

  func delete(_ id: UUID) { notes.removeAll { $0.id == id } }
  func clear() {
    guard !notes.isEmpty else { return }
    clearedNotes = notes
    notes = []
    status = InspectorL10n.string("Notes cleared")
  }
  func undoClear() {
    let existing = Set(notes.map(\.id))
    let candidates = clearedNotes.filter { !existing.contains($0.id) }
    let restored = Array(candidates.prefix(max(0, 50 - notes.count)))
    notes = restored + notes
    clearedNotes = Array(candidates.dropFirst(restored.count))
    status =
      clearedNotes.isEmpty
      ? InspectorL10n.string("Notes restored")
      : InspectorL10n.string("Delete a note to restore the remaining cleared notes.")
  }

  func copyNotes(to pasteboard: NSPasteboard = .general) {
    copyNotes(to: SystemInspectorClipboard(pasteboard))
  }

  func copyNotes(to pasteboard: any InspectorClipboard) {
    guard !notes.isEmpty, !busy else { return }
    do {
      try Self.write(Formatter.notes(notes, detailed: detailed), png: nil, to: pasteboard)
      clear()
      status = InspectorL10n.string("Copied notes to clipboard")
      inspector?.presentation.copied("notes")
    } catch { failure = Self.failureMessage(for: error) }
  }

  static func failureMessage(for error: Error) -> String {
    if error is InspectorFailure || error is DeveloperModeFailure {
      return InspectorL10n.display(error.localizedDescription)
    }
    return InspectorL10n.string("Could not copy the selected element. Try again.")
  }

  static func write(_ markdown: String?, png: Data?, to pasteboard: any InspectorClipboard) throws {
    let text = NSPasteboardItem()
    if let markdown {
      text.setString(markdown, forType: .string)
      text.setString(markdown, forType: .init("net.daringfireball.markdown"))
    }
    if let png {
      guard png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]), NSBitmapImageRep(data: png) != nil
      else {
        throw InspectorFailure(InspectorL10n.string("The element image is invalid."))
      }
      text.setData(png, forType: .png)
    }
    pasteboard.clearContents()
    guard pasteboard.writeObjects([text]) else {
      throw InspectorFailure(InspectorL10n.string("The clipboard could not be written."))
    }
  }

  static func write(_ markdown: String?, png: Data?, to pasteboard: NSPasteboard) throws {
    try write(markdown, png: png, to: SystemInspectorClipboard(pasteboard))
  }
}
