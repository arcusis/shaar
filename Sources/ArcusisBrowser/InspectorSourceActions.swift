// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Foundation
import InspectorScripts
import Observation
import UniformTypeIdentifiers

struct InspectorSourceLocation: Equatable {
  let path: String
  let line: Int?
  let column: Int?

  static func parse(_ raw: String) -> Self? {
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard value.count <= 1024, !value.contains("\n"), !value.contains("\r") else { return nil }
    let local = value.hasPrefix("file://") ? String(value.dropFirst(7)) : value
    let parts = local.split(separator: ":", omittingEmptySubsequences: false)
    guard (1...3).contains(parts.count), let first = parts.first, first.hasPrefix("/"),
      !first.contains("\0"), !first.contains("?"), !first.contains("#"),
      parts.dropFirst().allSatisfy({ $0.count <= 7 && Int($0).map { $0 > 0 } == true })
    else { return nil }
    return .init(
      path: String(first), line: parts.count > 1 ? Int(parts[1]) : nil,
      column: parts.count > 2 ? Int(parts[2]) : nil)
  }

  /// Stack URLs can have a line appended after the query (e.g. Vite's cache key).
  /// Keep absolute filesystem references distinct from paths relative to the project.
  static func stackLocation(_ raw: String) -> Self? {
    guard raw.utf8.count <= 4096, !raw.contains("\\"),
      raw.rangeOfCharacter(from: .controlCharacters) == nil
    else { return nil }
    var value = raw
    var suffix = ""
    for _ in 0..<2 {
      guard let index = value.lastIndex(of: ":") else { break }
      let digits = value[value.index(after: index)...]
      guard !digits.isEmpty, digits.allSatisfy(\.isNumber) else { break }
      suffix = String(value[index...]) + suffix
      value.removeSubrange(index...)
    }
    value = String(value.prefix { $0 != "?" && $0 != "#" })
    var relative = false
    if value.hasPrefix("http://") || value.hasPrefix("https://") {
      guard let url = URL(string: value), InspectorNetworkFormatter.isLocalhost(url),
        url.user == nil, url.password == nil
      else { return nil }
      value = url.path(percentEncoded: true)
      relative = true
    } else if value.hasPrefix("file:///") {
      value.removeFirst("file://".count)
    } else if let scheme = ["webpack-internal://", "webpack://", "turbopack://"]
      .first(where: value.hasPrefix)
    {
      value.removeFirst(scheme.count)
      relative = true
    } else if !value.hasPrefix("/") {
      return nil
    }
    guard var path = value.removingPercentEncoding, !path.contains("\\"),
      path.rangeOfCharacter(from: .controlCharacters) == nil
    else { return nil }
    if path.hasPrefix("/@fs/") {
      path.removeFirst("/@fs".count)
      relative = false
    }
    var parts = path.split(separator: "/")
    guard !parts.contains("..") else { return nil }
    if relative {
      while let part = parts.first,
        part == "." || part == "[project]" || (part.hasPrefix("(") && part.hasSuffix(")"))
      {
        parts.removeFirst()
      }
    }
    guard !parts.isEmpty,
      let parsed = parse("/" + parts.joined(separator: "/") + suffix)
    else { return nil }
    return Self(
      path: relative ? String(parsed.path.dropFirst()) : parsed.path,
      line: parsed.line, column: parsed.column)
  }

  static func resolveStackSource(_ raw: String, roots: InspectorWorkspaceRoots) -> Self? {
    guard let source = stackLocation(raw) else { return nil }
    let absolute = source.path.hasPrefix("/")
    for root in roots.roots {
      let candidate = absolute ? source : source.under(root)
      guard let path = roots.confirmedPath(for: candidate), path.hasPrefix(root + "/"),
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isRegularFileKey])
          .isRegularFile) == true
      else { continue }
      return Self(path: path, line: source.line, column: source.column)
    }
    return nil
  }

  func under(_ root: String) -> Self {
    Self(path: root + "/" + path, line: line, column: column)
  }

  func editorURL(_ editor: InspectorSourceEditor) -> URL? {
    guard editor != .showOnly else { return nil }
    if editor == .xcode { return URL(fileURLWithPath: path) }
    if editor == .idea {
      var value = URLComponents()
      value.scheme = "idea"
      value.host = "open"
      value.queryItems = [URLQueryItem(name: "file", value: path)]
      if let line { value.queryItems?.append(.init(name: "line", value: String(line))) }
      if let column { value.queryItems?.append(.init(name: "column", value: String(column))) }
      return value.url
    }
    var value = URLComponents()
    value.scheme = editor.rawValue
    value.host = "file"
    value.path = path + (line.map { ":\($0)" } ?? "") + (column.map { ":\($0)" } ?? "")
    return value.url
  }
}

