// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Foundation

@testable import ArcusisBrowser

enum ExtensionUpdateProbeEvidence: Equatable {
  case waiting
  case passed
  case failed(String)

  static func evaluate(
    installed: [ManagedExtension], extensionID: String, expectedVersion: String,
    windowsHidden: Bool
  ) -> ExtensionUpdateProbeEvidence {
    guard windowsHidden else { return .failed("A window became visible during the probe.") }
    guard let fixture = installed.first(where: { $0.id == extensionID }) else { return .waiting }
    return fixture.version == expectedVersion ? .passed : .waiting
  }
}

/// Hidden check that the engine's extension updater installs a newer CRX from a loopback
/// update server. The runner installs the old version first, then restarts the engine.
@MainActor
final class ExtensionUpdateProbe {
  private let runtime: ARCShaarRuntime
  private let host: NativeBrowserHost
  private let manager: ExtensionManagerModel
  private let output: URL
  private let dataRoot: URL
  private let extensionID: String
  private let expectedVersion: String
  private var finished = false
  private var passed = false
  private var observedVersions: [String] = []
  private var polls = 0

  private init(arguments: [String]) throws {
    func value(after flag: String) throws -> String {
      guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1)
      else { throw Failure("Missing \(flag).") }
      return arguments[index + 1]
    }

    let framework = URL(filePath: try value(after: "--probe-framework"))
    guard let executable = Bundle.main.executableURL,
      ShaarFirstTabProbe.isBundledFramework(framework, for: executable)
    else {
      throw Failure(
        "The extension update probe requires Shaar Verification.app and its bundled Chromium framework."
      )
    }
    output = URL(filePath: try value(after: "--probe-output"))
    dataRoot = URL(filePath: try value(after: "--probe-data-dir"), directoryHint: .isDirectory)
    extensionID = try value(after: "--probe-extension-id")
    expectedVersion = try value(after: "--probe-expected-version")
    guard extensionID.count == 32, extensionID.allSatisfy({ ("a"..."p").contains($0) }) else {
      throw Failure("The extension ID must be 32 letters from a to p.")
    }
    guard let page = URL(string: try value(after: "--probe-page-url")),
      page.scheme == "http", page.host == "127.0.0.1"
    else { throw Failure("The probe page must be a loopback http URL.") }
    let selected = try NativeBrowserHost.makeRuntime(frameworkURL: framework)
    guard let selected = selected as? ARCShaarRuntime else {
      throw Failure("The backend selector did not construct the Shaar runtime.")
    }
    runtime = selected
    let workspace = try BrowserWorkspaceStore()
    guard let window = workspace.workspace.windows.first,
      let store = workspace.stores[window.id]
    else { throw Failure("The workspace has no browser window.") }
    store.perform(.open(page))
    guard let id = store.session.selectedSpace.selectedTabID,
      let owner = store.session.profileID(forTabID: id)
    else { throw Failure("The workspace did not create its first tab.") }
    let preferences = BrowserPreferencesStore()
    // The model cache holds models weakly; keep this one for the whole probe.
    manager = ExtensionManagerModel.shared(
      runtime: runtime, preferences: preferences, profileID: owner)
    host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
      preferences: preferences, presentation: .hiddenProbe)
  }

  static func run(arguments: [String]) -> Int32 {
    do {
      return try ExtensionUpdateProbe(arguments: arguments).run()
    } catch {
      FileHandle.standardError.write(
        Data("Extension update probe: \(error.localizedDescription)\n".utf8))
      return 1
    }
  }

  private func run() -> Int32 {
    runtime.onReady = { [weak self] in
      guard let self else { return }
      do {
        try self.host.restore()
        self.schedulePoll()
      } catch {
        self.finish(error: "Browser host restore failed: \(error)")
      }
    }
    let timeout = "Timed out waiting for extension version \(expectedVersion)."
    DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
      self?.finish(error: timeout)
    }
    let result = runtime.run(
      withDataDirectory: dataRoot.appending(path: "Chromium"), testing: true)
    host.detach()
    return passed && result == 0 ? 0 : 1
  }

  private func schedulePoll() {
    guard !finished else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
      self?.poll()
    }
  }

  private func poll() {
    guard !finished else { return }
    polls += 1
    if polls.isMultiple(of: 2) { manager.refresh() }
    let installed = manager.extensions
    if let version = installed.first(where: { $0.id == extensionID })?.version,
      observedVersions.last != version
    {
      observedVersions.append(version)
    }
    switch ExtensionUpdateProbeEvidence.evaluate(
      installed: installed, extensionID: extensionID, expectedVersion: expectedVersion,
      windowsHidden: NSApp.windows.allSatisfy { !$0.isVisible })
    {
    case .waiting:
      schedulePoll()
    case .passed:
      finish(passed: true)
    case .failed(let message):
      finish(error: message)
    }
  }

  private func finish(passed: Bool = false, error: String? = nil) {
    guard !finished else { return }
    finished = true
    self.passed = passed && error == nil
    let fixture = manager.extensions.first { $0.id == extensionID }
    let report: [String: Any] = [
      "schemaVersion": 1,
      "probeMode": "extension-update",
      "passed": self.passed,
      "extensionId": extensionID,
      "expectedVersion": expectedVersion,
      "observedVersions": observedVersions,
      "fromWebStore": fixture?.fromWebStore ?? false,
      "allWindowsHidden": NSApp.windows.allSatisfy { !$0.isVisible },
      "error": error ?? "",
    ]
    do {
      try FileManager.default.createDirectory(
        at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
      let data = try JSONSerialization.data(
        withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
      try data.write(to: output, options: .atomic)
    } catch {
      self.passed = false
      FileHandle.standardError.write(Data("Extension update report failed: \(error)\n".utf8))
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
      guard let self else { return }
      for context in self.host.contexts.values {
        _ = self.runtime.closeWindowID(context.nativeID)
      }
      self.runtime.quit()
    }
  }

  private struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
  }
}
