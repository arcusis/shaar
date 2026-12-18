// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import ChromiumBridgeVerification
import SwiftUI

@testable import ArcusisBrowser

/// Saves a loopback page in both formats through the engine's save-page job (#2994) in a hidden
/// host. The save panel needs a visible window, so the probe passes the paths the panel would
/// return to the same runtime call the menu command makes. It checks the File menu item and its
/// Control-Command-S shortcut, each file's contents, and that each save shows in the Download
/// Library, then renders the File menu, the panel's Format choices and the Download Library.
@MainActor
final class SavePageProbe {
  private let runtime: ARCShaarRuntime
  private let host: NativeBrowserHost
  private let workspace: BrowserWorkspaceStore
  private let store: BrowserStore
  private let output: URL
  private let dataRoot: URL
  private let saveRoot: URL
  private let pageURL: URL
  private var checks: [String: Bool] = [
    "pageReady": false,
    "menuItem": false,
    "shortcut": false,
    "menuEnabled": false,
    "menuLocalized": false,
    "htmlOnlySaved": false,
    "htmlOnlyInLibrary": false,
    "singleFileSaved": false,
    "singleFileInLibrary": false,
    "fileMenuScreenshot": false,
    "formatScreenshot": false,
    "libraryScreenshot": false,
    "windowsHidden": false,
  ]
  private var strings: [String: String] = [:]
  private var files: [String: [String: Any]] = [:]
  private var visibleWindows: [[String: String]] = []
  private var step = "launch"
  private var error: String?
  private var finished = false