enum InspectorSourceEditor: String, CaseIterable, Identifiable {
  static let defaultsKey = "inspectorSourceEditor"

  case vscode, cursor, zed, idea, xcode, showOnly
  var id: String { rawValue }
  var label: String {
    switch self {
    case .vscode: "VS Code"
    case .cursor: "Cursor"
    case .zed: "Zed"
    case .idea: "JetBrains"
    case .xcode: "Xcode"
    case .showOnly: InspectorL10n.string("Show location")
    }
  }
}

@MainActor @Observable
final class InspectorSourceActions {
  @ObservationIgnored weak var inspector: InspectorModel?
  private(set) var busy = false
  private(set) var failure: String?
  private(set) var location: String?
  @ObservationIgnored private var revision = 0
  private let defaults: UserDefaults
  @ObservationIgnored var workspaceRoots: InspectorWorkspaceRoots
  @ObservationIgnored var chooseWorkspaceFolder: @MainActor (InspectorSourceLocation) -> URL? =
    InspectorWorkspacePrompt.chooseFolder
  @ObservationIgnored var openEditor:
    @MainActor (InspectorSourceLocation, InspectorSourceEditor) -> Bool =
      InspectorSourceActions.openLocation

  init(inspector: InspectorModel, defaults: UserDefaults = .standard) {
    self.inspector = inspector
    self.defaults = defaults
    workspaceRoots = InspectorWorkspaceRoots(
      defaults: defaults, persistsConfirmations: !inspector.isPrivate)
  }

