// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import ChromiumBridgeVerification
import Foundation

@testable import ArcusisBrowser

/// Connects the DevTools Server log panel (#1594) in the engine's own frontend and checks that
/// log lines reach the inspected page's Console. The system open panel needs a visible window,
/// so the probe records whether the frontend has `showOpenFilePicker`, then answers it with a
/// log file stand-in whose contents grow while the tap reads it.
@MainActor
final class ServerLogProbe {
  private let runtime: ARCShaarRuntime
  private let host: NativeBrowserHost
  private let workspace: BrowserWorkspaceStore
  private let store: BrowserStore
  private let output: URL
  private let dataRoot: URL
  private let pageURL: URL
  private var checks: [String: Bool] = [
    "pageReady": false,
    "devToolsOpen": false,
    "panelRegistered": false,
    "filePickerAvailable": false,
    "connected": false,
    "startupLinesInConsole": false,
    "appendedLineInConsole": false,
    "pageMessageKept": false,
    "panelScreenshot": false,
    "consoleScreenshot": false,
    "windowsHidden": false,
  ]
  private var evidence: [String: Any] = [:]
  private var step = "launch"
  private var error: String?
  private var finished = false

  static let logName = "dev.log"
  static let startupLines = ["server: listening on 3000", "server: compiled in 412ms"]
  static let appendedLine = "GET /api/user 500 in 41ms"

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
      return try ServerLogProbe(arguments: arguments).run()
    } catch {
      FileHandle.standardError.write(Data("Server log probe: \(error.localizedDescription)\n".utf8))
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
    DispatchQueue.main.asyncAfter(deadline: .now() + 100) { [weak self] in
      guard let self, !self.finished else { return }
      self.finish("Timed out at \(self.step).")
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in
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
    let identity = tab.uuidString
    step = "page"
    guard
      await wait(seconds: 25, {
        ShaarFirstTabProbe.matchesRequestedURL(
          self.store.session.page(forTabID: tab)?.tab.url, requested: self.pageURL)
          && self.store.session.page(forTabID: tab)?.tab.title == "Server log"
      })
    else { return finish("The page did not load.") }
    checks["pageReady"] = true

    step = "devtools"
    guard context.engine.openChromiumDeveloperTools(for: tab) else {
      return finish("The engine did not open DevTools.")
    }
    checks["devToolsOpen"] = await wait(seconds: 15) {
      self.runtime.devToolsView(forTabID: identity) != nil
    }
    step = "frontend"
    var ready: [String: Any]?
    _ = await poll(seconds: 30) {
      ready = await self.frontend(identity, Self.readyScript)
      return ready?["panel"] as? Bool == true && ready?["console"] as? Bool == true
    }
    evidence["frontend"] = ready ?? [:]
    checks["panelRegistered"] = ready?["panel"] as? Bool == true
    checks["filePickerAvailable"] = ready?["picker"] as? String == "function"
    guard checks["panelRegistered"] == true else {
      return finish("The Server log panel is not registered in the engine's DevTools.")
    }

    step = "connect"
    let connected = await frontend(identity, Self.connectScript)
    evidence["connect"] = connected ?? [:]
    checks["connected"] = (connected?["status"] as? String)?.contains(Self.logName) == true
    var messages: [[String: Any]] = []
    checks["startupLinesInConsole"] = await poll(seconds: 10) {
      messages = await self.consoleMessages(identity)
      return Self.startupLines.allSatisfy { line in Self.serverLine(line, in: messages) }
    }
    checks["panelScreenshot"] = await capture(identity, name: "server-log-panel.png")

    step = "append"
    _ = await frontend(
      identity,
      "(()=>{window.__shaarProbeLog.text+=\(Self.jsString(Self.appendedLine + "\n"));return true})()"
    )
    checks["appendedLineInConsole"] = await poll(seconds: 10) {
      messages = await self.consoleMessages(identity)
      return Self.serverLine(Self.appendedLine, in: messages)
    }
    checks["pageMessageKept"] = messages.contains {
      $0["text"] as? String == "page: app booted" && $0["url"] as? String != Self.logURL
    }
    evidence["consoleMessages"] = messages

    step = "console"
    _ = await frontend(identity, Self.showConsoleScript)
    try? await Task.sleep(for: .milliseconds(500))
    checks["consoleScreenshot"] = await capture(identity, name: "console.png")
    _ = await frontend(identity, Self.disconnectScript)
    checks["windowsHidden"] = NSApp.windows.allSatisfy { !$0.isVisible }
    _ = runtime.closeDevTools(forTabID: identity)
    finish(nil)
  }

  // MARK: - Frontend scripts

  static let logURL = "server-log:///\(logName)"

  static func serverLine(_ line: String, in messages: [[String: Any]]) -> Bool {
    messages.contains {
      $0["text"] as? String == line && $0["url"] as? String == logURL
        && $0["source"] as? String == "other" && $0["level"] as? String == "info"
    }
  }

  static func jsString(_ value: String) -> String {
    let data = try? JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)
    return data.map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
  }

  static let readyScript = """
    (async()=>{try{const UI=await import('./ui/legacy/legacy.js');
    const manager=UI.ViewManager.ViewManager.instance();
    return {panel:!!manager.view('shaar-server-log'),console:!!manager.view('console'),
    picker:typeof window.showOpenFilePicker,location:location.href};}
    catch(error){return {error:String(error)};}})()
    """

  /// Answers the panel's open request with a stand-in for the picked file, then connects
  /// through the panel's own Connect action.
  static var connectScript: String {
    let initial = jsString(startupLines.joined(separator: "\n") + "\n")
    return """
      (async()=>{const UI=await import('./ui/legacy/legacy.js');
      window.__shaarProbeLog={text:\(initial)};
      const handle={kind:'file',name:\(jsString(logName)),getFile:async()=>
      new File([window.__shaarProbeLog.text],\(jsString(logName)),{type:'text/plain'})};
      window.showOpenFilePicker=async()=>[handle];
      const manager=UI.ViewManager.ViewManager.instance();
      await manager.showView('shaar-server-log');
      const panel=await manager.view('shaar-server-log').widget();
      await panel.connectLogFile();
      await new Promise(resolve=>setTimeout(resolve,300));
      const status=panel.contentElement.querySelector('.server-log-status');
      return {status:status?status.textContent.trim():'',state:panel.tap.state};})()
      """
  }

  static let messagesScript = """
    (async()=>{const SDK=await import('./core/sdk/sdk.js');
    const target=SDK.TargetManager.TargetManager.instance().primaryPageTarget();
    const model=target&&target.model(SDK.ConsoleModel.ConsoleModel);
    return (model?model.messages():[]).map(message=>({text:message.messageText,
    url:message.url||'',source:message.source,level:message.level}));})()
    """

  static let showConsoleScript = """
    (async()=>{const UI=await import('./ui/legacy/legacy.js');
    await UI.ViewManager.ViewManager.instance().showView('console');return true;})()
    """

  static let disconnectScript = """
    (async()=>{const UI=await import('./ui/legacy/legacy.js');
    const panel=await UI.ViewManager.ViewManager.instance().view('shaar-server-log').widget();
    panel.tap.disconnect();return panel.tap.state.kind;})()
    """

  private func consoleMessages(_ tab: String) async -> [[String: Any]] {
    let json: String? = await withCheckedContinuation { continuation in
      runtime.evaluateProbeDevToolsFrontend(forTabID: tab, script: Self.messagesScript) {
        continuation.resume(returning: $0)
      }
    }
    guard let data = json?.data(using: .utf8),
      let value = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
    else { return [] }
    return value
  }

  private func frontend(_ tab: String, _ script: String) async -> [String: Any]? {
    let json: String? = await withCheckedContinuation { continuation in
      runtime.evaluateProbeDevToolsFrontend(forTabID: tab, script: script) {
        continuation.resume(returning: $0)
      }
    }
    guard let data = json?.data(using: .utf8) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed))
      as? [String: Any]
  }

  private func capture(_ tab: String, name: String) async -> Bool {
    let png: Data? = await withCheckedContinuation { continuation in
      runtime.captureProbeDevToolsFrontend(forTabID: tab) { continuation.resume(returning: $0) }
    }
    guard let png else { return false }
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

  private func poll(seconds: Double, _ condition: () async -> Bool) async -> Bool {
    let deadline = Date.now.addingTimeInterval(seconds)
    while Date.now < deadline {
      if await condition() { return true }
      try? await Task.sleep(for: .milliseconds(250))
    }
    return await condition()
  }

  private func finish(_ message: String?) {
    guard !finished else { return }
    finished = true
    error = message
    writeReport(passed: false)
    for context in host.contexts.values { _ = runtime.closeWindowID(context.nativeID) }
    runtime.quit()
  }

  private func writeReport(passed: Bool) {
    let report: [String: Any] = [
      "schemaVersion": 1,
      "probeMode": "server-log",
      "passed": passed,
      "checks": checks,
      "evidence": evidence,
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
      FileHandle.standardError.write(Data("Server log report failed: \(error)\n".utf8))
    }
  }

  private struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
  }
}
