// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import ChromiumBridgeVerification
import ShaarEngineABI
import SwiftUI

@testable import ArcusisBrowser

/// Installs a real Web Store extension as a global extension into two hidden profiles that do
/// not have it (#3794). It needs the network and Google's update servers, so only an operator
/// runs it. The global catalog lists the store extension and an ID the store does not serve, as a
/// browser that made them global earlier leaves it. Reconcile then downloads the approved version
/// into both profiles; after one profile loses its copy, it installs again against the other
/// profile's approved copy; the unserved ID fails in both, shows Install failed, and is retried
/// by the next reconcile.
@MainActor
final class GlobalExtensionInstallProbe {
  private let runtime: ARCShaarRuntime
  private let host: NativeBrowserHost
  private let workspace: BrowserWorkspaceStore
  private let store: BrowserStore
  private let output: URL
  private let dataRoot: URL
  private let pageURL: URL
  private let extensionID: String
  private let approvedVersion: String
  private let missingID: String
  private var model: SharedExtensionSettingsModel?
  private var events: [[String: Any]] = []
  private var checks: [String: Bool] = [
    "profilesReady": false,
    "installedInEveryProfile": false,
    "installEvents": false,
    "copiesOnDisk": false,
    "rowsInstalled": false,
    "approvedCopyReinstall": false,
    "missingFailsEverywhere": false,
    "missingRowsFailed": false,
    "retryOnReconcile": false,
    "settingsLocalized": false,
    "settingsScreenshot": false,
    "windowsHidden": false,
  ]
  private var evidence: [String: Any] = [:]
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
    extensionID = try value(after: "--probe-extension-id")
    approvedVersion = try value(after: "--probe-approved-version")
    missingID = try value(after: "--probe-missing-id")
    guard Self.isExtensionID(extensionID), Self.isExtensionID(missingID),
      extensionID != missingID, Self.isVersion(approvedVersion)
    else { throw Failure("Invalid extension IDs or approved version.") }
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

  static func isExtensionID(_ id: String) -> Bool {
    id.utf8.count == 32
      && id.utf8.allSatisfy { (UInt8(ascii: "a")...UInt8(ascii: "p")).contains($0) }
  }

  static func isVersion(_ version: String) -> Bool {
    let parts = version.split(separator: ".", omittingEmptySubsequences: false)
    return (1...4).contains(parts.count)
      && parts.allSatisfy {
        !$0.isEmpty && $0.count <= 5 && $0.allSatisfy(\.isASCII) && Int($0) != nil
      }
  }