  static func openLocation(_ location: InspectorSourceLocation, editor: InspectorSourceEditor)
    -> Bool
  {
    guard let url = location.editorURL(editor) else { return false }
    if editor == .xcode {
      let workspace = NSWorkspace.shared
      if let app = workspace.urlForApplication(withBundleIdentifier: "com.apple.dt.Xcode") {
        workspace.open(
          [url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        return true
      }
      // Only fall back to a default handler for text. Never launch a page-named executable.
      guard
        (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType?.conforms(to: .text))
          == true
      else { return false }
    }
    return NSWorkspace.shared.open(url)
  }

  private var preferredEditor: InspectorSourceEditor {
    InspectorSourceEditor(
      rawValue: defaults.string(forKey: InspectorSourceEditor.defaultsKey) ?? "vscode")
      ?? .vscode
  }

  func openStackSource(_ raw: String) -> Bool {
    guard let source = InspectorSourceLocation.stackLocation(raw), preferredEditor != .showOnly
    else { return false }
    if InspectorSourceLocation.resolveStackSource(raw, roots: workspaceRoots) == nil {
      guard let folder = chooseWorkspaceFolder(source) else { return false }
      let candidate = source.path.hasPrefix("/") ? source : source.under(folder.path)
      guard FileManager.default.fileExists(atPath: candidate.path),
        workspaceRoots.confirm(folder, containing: candidate)
      else { return false }
    }
    guard let confirmed = InspectorSourceLocation.resolveStackSource(raw, roots: workspaceRoots)
    else { return false }
    return openEditor(confirmed, preferredEditor)
  }

  func cancel() {
    revision += 1
    failure = nil
    location = nil
  }

  private struct Hint: Decodable {
    let source: String
    let component: String
    let chain: [String]
    let kind: String
  }

  private func hint(_ inspector: InspectorModel) async throws -> Hint? {
    _ = try await inspector.evaluate(InspectorSourceScript.install)
    guard let raw = try await inspector.evaluate("globalThis.__shaarInspectorSource.resolve()")
    else { return nil }
    let data = try JSONSerialization.data(withJSONObject: raw)
    guard data.count <= 8192, let literal = String(data: data, encoding: .utf8),
      let sanitized = try await inspector.evaluate(
        "globalThis.__shaarInspectorCopy.sanitize(\(literal))")
    else { return nil }
    return try JSONDecoder().decode(
      Hint.self, from: JSONSerialization.data(withJSONObject: sanitized))
  }

  func open() async {
    guard !Task.isCancelled, !busy, let inspector, inspector.aiCopy.canCopy else { return }
    busy = true
    failure = nil
    location = nil
    defer { busy = false }
    let operation = revision
    let generation = inspector.documentGeneration
    do {
      let context = try await inspector.aiCopy.context(captureDetails: false)
      let result = try await hint(inspector)
      guard revision == operation, inspector.documentGeneration == generation,
        inspector.selection?.id == context.id
      else { return }
      let source = result.flatMap { $0.source.isEmpty ? nil : $0.source } ?? context.source
      guard InspectorAIFormatter.available(source) else {
        failure = InspectorL10n.string("Source location is not exposed for this element.")
        return
      }
      location = InspectorL10n.display(InspectorAIFormatter.url(source))
      if let local = InspectorSourceLocation.parse(source),
        openInWorkspace(local, editor: preferredEditor)
      {
        location = nil
      }
    } catch {
      if operation == revision { failure = Self.failureMessage(for: error) }
    }
  }

  /// Opens the file only when it sits under a project folder the user confirmed. The path comes
  /// from page DOM attributes, so an unconfirmed path asks the user to pick its project folder.
  func openInWorkspace(_ local: InspectorSourceLocation, editor: InspectorSourceEditor) -> Bool {
    guard editor != .showOnly else { return false }
    guard let confirmed = confirmedLocation(local) else {
      failure = InspectorL10n.string("This file is outside a project folder you confirmed.")
      return false
    }
    return openEditor(confirmed, editor)
  }

  private func confirmedLocation(_ local: InspectorSourceLocation) -> InspectorSourceLocation? {
    if let path = workspaceRoots.confirmedPath(for: local) {
      return .init(path: path, line: local.line, column: local.column)
    }
    guard let folder = chooseWorkspaceFolder(local),
      workspaceRoots.confirm(folder, containing: local),
      let path = workspaceRoots.confirmedPath(for: local)
    else { return nil }
    return .init(path: path, line: local.line, column: local.column)
  }

  func copyForAgent(
    _ part: InspectorAgentBundle.Part = .full, to pasteboard: NSPasteboard = .general
  ) async {
    guard !Task.isCancelled, !busy, let inspector, inspector.aiCopy.canCopy else { return }
    busy = true
    failure = nil
    location = nil
    defer { busy = false }
    let operation = revision
    let generation = inspector.documentGeneration
    do {
      var context = try await inspector.aiCopy.context(captureDetails: false)
      var locator = ""
      if part == .full || part == .element {
        if let result = try? await hint(inspector) {
          if !result.source.isEmpty { context.source = result.source }
          if !result.chain.isEmpty { context.components = result.chain }
        }
        guard !Task.isCancelled, revision == operation, inspector.documentGeneration == generation,
          inspector.selection?.id == context.id
        else { return }
        locator = try await safeLocator(inspector)
      }
      let diagnostics = part == .full ? try await inspector.aiCopy.diagnostics() : nil
      let diff =
        part == .element
        ? InspectorCSSDiff() : try await inspector.aiCopy.liveDiff(selectionID: context.id)
      guard !Task.isCancelled, revision == operation, inspector.documentGeneration == generation,
        inspector.aiCopy.canCopy, inspector.selection?.id == context.id
      else { return }
      let developer =
        inspector.pageTools?.developer ?? inspector.engine?.developerModels[inspector.target.tabID]
      let markdown = InspectorAgentBundle.markdown(
        context, locator: locator, diff: diff, diagnostics: diagnostics,
        simulation: developer?.simulation, part: part)
      guard !markdown.isEmpty else { return }
      try InspectorAICopyModel.write(markdown, png: nil, to: pasteboard)
      inspector.presentation.copied(
        part == .full || part == .element ? "agent context" : "Style Diff")
    } catch {
      if operation == revision { failure = Self.failureMessage(for: error) }
    }
  }

  static func failureMessage(for error: Error) -> String {
    if let message = (error as? InspectorFailure)?.errorDescription
      ?? (error as? DeveloperModeFailure)?.errorDescription
    {
      return InspectorL10n.display(message)
    }
    return InspectorL10n.string("Could not get the source details. Try again.")
  }

  private func safeLocator(_ inspector: InspectorModel) async throws -> String {
    guard let candidate = inspector.selection?.playwright, candidate.count <= 16_384 else {
      return ""
    }
    let literal = String(data: try JSONEncoder().encode(["locator": candidate]), encoding: .utf8)!
    let result = try await inspector.evaluate(
      "globalThis.__shaarInspectorCopy.sanitize(\(literal))")
    return (result as? [String: String])?["locator"] ?? ""
  }
}