  private init(arguments: [String]) throws {
    func value(after flag: String) throws -> String {
      guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1)
      else { throw Failure("Missing \(flag).") }
      return arguments[index + 1]
    }
    let framework = URL(filePath: try value(after: "--probe-framework"))
    guard let executable = Bundle.main.executableURL,
      ShaarFirstTabProbe.isBundledFramework(framework, for: executable)
    else { throw Failure("The probe requires Shaar Verification.app and its bundled engine.") }
    guard let page = URL(string: try value(after: "--probe-url")),
      PlatformPromptProbeConfiguration.acceptsPageURL(page)
    else { throw Failure("The probe requires an authored loopback page.") }
    pageURL = page
    output = URL(filePath: try value(after: "--probe-output"))
    dataRoot = URL(filePath: try value(after: "--probe-data-dir"), directoryHint: .isDirectory)
    saveRoot = dataRoot.appending(path: "Saved Pages", directoryHint: .isDirectory)
    guard
      let selected = try NativeBrowserHost.makeRuntime(frameworkURL: framework)
        as? ARCShaarRuntime
    else { throw Failure("The backend selector did not construct the Shaar runtime.") }
    runtime = selected
    workspace = try BrowserWorkspaceStore()
    guard let window = workspace.workspace.windows.first,
      let store = workspace.stores[window.id]
    else { throw Failure("The fresh workspace has no browser window.") }
    self.store = store
    store.perform(.open(pageURL))
    host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
      presentation: .hiddenProbe)
  }

  static func run(arguments: [String]) -> Int32 {
    do {
      return try SavePageProbe(arguments: arguments).run()
    } catch {
      FileHandle.standardError.write(Data("Save page probe: \(error.localizedDescription)\n".utf8))
      return 1
    }
  }

  private func run() -> Int32 {
    runtime.onReady = { [weak self] in
      guard let self else { return }
      do {
        try self.host.restore()
        Task { await self.scenario() }
      } catch {
        self.finish("Browser host restore failed: \(error)")
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in
      guard let self, !self.finished else { return }
      self.finish("Timed out at \(self.step).")
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 110) { [weak self] in
      self?.writeReport(passed: false)
      exit(1)
    }
    let result = runtime.run(withDataDirectory: dataRoot.appending(path: "Chromium"), testing: true)
    let passed = error == nil && result == 0 && checks.values.allSatisfy { $0 }
    writeReport(passed: passed)
    host.detach()
    return passed ? 0 : 1
  }

  private func scenario() async {
    guard let context = host.contexts.values.first,
      let tab = store.session.selectedSpace.selectedTabID
    else { return finish("The hidden host has no window or tab.") }
    step = "page"
    guard await wait(seconds: 25, { self.pageLoaded(tab) }) else {
      return finish("The page did not load.")
    }
    checks["pageReady"] = true
    checks["windowsHidden"] = windowsHidden()

    step = "menu"
    checkMenu()
    do {
      try FileManager.default.createDirectory(at: saveRoot, withIntermediateDirectories: true)
    } catch {
      return finish("Could not create the save folder: \(error.localizedDescription)")
    }
    let profileID = store.session.selectedSpace.profileID

    for format in [SavePageFormat.htmlOnly, .singleFile] {
      step = "\(format)"
      let name = format == .htmlOnly ? "Saved Page.html" : "Saved Page.mhtml"
      let target = saveRoot.appending(path: name)
      guard
        runtime.savePage(
          tabID: tab.uuidString, windowID: context.nativeID, profileID: profileID.uuidString,
          to: target, format: format.engineFormat)
      else { return finish("The engine refused to save the page as \(format).") }
      let key = format == .htmlOnly ? "htmlOnly" : "singleFile"
      checks["\(key)Saved"] = await waitForFile(target, format: format, key: key)
      checks["\(key)InLibrary"] = await wait(seconds: 15) {
        self.libraryHasFinishedItem(at: target, engine: context.engine, profileID: profileID)
      }
    }
    checks["windowsHidden"] = checks["windowsHidden"] == true && windowsHidden()

    step = "screenshots"
    checks["fileMenuScreenshot"] = await renderFileMenu()
    checks["formatScreenshot"] = await renderFormatChoices()
    checks["libraryScreenshot"] = await render(
      LibraryDownloadsView(store: store, profileID: profileID, mediaOnly: false)
        .shellLocalization(),
      size: NSSize(width: 720, height: 420), name: "download-library.png")
    checks["windowsHidden"] = checks["windowsHidden"] == true && windowsHidden()
    finish(nil)
  }

  // MARK: - Checks

  private func pageLoaded(_ tab: UUID) -> Bool {
    ShaarFirstTabProbe.matchesRequestedURL(
      store.session.page(forTabID: tab)?.tab.url, requested: pageURL)
      && store.session.page(forTabID: tab)?.tab.title == "Save me"
  }

  private func checkMenu() {
    guard let item = host.menuItem(for: .savePage) else { return }
    checks["menuItem"] = item.menu?.supermenu != nil
    checks["shortcut"] =
      item.keyEquivalent == "s"
      && item.keyEquivalentModifierMask.intersection(.deviceIndependentFlagsMask)
        == [.command, .control]
    checks["menuEnabled"] = host.validateMenuItem(item)
    let language = BrowserLanguage.currentLaunchLanguage
    let expected = ShellL10n.string("Save Page As…")
    strings = [
      "language": language.localeIdentifier,
      "menuTitle": item.title,
      "shortcut": Self.shortcutLabel(item),
      "htmlOnly": SavePageFormat.htmlOnly.title,
      "singleFile": SavePageFormat.singleFile.title,
    ]
    let hebrew = [item.title, SavePageFormat.htmlOnly.title, SavePageFormat.singleFile.title]
      .allSatisfy { $0.unicodeScalars.contains { (0x0590...0x05FF).contains($0.value) } }
    checks["menuLocalized"] =
      item.title == expected
      && (language.localeIdentifier.hasPrefix("he") ? hebrew : item.title == "Save Page As…")
  }

  /// Waits for the saved file and checks it holds the page in the asked format.
  private func waitForFile(_ url: URL, format: SavePageFormat, key: String) async -> Bool {
    var text = ""
    let complete = await wait(seconds: 20) {
      guard let data = try? Data(contentsOf: url), !data.isEmpty else { return false }
      text = String(decoding: data, as: UTF8.self)
      return text.contains("save-page-marker")
        && (format == .htmlOnly || text.contains("save-page-style-marker"))
    }
    let partial =
      (try? FileManager.default.contentsOfDirectory(
        atPath: saveRoot.path(percentEncoded: false))) ?? []
    files[key] = [
      "path": url.path(percentEncoded: false),
      "bytes": text.utf8.count,
      "multipart": text.contains("multipart/related"),
      "stylesheetEmbedded": text.contains("save-page-style-marker"),
      "folderEntries": partial.sorted(),
    ]
    switch format {
    case .htmlOnly:
      return complete && text.lowercased().contains("<html") && !text.contains("multipart/related")
    case .singleFile:
      return complete && text.contains("multipart/related")
    }
  }

  private func libraryHasFinishedItem(at url: URL, engine: BrowserEngine, profileID: UUID)
    -> Bool
  {
    let target = url.standardizedFileURL.resolvingSymlinksInPath()
    return engine.downloads.libraryItems(in: profileID).contains {
      $0.state == .finished
        && $0.fileURL?.standardizedFileURL.resolvingSymlinksInPath() == target
    }
  }

  static func shortcutLabel(_ item: NSMenuItem) -> String {
    ShortcutCatalog.Entry(
      menu: "", title: "", key: item.keyEquivalent,
      modifiers: item.keyEquivalentModifierMask.intersection(.deviceIndependentFlagsMask)
    ).displayKeys
  }

  // MARK: - Screenshots

  /// The File menu as the host built it: each item's title, state and shortcut. A real menu
  /// needs a visible window, so this draws the items of the installed menu instead.
  private func renderFileMenu() async -> Bool {
    guard let file = host.menuItem(for: .savePage)?.menu else { return false }
    let rows = file.items.map { item in
      FileMenuRow(
        title: item.isSeparatorItem ? nil : item.title,
        shortcut: item.keyEquivalent.isEmpty ? "" : Self.shortcutLabel(item),
        enabled: item.isSeparatorItem || host.validateMenuItem(item),
        highlighted: item.representedObject as? String == BrowserMenuCommand.savePage.rawValue)
    }
    return await render(
      FileMenuImage(title: file.title, rows: rows).shellLocalization(),
      size: NSSize(width: 340, height: CGFloat(rows.count) * 22 + 44), name: "file-menu.png")
  }

  /// The save panel's Format pop-up, opened: its label and the choices it offers, with the
  /// default selected. A configured `NSSavePanel` shows its accessory row in a window of its
  /// own, so the probe draws the same strings instead (`SavePageCommandTests` cover the panel).
  private func renderFormatChoices() async -> Bool {
    let titles = SavePageFormat.allCases.map(\.title)
    strings["formatChoices"] = titles.joined(separator: " | ")
    let rows = SavePageFormat.allCases.map { format in
      FileMenuRow(
        title: format.title, shortcut: "", enabled: true, highlighted: format == .singleFile)
    }
    let image = FileMenuImage(title: ShellL10n.string("Format:"), rows: rows).shellLocalization()
    return await render(
      image, size: NSSize(width: 340, height: CGFloat(rows.count) * 22 + 44),
      name: "save-format.png")
  }

  private func render<V: View>(_ view: V, size: NSSize, name: String) async -> Bool {
    let hosting = NSHostingView(
      rootView: view.frame(width: size.width, height: size.height)
        .background(Color(nsColor: .windowBackgroundColor)))
    let window = offscreenWindow(size: size)
    window.contentView = hosting
    defer { window.close() }
    try? await Task.sleep(for: .milliseconds(300))
    hosting.layoutSubtreeIfNeeded()
    return write(hosting, name: name)
  }

  private func offscreenWindow(size: NSSize) -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    return window
  }

  private func write(_ view: NSView, name: String) -> Bool {
    view.layoutSubtreeIfNeeded()
    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
    view.cacheDisplay(in: view.bounds, to: bitmap)
    guard let png = bitmap.representation(using: .png, properties: [:]) else { return false }
    let url = output.deletingLastPathComponent().appending(path: name)
    return (try? png.write(to: url, options: .atomic)) != nil
  }

  // MARK: - Ending

  private func wait(seconds: Double, _ condition: () -> Bool) async -> Bool {
    for _ in 0..<Int(seconds * 10) {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return condition()
  }

  private func finish(_ message: String?) {
    guard !finished else { return }
    finished = true
    error = message
    writeReport(passed: false)
    for context in host.contexts.values { _ = runtime.closeWindowID(context.nativeID) }
    runtime.quit()
  }

  private func windowsHidden() -> Bool {
    let visible = NSApp.windows.filter(\.isVisible)
    for window in visible {
      visibleWindows.append([
        "step": step, "class": String(describing: type(of: window)), "title": window.title,
        "frame": NSStringFromRect(window.frame),
      ])
    }
    return visible.isEmpty
  }

  private func writeReport(passed: Bool) {
    let report: [String: Any] = [
      "schemaVersion": 1,
      "probeMode": "save-page",
      "passed": passed,
      "checks": checks,
      "strings": strings,
      "files": files,
      "visibleWindows": visibleWindows,
      "step": step,
      "error": error ?? "",
    ]
    do {
      try FileManager.default.createDirectory(
        at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
      let data = try JSONSerialization.data(
        withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
      try data.write(to: output, options: .atomic)
    } catch {
      FileHandle.standardError.write(Data("Save page report failed: \(error)\n".utf8))
    }
  }

  private struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
  }
}

/// One row of the drawn File menu. A nil title is a separator.
struct FileMenuRow: Identifiable {
  let id = UUID()
  let title: String?
  let shortcut: String
  let enabled: Bool
  let highlighted: Bool
}

/// A drawing of the installed File menu's items, for the probe's screenshot.
struct FileMenuImage: View {
  let title: String
  let rows: [FileMenuRow]

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(title).font(.headline).padding(.horizontal, 12).padding(.vertical, 8)
      ForEach(rows) { row in
        if let text = row.title {
          HStack {
            Text(text)
            Spacer()
            Text(row.shortcut).monospaced()
          }
          .padding(.horizontal, 12)
          .frame(height: 22)
          .foregroundStyle(foreground(row))
          .background(row.highlighted ? Color.accentColor : .clear)
        } else {
          Divider().padding(.vertical, 5)
        }
      }
      Spacer(minLength: 0)
    }
  }

  private func foreground(_ row: FileMenuRow) -> Color {
    if row.highlighted { return .white }
    return row.enabled ? .primary : .secondary
  }
}