  static func run(arguments: [String]) -> Int32 {
    do {
      return try GlobalExtensionInstallProbe(arguments: arguments).run()
    } catch {
      FileHandle.standardError.write(
        Data("Global extension install probe: \(error.localizedDescription)\n".utf8))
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
    DispatchQueue.main.asyncAfter(deadline: .now() + 300) { [weak self] in
      guard let self, !self.finished else { return }
      self.finish("Timed out at \(self.step).")
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 320) { [weak self] in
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
    step = "profiles"
    let spaceA = store.session.selectedSpace
    guard
      store.createSpace(name: "Global B", sharingProfile: nil, tint: .ocean),
      store.session.selectedSpace.profileID != spaceA.profileID
    else { return finish("Could not create a second profile.") }
    let profileA = spaceA.profileID
    let profileB = store.session.selectedSpace.profileID
    store.perform(.space(spaceA.id))
    guard await load(profileA), await load(profileB) else {
      return finish("The engine did not load both profiles.")
    }
    checks["profilesReady"] = true
    do {
      try writeCatalog()
    } catch {
      return finish("Could not write the global extension catalog: \(error)")
    }
    let preferences = BrowserPreferencesStore(fileURL: dataRoot.appending(path: "preferences.json"))
    guard
      let model = SharedExtensionSettingsModel.make(
        runtime: runtime, dataDirectory: dataRoot, workspace: workspace, preferences: preferences)
    else { return finish("The global extension model is unavailable.") }
    self.model = model
    let forward = runtime.onSharedExtensionInstallFinished
    runtime.onSharedExtensionInstallFinished = { [weak self] profile, extensionID, installed in
      self?.events.append([
        "profileID": profile, "extensionID": extensionID, "installed": installed,
      ])
      forward?(profile, extensionID, installed)
    }
    let adapter = ShaarExtensionsAdapter(shaar: ShaarRuntimeExtensionsTransport(runtime: runtime))
    let profiles = [profileA, profileB]

    // Neither profile has a copy, so each one downloads the approved version from the store.
    step = "install"
    for profile in profiles { await model.reconcile(profileID: profile) }
    checks["installEvents"] = await wait(seconds: 120) {
      profiles.allSatisfy { self.eventCount(self.extensionID, $0, installed: true) >= 1 }
    }
    checks["installedInEveryProfile"] = await installed(in: profiles, adapter: adapter)
    checks["copiesOnDisk"] = extensionDirectories(extensionID).count >= 2
    evidence["copiesOnDisk"] = extensionDirectories(extensionID)
    checks["missingFailsEverywhere"] = await wait(seconds: 60) {
      profiles.allSatisfy { self.eventCount(self.missingID, $0, installed: false) >= 1 }
    }
    await model.reload()
    checks["rowsInstalled"] = rowStates(extensionID, profiles).allSatisfy {
      $0.enabled != nil && !$0.pending && !$0.failed
    }
    checks["missingRowsFailed"] = rowStates(missingID, profiles).allSatisfy {
      $0.failed && !$0.pending
    }

    // Profile A now holds an approved copy, so profile B installs against its manifest.
    step = "approved-copy"
    do {
      try await adapter.manage(profileID: profileB, action: .uninstall(extensionID))
    } catch {
      return finish("Uninstalling the copy in profile B failed: \(error)")
    }
    let before = eventCount(extensionID, profileB, installed: true)
    await model.reconcile(profileID: profileB)
    let reinstalled = await wait(seconds: 120) {
      self.eventCount(self.extensionID, profileB, installed: true) > before
    }
    let listedInB = await installed(in: [profileB], adapter: adapter)
    checks["approvedCopyReinstall"] = reinstalled && listedInB

    step = "retry"
    let failures = eventCount(missingID, profileA, installed: false)
    await model.reconcile(profileID: profileA)
    checks["retryOnReconcile"] = await wait(seconds: 60) {
      self.eventCount(self.missingID, profileA, installed: false) > failures
    }
    await model.reload()

    step = "screenshot"
    recordStrings()
    checks["settingsScreenshot"] = await render(
      SharedExtensionSettingsSection(model: model).shellLocalization()
        .padding(16),
      size: NSSize(width: 680, height: 460), name: "global-extensions.png")
    checks["windowsHidden"] = NSApp.windows.allSatisfy { !$0.isVisible }
    finish(nil)
  }

  // MARK: - Checks

  /// The global catalog as a browser that made both extensions global earlier left it: the
  /// store extension at its current version, and an ID the store does not serve.
  private func writeCatalog() throws {
    let catalog: [String: Any] = [
      "schemaVersion": 2,
      "intents": [
        ["id": extensionID, "approvedVersion": approvedVersion],
        ["id": missingID, "approvedVersion": "1.0"],
      ],
      "pinned": [String](),
      "optOuts": [String: [String]](),
    ]
    let data = try JSONSerialization.data(withJSONObject: catalog, options: [.sortedKeys])
    try data.write(to: dataRoot.appending(path: "shared-extensions.json"), options: .atomic)
  }

  private func load(_ profileID: UUID) async -> Bool {
    let failure: Error? = await withCheckedContinuation { continuation in
      runtime.loadProfileID(profileID.uuidString) { continuation.resume(returning: $0) }
    }
    return failure == nil
  }

  private func eventCount(_ id: String, _ profileID: UUID, installed: Bool) -> Int {
    events.filter {
      $0["extensionID"] as? String == id && $0["installed"] as? Bool == installed
        && ($0["profileID"] as? String).flatMap(UUID.init(uuidString:)) == profileID
    }.count
  }

  private func installed(in profiles: [UUID], adapter: ShaarExtensionsAdapter) async -> Bool {
    var listed: [String: Any] = [:]
    var all = true
    for profile in profiles {
      let rows = (try? await adapter.list(profileID: profile)) ?? []
      let copy = rows.first { $0.id == extensionID }
      listed[profile.uuidString] =
        copy.map {
          ["version": $0.version, "fromWebStore": $0.fromWebStore, "enabled": $0.enabled]
        } ?? NSNull()
      all = all && copy?.fromWebStore == true && copy?.version == approvedVersion
    }
    evidence["listed-\(step)"] = listed
    return all
  }

  private func rowStates(_ id: String, _ profiles: [UUID]) -> [SharedExtensionProfileState] {
    guard let row = model?.rows.first(where: { $0.id == id }) else { return [] }
    let states = profiles.compactMap { row.profiles[$0] }
    evidence["row-\(id)"] = states.map {
      [
        "name": $0.name, "enabled": $0.enabled.map { $0 as Any } ?? NSNull(),
        "pending": $0.pending, "failed": $0.failed,
      ]
    }
    return states.count == profiles.count ? states : []
  }

  /// `Extensions/<id>` folders under the probe's Chromium data directory.
  private func extensionDirectories(_ id: String) -> [String] {
    let root = dataRoot.appending(path: "Chromium")
    guard let walker = FileManager.default.enumerator(atPath: root.path(percentEncoded: false))
    else { return [] }
    return walker.compactMap { $0 as? String }.filter { $0.hasSuffix("Extensions/\(id)") }.sorted()
  }

  private func recordStrings() {
    let language = BrowserLanguage.currentLaunchLanguage
    let failed = SettingsL10n.string("Install failed")
    let installing = SettingsL10n.string("Installing…")
    evidence["strings"] = [
      "language": language.localeIdentifier, "installFailed": failed, "installing": installing,
    ]
    let hebrew = [failed, installing].allSatisfy {
      $0.unicodeScalars.contains { (0x0590...0x05FF).contains($0.value) }
    }
    checks["settingsLocalized"] =
      language.localeIdentifier.hasPrefix("he")
      ? hebrew : failed == "Install failed" && installing == "Installing…"
  }

  private func render<V: View>(_ view: V, size: NSSize, name: String) async -> Bool {
    let hosting = NSHostingView(
      rootView: view.frame(width: size.width, height: size.height)
        .background(Color(nsColor: .windowBackgroundColor)))
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = hosting
    defer { window.close() }
    try? await Task.sleep(for: .milliseconds(300))
    hosting.layoutSubtreeIfNeeded()
    guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
      return false
    }
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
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

  private func writeReport(passed: Bool) {
    let report: [String: Any] = [
      "schemaVersion": 1,
      "probeMode": "global-extension-install",
      "passed": passed,
      "checks": checks,
      "events": events,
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
      FileHandle.standardError.write(Data("Global extension report failed: \(error)\n".utf8))
    }
  }

  private struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
  }
}
