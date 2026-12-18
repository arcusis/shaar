// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import ChromiumBridgeVerification
import Foundation
import SwiftUI

@testable import ArcusisBrowser

enum EngineProbeMeasurementArguments {
  static let flag = "--probe-measure-tabs"
  static let supportedCounts: Set<Int> = [1, 10, 30, 50, 100]

  static func tabCount(in arguments: [String]) -> Int? {
    guard arguments.filter({ $0 == flag }).count == 1 else { return nil }
    guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else {
      return nil
    }
    return Int(arguments[index + 1])
  }

  static func hasValidTabCount(in arguments: [String]) -> Bool {
    guard arguments.contains(flag) else { return true }
    guard let count = tabCount(in: arguments) else { return false }
    return supportedCounts.contains(count)
  }

  static func conflictsWithOtherMode(arguments: [String], conflictingFlags: [String]) -> Bool {
    conflictingFlags.filter { $0 != flag }.contains(where: arguments.contains)
  }

  static func modeDependencyFailure(arguments: [String], tabCount: Int?) -> String? {
    let eager = arguments.contains("--probe-measure-eager")
    let sleeping = arguments.contains("--probe-measure-sleeping")
    let inspector = arguments.contains("--probe-measure-inspector")
    if eager && tabCount == nil { return "Eager measurement requires --probe-measure-tabs." }
    if inspector && tabCount == nil {
      return "Inspector measurement requires --probe-measure-tabs."
    }
    if sleeping && (tabCount == nil || !eager) {
      return "Sleeping measurement requires eagerly loaded measurement tabs."
    }
    return nil
  }
}

enum EngineProbeSnapshotValidation {
  static func isAuthoredFixture(_ snapshot: [String: Any]) -> Bool {
    snapshot["fixture"] as? String == "v1"
  }
}

enum EngineProbeFixtureURL {
  static func isLoopback(_ fixture: URL?) -> Bool {
    guard let fixture, fixture.scheme == "http", fixture.host() == "127.0.0.1",
      let port = fixture.port
    else { return false }
    return (1...65_535).contains(port)
  }
}

/// Uses only a marked, disposable directory and an authored loopback fixture.
/// No window is ordered onscreen and no existing browser profiles are opened.
@MainActor
final class EngineProbe {
  private let runtime: ARCChromiumRuntime
  private let root: URL
  private let fixture: URL
  private let phase: String
  private let includeBitwarden: Bool
  private let storePageOnlyMode: Bool
  private let bitwardenOnboardingControl: Bool
  private let libraryOnlyMode: Bool
  private let bitwardenOnlyMode: Bool
  private let awaitAbruptTermination: Bool
  private let savedTabCapacityMode: Bool
  private let externalAppConsentMode: Bool
  private let privateWindowMode: Bool
  private let privateMultiTabMode: Bool
  private let privateWindowRunID: String?
  private let quitExitMode: Bool
  private let quitPendingNavigation: Bool
  private let sessionRecoveryMode: Bool
  private let localizationMode: Bool
  private let basicBrowsingMode: Bool
  private let localExtensionInstallMode: Bool
  private let reloadWindowMode: Bool
  private let devModeOnly: Bool
  private let mediaSessionOnlyMode: Bool
  private let devtoolsRouteOnlyMode: Bool
  private let pageContextOnlyMode: Bool
  private let fullscreenOnlyMode: Bool
  private let measurementTabCount: Int?
  private let measurementEager: Bool
  private let measurementSleeping: Bool
  private let measurementInspector: Bool
  private let expectedAfterTermination: BrowserSession?
  private let output: URL
  private var checks: [String] = []
  private var finished = false
  private var passed = false
  private var localFixturesPassed = false
  private var switchMetrics = SwitchProbeMetricsRecorder()
  private var rendererRecoveryStatus = "not run"
  private let store: BrowserStore
  private var browserEngine: BrowserEngine?
  private var savedTabCapacityFixture: SavedTabCapacityFixture?
  private var savedTabCapacityProbe: SavedTabCapacityProbe?
  private var sessionRecoveryProbe: SessionRecoveryProbe?
  private var nativeHostProbe: NativeHostProbe?
  private var nativeFavoritesProbe: NativeFavoritesProbe?
  private var externalAppConsentProbe: ExternalAppConsentProbe?
  private var externalAppEvidence: ExternalAppConsentProbe.Evidence?
  private var quitExitProbe: QuitExitProbe?
  private var resultError: Error?
  private enum BootstrapStage: String {
    case startup, loadingAlpha, loadingBeta, openingAlpha, openingBeta
    case readingAlpha, readingBeta, ready
  }
  private var bootstrapStage = BootstrapStage.startup
  private var fixtureStage = "startup"
  private var host: NSHostingView<BrowserWindow>?

  private let profileA = "C766672E-AB82-4F84-8ED3-2C6D75AEB1D1"
  private let profileB = "F29A09F3-FAF9-4938-A25B-260F67F42CC3"
  private let tabA = "8EDD2777-1856-499D-A38F-702B0660CA59"
  private let tabB = "B30C0118-3DA8-47D2-B661-D3F0FE3E5F98"
  private let sharedA = "C05629FB-8905-4236-8F72-9336FB84079C"

  private init(
    root: URL, fixture: URL, phase: String, output: URL, includeBitwarden: Bool,
    storePageOnlyMode: Bool,
    bitwardenOnboardingControl: Bool, libraryOnlyMode: Bool, bitwardenOnlyMode: Bool,
    awaitAbruptTermination: Bool, expectAbruptRecovery: Bool, savedTabCapacityMode: Bool,
    externalAppConsentMode: Bool, privateWindowMode: Bool, privateMultiTabMode: Bool,
    privateWindowRunID: String?,
    quitExitMode: Bool, quitPendingNavigation: Bool, sessionRecoveryMode: Bool,
    localizationMode: Bool, basicBrowsingMode: Bool, localExtensionInstallMode: Bool,
    reloadWindowMode: Bool, devModeOnly: Bool,
    mediaSessionOnlyMode: Bool, devtoolsRouteOnlyMode: Bool,
    pageContextOnlyMode: Bool, fullscreenOnlyMode: Bool,
    measurementTabCount: Int?, measurementEager: Bool, measurementSleeping: Bool,
    measurementInspector: Bool
  ) throws {
    self.root = root
    self.fixture = fixture
    self.phase = phase
    self.includeBitwarden = includeBitwarden
    self.storePageOnlyMode = storePageOnlyMode
    self.bitwardenOnboardingControl = bitwardenOnboardingControl
    self.libraryOnlyMode = libraryOnlyMode
    self.bitwardenOnlyMode = bitwardenOnlyMode
    self.awaitAbruptTermination = awaitAbruptTermination
    self.savedTabCapacityMode = savedTabCapacityMode
    self.externalAppConsentMode = externalAppConsentMode
    self.privateWindowMode = privateWindowMode
    self.privateMultiTabMode = privateMultiTabMode
    self.privateWindowRunID = privateWindowRunID
    self.quitExitMode = quitExitMode
    self.quitPendingNavigation = quitPendingNavigation
    self.sessionRecoveryMode = sessionRecoveryMode
    self.localizationMode = localizationMode
    self.basicBrowsingMode = basicBrowsingMode
    self.localExtensionInstallMode = localExtensionInstallMode
    self.reloadWindowMode = reloadWindowMode
    self.devModeOnly = devModeOnly
    self.mediaSessionOnlyMode = mediaSessionOnlyMode
    self.devtoolsRouteOnlyMode = devtoolsRouteOnlyMode
    self.pageContextOnlyMode = pageContextOnlyMode
    self.fullscreenOnlyMode = fullscreenOnlyMode
    self.measurementTabCount = measurementTabCount
    self.measurementEager = measurementEager
    self.measurementSleeping = measurementSleeping
    self.measurementInspector = measurementInspector
    expectedAfterTermination =
      expectAbruptRecovery ? try AbruptProbeCheckpoint.expectedSession(root: root) : nil
    self.output = output
    guard let frameworks = Bundle.main.privateFrameworksURL else {
      throw ProbeFailure("Run the probe from the bundled app with its pinned engine.")
    }
    let language = BrowserLanguage.currentLaunchLanguage
    ARCConfigureLocalization(BrowserLocalization.resourceBundleURL, language.localeIdentifier)
    runtime = try ARCShaarRuntime(
      frameworkURL: frameworks.appending(path: "Chromium Framework.framework"))
    runtime.languageIdentifier = language.localeIdentifier
    if sessionRecoveryMode {
      savedTabCapacityFixture = nil
      let recovery = try SessionRecoveryProbe.open(root: root, fixture: fixture, phase: phase)
      sessionRecoveryProbe = recovery
      store = recovery.store
    } else if savedTabCapacityMode {
      let capacity = try SavedTabCapacityFixture.open(root: root, fixture: fixture, phase: phase)
      savedTabCapacityFixture = capacity
      store = capacity.store
    } else if let measurementTabCount {
      savedTabCapacityFixture = nil
      let profile = BrowserProfile(id: UUID(uuidString: profileA)!, name: "Measurement")
      let tabs = (0..<measurementTabCount).map { index in
        BrowserTab(
          id: UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", index + 1))!,
          url: fixture.appending(path: "page-\(index + 1)"))
      }
      let space = BrowserSpace(
        id: UUID(uuidString: "8a5d95c1-fce4-4c1c-8b4c-29df43143f27")!,
        profileID: profile.id, name: "Measurement", symbol: "speedometer", tint: .ocean,
        tabs: tabs)
      let session = try BrowserSession(
        profiles: [profile], spaces: [space], selectedSpaceID: space.id)
      store = BrowserStore(
        sessionFile: SessionFile(url: root.appending(path: "session.json")), session: session)
    } else {
      savedTabCapacityFixture = nil
      let profiles = [
        BrowserProfile(id: UUID(uuidString: profileA)!, name: "Account Alpha"),
        BrowserProfile(id: UUID(uuidString: profileB)!, name: "Account Beta"),
      ]
      let spaces = [
        BrowserSpace(
          profileID: profiles[0].id, name: "Account Alpha", symbol: "house", tint: .lavender,
          tabs: [BrowserTab(id: UUID(uuidString: tabA)!, url: fixture)]),
        BrowserSpace(
          profileID: profiles[1].id, name: "Account Beta", symbol: "briefcase", tint: .ocean,
          tabs: [BrowserTab(id: UUID(uuidString: tabB)!, url: fixture)]),
        BrowserSpace(
          profileID: profiles[0].id, name: "Shared Alpha", symbol: "square.stack", tint: .forest,
          tabs: [BrowserTab(id: UUID(uuidString: sharedA)!, url: fixture)]),
      ]
      let session = try BrowserSession(
        profiles: profiles, spaces: spaces, selectedSpaceID: spaces[0].id)
      store = BrowserStore(
        sessionFile: SessionFile(url: root.appending(path: "session.json")), session: session)
    }
    if let expectedAfterTermination {
      guard store.session == expectedAfterTermination else {
        throw AbruptCheckpointError.snapshotMismatch
      }
      checks.append(
        "exact saved Space/profile/tab/folder/recovery model restores before native startup after SIGKILL"
      )
    }
  }

  static func run(arguments: [String]) -> Int32 {
    BrowserLanguage.applyToCurrentProcess()
    if arguments.contains("--probe-localization") {
      return LocalizationProbe.run(arguments: arguments)
    }
    return runCore(arguments: arguments, localizationMode: false)
  }

  static func runLocalization(arguments: [String]) -> Int32 {
    runCore(arguments: arguments, localizationMode: true)
  }

  private static func runCore(arguments: [String], localizationMode: Bool) -> Int32 {
    do {
      func value(_ flag: String) throws -> String {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1)
        else { throw ProbeFailure("Missing \(flag)") }
        return arguments[index + 1]
      }
      let root = URL(filePath: try value("--probe-data-dir")).standardizedFileURL
        .resolvingSymlinksInPath()
      let resolvedOutput = URL(filePath: try value("--probe-output")).standardizedFileURL
        .resolvingSymlinksInPath()
      // A missing leaf can retain /private/var while its existing parent resolves to /var.
      let output = resolvedOutput.deletingLastPathComponent().resolvingSymlinksInPath()
        .appending(path: resolvedOutput.lastPathComponent)
      let phase = try value("--probe-phase")
      let temporary = FileManager.default.temporaryDirectory.standardizedFileURL
        .resolvingSymlinksInPath()
      let runnerTemporary = ProcessInfo.processInfo.environment["RUNNER_TEMP"].map {
        URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath()
      }
      let allowedTemporaryRoots = [temporary] + (runnerTemporary.map { [$0] } ?? [])
      guard allowedTemporaryRoots.contains(where: { root.path.hasPrefix($0.path + "/") }),
        output.deletingLastPathComponent().path == root.path,
        try String(contentsOf: root.appending(path: ".arcusis-probe"), encoding: .utf8)
          == "arcusis-engine-probe-v1\n",
        ["initial", "restart"].contains(phase),
        let fixture = URL(string: try value("--probe-url")),
        EngineProbeFixtureURL.isLoopback(fixture)
      else {
        throw ProbeFailure("Probe requires a marked temporary directory and loopback fixture.")
      }
      let storePageOnlyMode = arguments.contains("--probe-store-page-only")
      let libraryOnlyMode = arguments.contains("--probe-library-only")
      let bitwardenOnlyMode = arguments.contains("--probe-bitwarden-only")
      let includeBitwarden = arguments.contains("--bitwarden") || bitwardenOnlyMode
      let bitwardenOnboardingControl = arguments.contains("--bitwarden-onboarding-control")
      let awaitAbruptTermination = arguments.contains("--probe-await-abrupt-termination")
      let expectAbruptRecovery = arguments.contains("--probe-expect-abrupt-recovery")
      let savedTabCapacityMode = arguments.contains("--probe-saved-tab-capacity")
      let externalAppConsentMode = arguments.contains("--probe-external-app-consent")
      let privateWindowMode = arguments.contains("--probe-private-window")
      let privateMultiTabMode = arguments.contains("--probe-private-multitab")
      let quitExitMode = arguments.contains("--probe-quit-exit")
      let quitPendingNavigation = arguments.contains("--probe-quit-pending-navigation")
      let sessionRecoveryMode = arguments.contains("--probe-session-recovery")
      let basicBrowsingMode = arguments.contains("--probe-basic-browsing")
      let localExtensionInstallMode = arguments.contains("--probe-local-extension-install")
      let reloadWindowMode = arguments.contains("--probe-reload-window")
      let devModeOnly = arguments.contains("--probe-dev-mode-only")
      let mediaSessionOnlyMode = arguments.contains("--probe-media-session-only")
      let devtoolsRouteOnlyMode = arguments.contains("--probe-devtools-route-only")
      let pageContextOnlyMode = arguments.contains("--probe-page-context-only")
      let fullscreenOnlyMode = arguments.contains("--probe-fullscreen-only")
      let measurementTabCount = EngineProbeMeasurementArguments.tabCount(in: arguments)
      let measurementEager = arguments.contains("--probe-measure-eager")
      let measurementSleeping = arguments.contains("--probe-measure-sleeping")
      let measurementInspector = arguments.contains("--probe-measure-inspector")
      if let failure = EngineProbeMeasurementArguments.modeDependencyFailure(
        arguments: arguments, tabCount: measurementTabCount)
      {
        throw ProbeFailure(failure)
      }
      guard EngineProbeMeasurementArguments.hasValidTabCount(in: arguments) else {
        throw ProbeFailure("Measurement tab count must be 1, 10, 30, 50, or 100.")
      }
      guard localizationMode == arguments.contains("--probe-localization") else {
        throw ProbeFailure("Localization mode dispatch mismatch.")
      }
      let privateWindowRunID = privateWindowMode ? try value("--probe-private-window-run-id") : nil
      guard
        !privateWindowMode
          || UUID(uuidString: privateWindowRunID ?? "")?.uuidString == privateWindowRunID
      else {
        throw ProbeFailure("Private window fixture run identity is malformed.")
      }
      let noLaunchGuard = arguments.contains("--shaar-test-external-protocol-no-launch")
      let conflictingFlags = [
        "--bitwarden", "--bitwarden-onboarding-control",
        "--probe-store-page-only", "--probe-library-only", "--probe-bitwarden-only",
        "--probe-await-abrupt-termination", "--probe-expect-abrupt-recovery",
        "--probe-saved-tab-capacity",
        "--probe-private-window", "--probe-session-recovery",
        "--probe-private-multitab",
        "--probe-quit-exit",
        "--probe-localization",
        "--probe-basic-browsing",
        "--probe-local-extension-install",
        "--probe-reload-window",
        "--probe-dev-mode-only",
        "--probe-media-session-only",
        "--probe-devtools-route-only",
        "--probe-page-context-only",
        "--probe-fullscreen-only",
        "--probe-measure-tabs",
      ]
      guard !(libraryOnlyMode && bitwardenOnlyMode),
        !libraryOnlyMode
          || !conflictingFlags.filter({ $0 != "--probe-library-only" }).contains(
            where: arguments.contains),
        !bitwardenOnlyMode
          || !conflictingFlags.filter({ $0 != "--probe-bitwarden-only" }).contains(
            where: arguments.contains),
        externalAppConsentMode == noLaunchGuard,
        !externalAppConsentMode || !conflictingFlags.contains(where: arguments.contains),
        !privateWindowMode
          || !conflictingFlags.filter({ $0 != "--probe-private-window" }).contains(
            where: arguments.contains),
        !privateWindowMode || (!externalAppConsentMode && !noLaunchGuard),
        !privateMultiTabMode
          || !conflictingFlags.filter({ $0 != "--probe-private-multitab" }).contains(
            where: arguments.contains),
        !quitExitMode
          || !conflictingFlags.filter({ $0 != "--probe-quit-exit" }).contains(
            where: arguments.contains),
        !quitExitMode || !noLaunchGuard,
        !quitPendingNavigation || quitExitMode,
        !sessionRecoveryMode
          || !conflictingFlags.filter({ $0 != "--probe-session-recovery" }).contains(
            where: arguments.contains),
        !basicBrowsingMode
          || !conflictingFlags.filter({ $0 != "--probe-basic-browsing" }).contains(
            where: arguments.contains),
        !storePageOnlyMode
          || !conflictingFlags.filter({ $0 != "--probe-store-page-only" }).contains(
            where: arguments.contains),
        !localExtensionInstallMode
          || !conflictingFlags.filter({ $0 != "--probe-local-extension-install" }).contains(
            where: arguments.contains),
        !reloadWindowMode
          || !conflictingFlags.filter({ $0 != "--probe-reload-window" }).contains(
            where: arguments.contains),
        !devModeOnly
          || !conflictingFlags.filter({ $0 != "--probe-dev-mode-only" }).contains(
            where: arguments.contains),
        !mediaSessionOnlyMode
          || !conflictingFlags.filter({ $0 != "--probe-media-session-only" }).contains(
            where: arguments.contains),
        !fullscreenOnlyMode
          || (phase == "initial" && !externalAppConsentMode
            && !conflictingFlags.filter({ $0 != "--probe-fullscreen-only" })
              .contains(where: arguments.contains)),
        !pageContextOnlyMode
          || (phase == "initial" && !externalAppConsentMode
            && !conflictingFlags.filter({ $0 != "--probe-page-context-only" })
              .contains(where: arguments.contains)),
        !devtoolsRouteOnlyMode
          || !conflictingFlags.filter({ $0 != "--probe-devtools-route-only" }).contains(
            where: arguments.contains),
        measurementTabCount == nil
          || !EngineProbeMeasurementArguments.conflictsWithOtherMode(
            arguments: arguments, conflictingFlags: conflictingFlags),
        !localizationMode
          || !conflictingFlags.filter({ $0 != "--probe-localization" }).contains(
            where: arguments.contains)
      else { throw ProbeFailure("Invalid engine probe mode flags.") }
      guard !bitwardenOnboardingControl || includeBitwarden,
        !(awaitAbruptTermination && expectAbruptRecovery),
        !awaitAbruptTermination || (phase == "initial" && !includeBitwarden),
        !expectAbruptRecovery || (phase == "restart" && !includeBitwarden),
        !savedTabCapacityMode
          || (!includeBitwarden && !awaitAbruptTermination && !expectAbruptRecovery)
      else { throw ProbeFailure("Invalid engine probe mode flags.") }
      let fullscreenGuard = fullscreenOnlyMode ? try FullscreenProbe.prepare() : nil
      defer { fullscreenGuard?.restore() }
      let restorePageMenu = pageContextOnlyMode ? try PageContextProbe.prepare(fixture) : nil
      defer { restorePageMenu?() }
      let musicCandidate = mediaSessionOnlyMode && fixture.path == MusicSessionProbe.route
      let musicGuard = musicCandidate ? try MusicSessionProbe.prepare() : nil
      defer { musicGuard?.restore() }
      let probe = try EngineProbe(
        root: root, fixture: fixture, phase: phase, output: output,
        includeBitwarden: includeBitwarden, storePageOnlyMode: storePageOnlyMode,
        bitwardenOnboardingControl: bitwardenOnboardingControl,
        libraryOnlyMode: libraryOnlyMode, bitwardenOnlyMode: bitwardenOnlyMode,
        awaitAbruptTermination: awaitAbruptTermination,
        expectAbruptRecovery: expectAbruptRecovery, savedTabCapacityMode: savedTabCapacityMode,
        externalAppConsentMode: externalAppConsentMode, privateWindowMode: privateWindowMode,
        privateMultiTabMode: privateMultiTabMode,
        privateWindowRunID: privateWindowRunID, quitExitMode: quitExitMode,
        quitPendingNavigation: quitPendingNavigation,
        sessionRecoveryMode: sessionRecoveryMode, localizationMode: localizationMode,
        basicBrowsingMode: basicBrowsingMode,
        localExtensionInstallMode: localExtensionInstallMode, reloadWindowMode: reloadWindowMode,
        devModeOnly: devModeOnly,
        mediaSessionOnlyMode: mediaSessionOnlyMode,
        devtoolsRouteOnlyMode: devtoolsRouteOnlyMode,
        pageContextOnlyMode: pageContextOnlyMode, fullscreenOnlyMode: fullscreenOnlyMode,
        measurementTabCount: measurementTabCount, measurementEager: measurementEager,
        measurementSleeping: measurementSleeping,
        measurementInspector: measurementInspector)
      let dataRoot = root.appending(path: "Chromium")
      if privateWindowMode && phase == "initial" {
        // Require a fresh profile tree. Restart must observe what the initial run left behind.
        try FileManager.default.createDirectory(at: dataRoot, withIntermediateDirectories: false)
        _ = try ShaarSavePromptProbe.seedNormalProfileSavePreferences(
          profileIDs: probe.store.session.profiles.map(\.id), dataRoot: dataRoot)
      }
      probe.runtime.onReady = { [weak probe] in
        guard let probe else { return }
        Task {
          do {
            try probe.attachNativeShell()
            await probe.exercise()
          } catch {
            probe.finish(error: error)
          }
        }
      }
      // A bounded test must fail even if a renderer never calls its completion.
      DispatchQueue.main.asyncAfter(deadline: .now() + probe.timeoutSeconds) { [weak probe] in
        probe?.finish(error: ProbeFailure("Engine probe timed out."))
      }
      let code = probe.runtime.run(withDataDirectory: dataRoot, testing: true)
      probe.auditNativeHostShutdown()
      return probe.passed ? code : 1
    } catch {
      let message = "Engine probe failed: \(error.localizedDescription)"
      FileHandle.standardError.write(
        Data("\(message)\n".utf8))
      return 1
    }
  }

  private func attachNativeShell() throws {
    browserEngine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), store: store, presentsNativePanels: false,
      lazyPinnedTabs: savedTabCapacityMode || (measurementTabCount != nil && !measurementEager))
    guard let content = runtime.hostView else { return }
    let host = NSHostingView(rootView: BrowserWindow(store: store))
    host.frame = content.bounds
    host.autoresizingMask = [.width, .height]
    content.addSubview(host)
    self.host = host
    browserEngine?.reconcile()
  }

  private func load(_ id: String) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      runtime.loadProfileID(id) { error in
        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
      }
    }
  }

  private func waitForRestoredTab(_ id: String) async throws {
    for _ in 0..<100 {
      if runtime.windowID(forTabID: id) == runtime.primaryWindowID,
        runtime.view(forTabID: id) != nil
      {
        return
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw ProbeFailure("Saved tab did not materialize in the Shaar window: \(id).")
  }

  private func evaluate(_ tab: String, _ script: String) async throws -> Any {
    let json: String? = await withCheckedContinuation { continuation in
      runtime.evaluate(inTabID: tab, script: script) { continuation.resume(returning: $0) }
    }
    guard let json, let data = json.data(using: .utf8) else {
      throw ProbeFailure("JavaScript evaluation failed for \(tab).")
    }
    return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
  }

  private func waitForScenarioDocument(_ tab: String) async throws {
    for _ in 0..<80 {
      if let value = try? await evaluate(tab, LocalizationProbe.documentScript),
        LocalizationProbe.isScenarioDocument(value, fixture: fixture)
      {
        return
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw ProbeFailure("Localization fixture did not replace the restored page in \(tab).")
  }

  private func inspectInternalLocalization(_ language: BrowserLanguage) async throws -> String {
    let tab = "D27E25BD-9546-4C44-9B50-67B048AA6D04"
    do {
      try runtime.openTabID(tab, profileID: profileA, url: "chrome://version")
    } catch {
      return "chrome://version internal UI unavailable in this engine build"
    }
    for _ in 0..<80 {
      if let value = try? await evaluate(tab, LocalizationProbe.internalUIScript),
        let evidence = value as? [String: Any],
        let url = evidence["url"] as? String, url.hasPrefix("chrome://version")
      {
        return try LocalizationProbe.validateInternalUI(value, language: language)
          ?? "chrome://version at \(url) has no document lang/dir metadata"
      }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return "chrome://version internal UI language metadata unavailable"
  }

  private func snapshot(_ tab: String) async throws -> [String: Any] {
    let script = """
      ({fixture:document.documentElement.dataset.arcusisFixture,
        cookie:document.cookie, local:localStorage.getItem('account'),
        session:sessionStorage.getItem('account'), instance:window.arcusisInstance})
      """
    var receivedJavaScript = false
    for _ in 0..<80 {
      if let result = try? await evaluate(tab, script) as? [String: Any] {
        receivedJavaScript = true
        if EngineProbeSnapshotValidation.isAuthoredFixture(result) { return result }
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    let safeState = try? await evaluate(
      tab, "({url:location.href,title:document.title,ready:document.readyState})")
    let detail =
      "JavaScript response received: \(receivedJavaScript); page=\(String(describing: safeState))."
    throw ProbeFailure("Loopback fixture did not load in \(tab); \(detail)")
  }

  private func expect(_ condition: Bool, _ name: String) throws {
    guard condition else { throw ProbeFailure(name) }
    checks.append(name)
  }

  private func waitForDisplayedNativeTab(_ tabID: String, _ check: String) async throws {
    for _ in 0..<100 {
      let selection = runtime.normalProbeSelectionAudit(forTabID: tabID)
      if selection["selectedNativeTab"] as? Bool == true,
        selection["displayedNativeWebContents"] as? Bool == true
      {
        checks.append(check)
        return
      }
      try await Task.sleep(for: .milliseconds(50))
    }
    let selection = runtime.normalProbeSelectionAudit(forTabID: tabID)
    throw ProbeFailure("\(check); native selection audit: \(selection)")
  }

  private func waitForNativeTabSelection(_ tabID: String) async throws -> [AnyHashable: Any] {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    repeat {
      let selection = runtime.normalProbeSelectionAudit(forTabID: tabID)
      if selection["selectedNativeTab"] as? Bool == true { return selection }
      // Selection is queued on the main thread. A 50 ms correctness-poll delay
      // quantized every same-profile latency sample and amplified runner load.
      // Keep the entire acknowledgment wait inside the unchanged 100 ms budget.
      try await Task.sleep(for: .milliseconds(1))
    } while ContinuousClock.now < deadline
    let selection = runtime.normalProbeSelectionAudit(forTabID: tabID)
    throw ProbeFailure("Native tab \(tabID) was not selected; native selection audit: \(selection)")
  }

  private func waitForFirstPaint(_ tabID: String) async throws {
    let token = UUID().uuidString
    let schedule = try await evaluate(
      tabID,
      "(()=>{requestAnimationFrame(()=>{window.__arcusisProbePaint='\(token)'});return true})()")
    guard schedule as? Bool == true else {
      throw ProbeFailure("Selected tab did not schedule its next animation frame.")
    }
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    repeat {
      let painted = try await evaluate(tabID, "window.__arcusisProbePaint === '\(token)'")
      if painted as? Bool == true { return }
      try await Task.sleep(for: .milliseconds(1))
    } while ContinuousClock.now < deadline
    throw ProbeFailure("Selected tab did not acknowledge its next animation frame.")
  }

  private func warmUpSameProfileSpaceSwitches(_ tabIDs: [String]) async throws {
    let selectedTabID = store.session.selectedSpace.selectedTabID?.uuidString
    guard
      let warmupTabIDs = SwitchProbeMetrics.spaceWarmupSequence(
        tabIDs: tabIDs, selectedTabID: selectedTabID)
    else {
      throw ProbeFailure("Space switch warm-up targets do not match their measurement contract.")
    }
    for (index, tabID) in warmupTabIDs.enumerated() {
      guard
        let space = store.session.spaces.first(where: {
          $0.profileID.uuidString == profileA && $0.tabs.contains { $0.id.uuidString == tabID }
        })
      else {
        throw ProbeFailure("Warm-up tab \(tabID) has no same-profile Space.")
      }
      let switchStart = ProcessInfo.processInfo.systemUptime
      store.perform(.space(space.id))
      let storeUpdateSeconds = ProcessInfo.processInfo.systemUptime - switchStart
      try expect(
        store.session.selectedSpace.selectedTabID?.uuidString == tabID
          && store.session.selectedSpace.profileID.uuidString == profileA,
        "Space switch warm-up \(index + 1) selects its same-profile target")
      let nativeSelection = try await waitForNativeTabSelection(tabID)
      let nativeSelectionSeconds = ProcessInfo.processInfo.systemUptime - switchStart
      try expect(
        nativeSelection["selectedNativeTab"] as? Bool == true,
        "Space switch warm-up \(index + 1) selects the native tab")
      let firstPaintStart = ProcessInfo.processInfo.systemUptime
      try await waitForDisplayedNativeTab(
        tabID, "Space switch warm-up \(index + 1) displays the selected native tab")
      try await waitForFirstPaint(tabID)
      let firstPaintSeconds = ProcessInfo.processInfo.systemUptime - firstPaintStart
      try switchMetrics.recordSpaceWarmup(
        iteration: index + 1,
        latencySeconds: nativeSelectionSeconds,
        storeUpdateSeconds: storeUpdateSeconds,
        engineSelectionSeconds: nativeSelectionSeconds - storeUpdateSeconds,
        firstPaintSeconds: firstPaintSeconds,
        residentMemoryBytes: NativeResidentMemory.currentBytes())
      // Prime the authored renderer snapshot before the timed switch loop.
      let state = try await snapshot(tabID)
      try expect(
        state["cookie"] as? String == "account=alpha" && state["instance"] as? String != nil,
        "Space switch warm-up \(index + 1) reads the live account document")
    }
  }

  /// Restored background tabs keep committing titles after launch; wait for the model to stop changing.
  private func waitForSessionToSettle() async throws {
    var previous = store.session
    var stablePolls = 0
    for _ in 0..<100 where stablePolls < 5 {
      try await Task.sleep(for: .milliseconds(100))
      let loading = browserEngine?.pages.values.contains { $0.loading } ?? false
      stablePolls = !loading && store.session == previous ? stablePolls + 1 : 0
      previous = store.session
    }
  }

  private func exercise() async {
    do {
      if storePageOnlyMode {
        guard let browserEngine else { throw ProbeFailure("Store page engine is missing.") }
        checks += try await BitwardenProbe(
          runtime: runtime, engine: browserEngine, store: store,
          root: root, fixture: fixture, phase: phase, storePageOnly: true
        ).run()
        try expect(
          NSApp.windows.allSatisfy { !$0.isVisible },
          "Web Store probe kept every window hidden")
        localFixturesPassed = true
        finish(error: nil)
        return
      }
      if let recovery = sessionRecoveryProbe, let browserEngine {
        checks += try await recovery.run(runtime: runtime, engine: browserEngine)
        finish(error: nil)
        return
      }
      if let capacity = savedTabCapacityFixture, let browserEngine {
        let probe = SavedTabCapacityProbe(
          runtime: runtime, engine: browserEngine, store: store, phase: phase, capacity: capacity)
        savedTabCapacityProbe = probe
        checks += try await probe.run()
        finish(error: nil)
        return
      }
      if quitExitMode {
        guard let browserEngine else { throw ProbeFailure("Quit probe engine is missing.") }
        let probe = try QuitExitProbe(
          runtime: runtime, primary: browserEngine, store: store, root: root, fixture: fixture,
          phase: phase, pendingNavigation: quitPendingNavigation)
        quitExitProbe = probe
        checks += try await probe.run()
        finish(error: nil)
        return
      }
      if externalAppConsentMode {
        guard let browserEngine else { throw ProbeFailure("External consent engine is missing.") }
        let probe = try ExternalAppConsentProbe(
          engine: browserEngine, store: store, root: root, fixture: fixture, phase: phase)
        externalAppConsentProbe = probe
        do { externalAppEvidence = try await probe.run() } catch {
          externalAppEvidence = probe.currentEvidence
          throw error
        }
        probe.prepareForQuit()
        finish(error: nil)
        return
      }
      bootstrapStage = .loadingAlpha
      try await load(profileA)
      bootstrapStage = .loadingBeta
      if measurementTabCount == nil { try await load(profileB) }
      bootstrapStage = .openingAlpha
      browserEngine?.reconcile()
      if let measurementTabCount {
        guard let browserEngine else { throw ProbeFailure("Measurement engine is missing.") }
        let tabIDs = store.session.selectedSpace.tabs.map { $0.id.uuidString }
        guard let selectedID = store.session.selectedPage?.tab.id.uuidString else {
          throw ProbeFailure("Measurement selected tab is missing.")
        }
        let loadedIDs = measurementEager ? tabIDs : [selectedID]
        for tabID in loadedIDs { try await waitForRestoredTab(tabID) }
        for tabID in loadedIDs {
          try await waitUntilMeasurementPage(tabID)
        }
        guard browserEngine.liveTabs.count == loadedIDs.count,
          store.session.selectedSpace.tabs.count == measurementTabCount
        else { throw ProbeFailure("Measurement tab materialization count is incorrect.") }
        if measurementInspector { try await openMeasurementInspector(browserEngine) }
        if measurementSleeping {
          try await sleepMeasurementTabs(browserEngine, target: measurementTabCount - 1)
        }
        bootstrapStage = .ready
        fixtureStage = "measurement-ready"
        let ready =
          [
            "schema": 2, "phase": phase, "tabs": measurementTabCount,
            "mode": measurementSleeping ? "sleeping" : (measurementEager ? "eager" : "lazy"),
            "liveTabs": browserEngine.liveTabs.count,
            "placeholders": measurementTabCount - browserEngine.liveTabs.count,
            "sleepingTabs": store.sleepingTabIDs.count,
            "inspector": measurementInspector,
            "inspectorLocked": measurementInspector,
            "readyAt": ProcessInfo.processInfo.systemUptime,
          ] as [String: Any]
        try JSONSerialization.data(withJSONObject: ready, options: [.sortedKeys])
          .write(to: output, options: .atomic)
        let hold = Double(argumentValue("--probe-measure-seconds") ?? "45") ?? 45
        if measurementInspector {
          try await recordInspectorPoll(browserEngine, seconds: hold)
        } else {
          try await Task.sleep(for: .seconds(hold))
        }
        checks.append(
          "\(browserEngine.liveTabs.count) fixture tabs loaded and \(store.sleepingTabIDs.count) sleeping in a hidden window"
        )
        localFixturesPassed = true
        finish(error: nil)
        return
      }
      try await load(profileB)
      try await waitForRestoredTab(tabA)
      bootstrapStage = .openingBeta
      try await waitForRestoredTab(tabB)
      try await waitForRestoredTab(sharedA)
      if localizationMode {
        // Restored tabs retain the previous scenario URL; reuse their profiles with this fixture.
        for (tab, profile) in [(tabA, profileA), (tabB, profileB)] {
          guard
            runtime.navigateTabID(
              tab, profileID: profile, windowID: runtime.primaryWindowID,
              url: fixture.absoluteString)
          else { throw ProbeFailure("Localization fixture navigation was rejected.") }
        }
        for tab in [tabA, tabB] { try await waitForScenarioDocument(tab) }
      }
      bootstrapStage = .readingAlpha
      let firstA = try await snapshot(tabA)
      bootstrapStage = .readingBeta
      let firstB = try await snapshot(tabB)
      if libraryOnlyMode {
        guard let browserEngine else {
          throw ProbeFailure("Library-only engine is missing.")
        }
        fixtureStage = "Extension"
        checks += try await ExtensionProbe(
          runtime: runtime, engine: browserEngine, store: store, root: root, phase: phase
        ).run()
        fixtureStage = "Library"
        checks += try await LibraryProbe(
          runtime: runtime, engine: browserEngine, store: store, root: root, fixture: fixture,
          phase: phase, importOnly: true
        ).run()
        localFixturesPassed = true
        finish(error: nil)
        return
      }
      if bitwardenOnlyMode {
        guard let browserEngine else {
          throw ProbeFailure("Bitwarden-only engine is missing.")
        }
        fixtureStage = "Bitwarden"
        checks += try await BitwardenProbe(
          runtime: runtime, engine: browserEngine, store: store, root: root, fixture: fixture,
          phase: phase
        ).run()
        localFixturesPassed = true
        finish(error: nil)
        return
      }
      if devModeOnly {
        guard let browserEngine else { throw ProbeFailure("Dev Mode engine is missing.") }
        bootstrapStage = .ready
        fixtureStage = "DevMode"
        checks += try await DevelopmentModeProbe(
          engine: browserEngine, store: store, root: root, fixture: fixture, phase: phase
        ).run()
        localFixturesPassed = true
        finish(error: nil)
        return
      }
      if privateMultiTabMode {
        guard let browserEngine else { throw ProbeFailure("Private multitab engine is missing.") }
        bootstrapStage = .ready
        fixtureStage = "private-multitab"
        try await normalBrowsingSmoke()
        try await PrivateMultiTabProbe(
          runtime: runtime, root: root, fixture: fixture, phase: phase,
          sourceProfileID: profileA, normalSession: store.session,
          events: browserEngine.events
        ).run()
        checks.append(
          "saved normal window opens a hidden private window through the menu and renders three live tabs"
        )
        localFixturesPassed = true
        finish(error: nil)
        return
      }
      var firstShared: [String: Any]?
      if localizationMode {
        let language = BrowserLanguage.currentLaunchLanguage
        for tab in [tabA, tabB] {
          checks += try LocalizationProbe.validate(
            try await evaluate(tab, LocalizationProbe.script), language: language)
        }
        checks.append(try await inspectInternalLocalization(language))
        localFixturesPassed = true
        finish(error: nil)
        return
      }
      if basicBrowsingMode {
        guard let browserEngine else { throw ProbeFailure("Basic browsing engine is missing.") }
        checks += try await BasicBrowsingProbe(
          runtime: runtime, engine: browserEngine, store: store, fixture: fixture
        ).run()
        localFixturesPassed = true
        finish(error: nil)
        return
      }
      if localExtensionInstallMode {
        guard browserEngine != nil else {
          throw ProbeFailure("Local extension install engine is missing.")
        }
        fixtureStage = "LocalExtensionInstall"
        checks += try await LocalExtensionInstallProbe(
          runtime: runtime, store: store, root: root, phase: phase
        ).run()
        localFixturesPassed = true
        finish(error: nil)
        return
      }
      if reloadWindowMode {
        guard let browserEngine,
          let profile = store.session.profiles.first(where: {
            $0.id == store.session.selectedSpace.profileID
          })
        else { throw ProbeFailure("Reload probe engine or profile is missing.") }
        checks += try await ReloadWindowProbe(
          runtime: runtime, events: browserEngine.events, root: root, fixture: fixture,
          profile: profile
        ).run()
        localFixturesPassed = true
        finish(error: nil)
        return
      }
      if mediaSessionOnlyMode {
        guard let browserEngine else { throw ProbeFailure("Media session engine is missing.") }
        bootstrapStage = .ready
        fixtureStage = "MediaSession"
        try expect(
          NSApp.windows.allSatisfy {
            !$0.isVisible || ($0.alphaValue == 0 && $0.ignoresMouseEvents)
          },
          "media fixture starts with no visible or interactive window")
        if fixture.path == MusicSessionProbe.route {
          fixtureStage = "MusicSession"
          guard phase == "initial", let runtime = runtime as? ARCShaarRuntime else {
            throw ProbeFailure("Music candidate requires the initial Shaar engine phase.")
          }
          checks += try await MusicSessionProbe(
            runtime: runtime, engine: browserEngine, store: store, fixture: fixture
          ).run()
        } else {
          checks += try await MediaSessionProbe(
            runtime: runtime, engine: browserEngine, store: store, root: root, fixture: fixture,
            phase: phase
          ).run()
        }
        localFixturesPassed = true
        finish(error: nil)
        return
      }
      if fullscreenOnlyMode {
        guard let browserEngine, let runtime = runtime as? ARCShaarRuntime else {
          throw ProbeFailure("Fullscreen engine is missing.")
        }
        bootstrapStage = .ready
        fixtureStage = "Fullscreen"
        checks += try await FullscreenProbe(
          runtime: runtime, engine: browserEngine, store: store, fixture: fixture
        ).run()
        localFixturesPassed = true
        finish(error: nil)
        return
      }
      if pageContextOnlyMode {
        guard let browserEngine else { throw ProbeFailure("Page menu engine is missing.") }
        bootstrapStage = .ready
        fixtureStage = "PageContext"
        checks += try await PageContextProbe(
          engine: browserEngine, store: store, root: root, fixture: fixture
        ).run()
        localFixturesPassed = true
        finish(error: nil)
        return
      }
      if devtoolsRouteOnlyMode {
        guard let browserEngine else { throw ProbeFailure("DevTools route engine is missing.") }
        bootstrapStage = .ready
        fixtureStage = "DevToolsRoute"
        try expect(
          NSApp.windows.allSatisfy { !$0.isVisible },
          "DevTools route starts with hidden windows")
        checks += try await DevToolsRouteProbe(
          engine: browserEngine, store: store, root: root, fixture: fixture,
          phase: phase
        ).run()
        localFixturesPassed = true
        finish(error: nil)
        return
      }
      bootstrapStage = .ready
      if let expectedAfterTermination {
        let tabs = expectedAfterTermination.spaces.flatMap(\.tabs)
        var ready = false
        for _ in 0..<100 {
          ready = tabs.allSatisfy {
            runtime.nativeTabID(forID: $0.id.uuidString) >= 0
              && browserEngine?.pages[$0.id]?.loading == false
          }
          if ready { break }
          try await Task.sleep(for: .milliseconds(100))
        }
        let nativeIDs = tabs.map { runtime.nativeTabID(forID: $0.id.uuidString) }
        try expect(
          ready && Set(nativeIDs).count == tabs.count,
          "every saved tab gets a distinct live native tab after abrupt browser termination")
        try expect(
          AbruptProbeCheckpoint.matchesAfterNavigation(
            store.session, expected: expectedAfterTermination),
          "native startup retains saved profile/Space ownership, ordering, pins, folders, selection, and closed entries after SIGKILL"
        )
      }
      if phase == "initial" {
        try expect(
          firstA["local"] is NSNull && firstB["local"] is NSNull, "fresh profiles have no account")
        for (tab, account) in [(tabA, "alpha"), (tabB, "beta")] {
          _ = try await evaluate(
            tab,
            """
            (() => {
            document.cookie='account=\(account); Path=/; Max-Age=86400; SameSite=Lax';
            localStorage.setItem('account','\(account)');
            sessionStorage.setItem('account','\(account)'); return true;
            })()
            """)
          if tab == tabA {
            let untouchedB = try await snapshot(tabB)
            try expect(
              untouchedB["cookie"] as? String == "" && untouchedB["local"] is NSNull,
              "profile A sign-in leaves profile B empty")
          }
        }
        let shared = try await snapshot(sharedA)
        firstShared = shared
        try expect(
          shared["cookie"] as? String == "account=alpha" && shared["local"] as? String == "alpha"
            && shared["session"] is NSNull,
          "explicitly shared profile shares account storage with a separate tab session")
        var rejected = false
        do { try runtime.openTabID(tabA, profileID: profileB, url: fixture.absoluteString) } catch {
          rejected = true
        }
        try expect(rejected, "live tab cannot be reassigned to another profile")
      }
      let sharedOriginal: [String: Any]
      if let firstShared {
        sharedOriginal = firstShared
      } else {
        sharedOriginal = try await snapshot(sharedA)
      }
      if privateWindowMode {
        fixtureStage = "private-window"
        guard
          let alphaSpace = store.session.spaces.first(where: {
            $0.tabs.contains { $0.id.uuidString == tabA }
          }), let alphaTab = UUID(uuidString: tabA)
        else { throw ProbeFailure("Private fixture lost normal Alpha selection target.") }
        store.perform(.space(alphaSpace.id))
        store.perform(.tab(space: alphaSpace.id, tab: alphaTab))
        var nativeAlphaSelected = false
        var selectionAudit: [AnyHashable: Any] = [:]
        for _ in 0..<100 {
          let selection = runtime.normalProbeSelectionAudit(forTabID: tabA)
          selectionAudit = selection
          nativeAlphaSelected =
            selection["selectedNativeTab"] as? Bool == true
            && selection["displayedNativeWebContents"] as? Bool == true
          if nativeAlphaSelected { break }
          try await Task.sleep(for: .milliseconds(100))
        }
        try expect(
          nativeAlphaSelected,
          "store selects live normal Alpha WebContents before private fixture: \(selectionAudit)")
        try await waitForSessionToSettle()
        let before = store.session
        let privateProbe = PrivateWindowProbe(
          runtime: runtime, root: root, fixture: fixture, phase: phase,
          sourceA: profileA, sourceB: profileB, normalTab: tabA,
          runID: privateWindowRunID!, normalSession: store.session)
        checks += try await privateProbe.run()
        try expect(
          store.session == before, "private fixture leaves normal model and selection unchanged")
      }
      if ProcessInfo.processInfo.environment["SHAAR_NATIVE_WINDOW_ONLY"] == "1" {
        checks += try await runNativeWindowOnlyProbe()
        localFixturesPassed = true
        finish(error: nil)
        return
      }
      if ProcessInfo.processInfo.environment["SHAAR_INSPECTOR_AI_COPY_ONLY"] == "1" {
        guard let browserEngine else {
          throw ProbeFailure("Inspector AI copy probe engine is missing.")
        }
        fixtureStage = "Inspector"
        checks += try await InspectorAICopyProbe(
          engine: browserEngine, store: store, root: root, fixture: fixture, phase: phase
        ).run()
        localFixturesPassed = true
        finish(error: nil)
        return
      }
      if ProcessInfo.processInfo.environment["SHAAR_NATIVE_HOST_ONLY"] == "1" {
        guard let browserEngine else {
          throw ProbeFailure("Native-host-only probe engine is missing.")
        }
        fixtureStage = "NativeHost"
        checks += try await NativeHostProbe(
          primary: browserEngine, store: store, root: root, fixture: fixture, phase: phase
        ).run()
        localFixturesPassed = true
        finish(error: nil)
        return
      }
      fixtureStage = "normal-switches"
      guard
        let alphaSpace = store.session.spaces.first(where: {
          $0.tabs.contains { $0.id.uuidString == tabA }
        })
      else { throw ProbeFailure("Native Alpha tab lost its owning Space.") }
      store.perform(.space(alphaSpace.id))
      try await warmUpSameProfileSpaceSwitches([sharedA, tabA])
      for iteration in 0..<SwitchProbeMetrics.expectedSwitchCount {
        let isShared = iteration.isMultiple(of: 2)
        let tab = isShared ? sharedA : tabA
        let original = isShared ? sharedOriginal : firstA
        guard
          let space = store.session.spaces.first(where: {
            $0.tabs.contains { $0.id.uuidString == tab }
          })
        else { throw ProbeFailure("Native tab lost its owning Space.") }
        let switchStart = ProcessInfo.processInfo.systemUptime
        store.perform(.space(space.id))
        let storeUpdateSeconds = ProcessInfo.processInfo.systemUptime - switchStart
        try expect(
          store.session.selectedSpace.selectedTabID?.uuidString == tab
            && store.session.selectedSpace.profileID.uuidString == profileA,
          "\(phase) Space switch \(iteration + 1) selects the correct native Space and profile")
        let nativeSelection = try await waitForNativeTabSelection(tab)
        let nativeSelectionSeconds = ProcessInfo.processInfo.systemUptime - switchStart
        try expect(
          nativeSelection["selectedNativeTab"] as? Bool == true,
          "\(phase) Space switch \(iteration + 1) selects the native tab")
        let firstPaintStart = ProcessInfo.processInfo.systemUptime
        try await waitForDisplayedNativeTab(
          tab, "\(phase) Space switch \(iteration + 1) displays the selected native tab")
        try await waitForFirstPaint(tab)
        let firstPaintSeconds = ProcessInfo.processInfo.systemUptime - firstPaintStart
        try switchMetrics.record(
          kind: .space, iteration: iteration + 1,
          latencySeconds: nativeSelectionSeconds,
          storeUpdateSeconds: storeUpdateSeconds,
          engineSelectionSeconds: nativeSelectionSeconds - storeUpdateSeconds,
          firstPaintSeconds: firstPaintSeconds,
          residentMemoryBytes: NativeResidentMemory.currentBytes())
        let state = try await snapshot(tab)
        let retainsAccountAndDocument =
          state["cookie"] as? String == "account=alpha"
          && state["local"] as? String == "alpha"
          && state["instance"] as? String == original["instance"] as? String
        try expect(
          retainsAccountAndDocument,
          "\(phase) Space switch \(iteration + 1) retains account and live document")
        try expect(
          phase == "initial" && !isShared
            ? state["session"] as? String == "alpha" : state["session"] is NSNull,
          "\(phase) Space switch \(iteration + 1) preserves tab session storage")
      }
      for iteration in 0..<SwitchProbeMetrics.expectedSwitchCount {
        let isA = !iteration.isMultiple(of: 2)
        let tab = isA ? tabA : tabB
        let account = isA ? "alpha" : "beta"
        guard
          let space = store.session.spaces.first(where: {
            $0.tabs.contains { $0.id.uuidString == tab }
          })
        else { throw ProbeFailure("Native tab lost its owning Space.") }
        let switchStart = ProcessInfo.processInfo.systemUptime
        store.perform(.space(space.id))
        let storeUpdateSeconds = ProcessInfo.processInfo.systemUptime - switchStart
        try expect(
          store.session.selectedSpace.selectedTabID?.uuidString == tab
            && store.session.selectedSpace.profileID.uuidString == (isA ? profileA : profileB),
          "\(phase) Profile switch \(iteration + 1) selects the correct Space and profile")
        let nativeSelection = try await waitForNativeTabSelection(tab)
        let nativeSelectionSeconds = ProcessInfo.processInfo.systemUptime - switchStart
        try expect(
          nativeSelection["selectedNativeTab"] as? Bool == true,
          "\(phase) Profile switch \(iteration + 1) selects the native tab")
        let firstPaintStart = ProcessInfo.processInfo.systemUptime
        try await waitForDisplayedNativeTab(
          tab, "\(phase) Profile switch \(iteration + 1) displays the selected native tab")
        try await waitForFirstPaint(tab)
        let firstPaintSeconds = ProcessInfo.processInfo.systemUptime - firstPaintStart
        try switchMetrics.record(
          kind: .profile, iteration: iteration + 1,
          latencySeconds: nativeSelectionSeconds,
          storeUpdateSeconds: storeUpdateSeconds,
          engineSelectionSeconds: nativeSelectionSeconds - storeUpdateSeconds,
          firstPaintSeconds: firstPaintSeconds,
          residentMemoryBytes: NativeResidentMemory.currentBytes())
        let state = try await snapshot(tab)
        let original = isA ? firstA : firstB
        let retainsAccountAndDocument =
          state["cookie"] as? String == "account=\(account)"
          && state["local"] as? String == account
          && state["instance"] as? String == original["instance"] as? String
        if !retainsAccountAndDocument {
          try JSONSerialization.data(
            withJSONObject: [
              "phase": phase, "iteration": iteration + 1, "tabID": tab,
              "profileID": isA ? profileA : profileB,
              "expectedAccount": account, "original": original, "observed": state,
              "scope":
                "Failure-only snapshot of authored disposable account fixture. No real credentials.",
            ], options: [.prettyPrinted, .sortedKeys]
          ).write(to: root.appending(path: "\(phase)-account-failure.json"), options: .atomic)
        }
        try expect(
          retainsAccountAndDocument,
          "\(phase) Profile switch \(iteration + 1) retains isolated account and live document")
        try expect(
          phase == "initial"
            ? state["session"] as? String == account : state["session"] is NSNull,
          "\(phase) Profile switch \(iteration + 1) preserves tab session storage")
      }
      let switchReport = switchMetrics.report(phase: phase)
      let switchBudget = SwitchProbeMetrics.acceptanceBudgetMilliseconds()
      let switchBudgetLabel = SwitchProbeMetrics.budgetDiagnostic()
      try expect(
        switchReport.withinBudget(.space, budgetMilliseconds: switchBudget),
        "\(phase) Space switch \(switchReport.latencyDiagnostic(for: .space)); \(switchBudgetLabel)"
      )
      try expect(
        switchReport.withinBudget(.profile, budgetMilliseconds: switchBudget),
        "\(phase) Profile switch \(switchReport.latencyDiagnostic(for: .profile)); \(switchBudgetLabel)"
      )
      let profileIDs = store.session.profiles.map(\.id)
      let restored = BrowserStore(
        sessionFile: SessionFile(url: root.appending(path: "session.json")))
      try expect(
        restored.session.profiles.map(\.id) == profileIDs,
        "profile identities survive session restore")
      try expect(
        store.storageNotice == nil && browserEngine?.notice == nil,
        "native shell and engine report no storage errors; sessionNotice=\(store.storageNotice ?? "none"), engineNotice=\(browserEngine?.notice ?? "none")"
      )
      store.perform(.space(store.session.spaces[0].id))
      try await Task.sleep(for: .milliseconds(200))
      let picture: Data? = await withCheckedContinuation { continuation in
        runtime.captureProbeTabID(tabA) { continuation.resume(returning: $0) }
      }
      try expect(picture != nil, "Chromium captures the authored fixture without a visible window")
      try picture?.write(to: root.appending(path: "\(phase)-page.png"), options: .atomic)
      try renderShell(name: "\(phase)-native.png")
      store.showCommand()
      try await Task.sleep(for: .milliseconds(200))
      try renderShell(name: "\(phase)-command.png")
      store.dismissCommand()
      if let browserEngine {
        fixtureStage = "Extension"
        checks += try await ExtensionProbe(
          runtime: runtime, engine: browserEngine, store: store,
          root: root, phase: phase
        ).run()
        fixtureStage = "Reopen"
        checks += try await ReopenProbe(
          runtime: runtime, engine: browserEngine, store: store, root: root, phase: phase
        ).run()
        fixtureStage = "LocalExtensionInstall"
        checks += try await LocalExtensionInstallProbe(
          runtime: runtime, store: store, root: root, phase: phase
        ).run()
        fixtureStage = "PageFind"
        checks += try await PageFindProbe(
          runtime: runtime, store: store, root: root, phase: phase
        ).run()
        fixtureStage = "MediaPermission"
        checks += try await MediaPermissionProbe(
          runtime: runtime, engine: browserEngine, store: store,
          root: root, phase: phase
        ).run()
        fixtureStage = "MediaDeviceChoice"
        checks += try await MediaDeviceChoiceProbe(runtime: runtime, store: store).run()
        fixtureStage = "MediaSession"
        checks += try await MediaSessionProbe(
          runtime: runtime, engine: browserEngine, store: store, root: root, fixture: fixture,
          phase: phase
        ).run()
        fixtureStage = "Download"
        checks += try await DownloadProbe(
          runtime: runtime, engine: browserEngine, store: store, root: root, phase: phase
        ).run()
        fixtureStage = "Ordering"
        checks += try await OrderingProbe(
          runtime: runtime, engine: browserEngine, store: store, root: root, phase: phase
        ).run()
        fixtureStage = "Folder"
        checks += try await FolderProbe(
          runtime: runtime, engine: browserEngine, store: store, root: root, phase: phase
        ).run()
        fixtureStage = "Library"
        checks += try await LibraryProbe(
          runtime: runtime, engine: browserEngine, store: store, root: root, fixture: fixture,
          phase: phase
        ).run()
        fixtureStage = "RendererRecovery"
        let rendererRecovery = RendererRecoveryProbe(
          runtime: runtime, engine: browserEngine, store: store, root: root, fixture: fixture,
          phase: phase)
        checks += try await rendererRecovery.run()
        rendererRecoveryStatus = rendererRecovery.status.rawValue
        fixtureStage = "NativeWindow"
        checks += try await NativeWindowProbe(
          runtime: runtime, engine: browserEngine, store: store, root: root, fixture: fixture,
          phase: phase
        ).run()
        fixtureStage = "WindowClient"
        checks += try await WindowClientProbe(
          primary: browserEngine, store: store, root: root, fixture: fixture, phase: phase
        ).run()
        fixtureStage = "NativeSelection"
        checks += try await NativeSelectionProbe(
          primary: browserEngine, store: store, root: root, fixture: fixture, phase: phase
        ).run()
        fixtureStage = "Workspace"
        checks += try await WorkspaceProbe(
          primary: browserEngine, store: store, root: root, fixture: fixture, phase: phase
        ).run()
        fixtureStage = "NativeFavorites"
        let nativeFavorites = try NativeFavoritesProbe(
          primary: browserEngine, root: root, fixture: fixture, phase: phase)
        nativeFavoritesProbe = nativeFavorites
        checks += try await nativeFavorites.run()
        fixtureStage = "NativeHost"
        let nativeHost = try NativeHostProbe(
          primary: browserEngine, store: store, root: root, fixture: fixture, phase: phase)
        nativeHostProbe = nativeHost
        checks += try await nativeHost.run()
        fixtureStage = "SiteControls"
        checks += try await SiteControlsProbe(
          engine: browserEngine, store: store, root: root, fixture: fixture, phase: phase
        ).run()
        fixtureStage = "DevTools"
        checks += try await DevToolsProbe(
          engine: browserEngine, store: store, root: root, fixture: fixture, phase: phase
        ).run()
        fixtureStage = "Inspector"
        checks += try await InspectorProbe(
          engine: browserEngine, store: store, root: root, fixture: fixture, phase: phase
        ).run()
        fixtureStage = "PageTools"
        checks += try await InspectorPageToolsProbe(
          engine: browserEngine, store: store, root: root, fixture: fixture, phase: phase
        ).run()
        fixtureStage = "normal-fixtures-complete"
        localFixturesPassed = true
        if includeBitwarden {
          checks += try await BitwardenProbe(
            runtime: runtime, engine: browserEngine, store: store,
            root: root, fixture: fixture, phase: phase,
            onboardingControl: bitwardenOnboardingControl,
            spaceName: "Bitwarden store probe"
          ).run()
        }
      }
      if awaitAbruptTermination {
        try store.flushSaves()
        try expect(
          try SessionFile(url: root.appending(path: "session.json")).load() == store.session,
          "pre-termination checkpoint matches the last completed session save")
        try AbruptProbeCheckpoint.record(
          root: root, session: store.session, checks: checks,
          chromiumVersion: runtime.chromiumVersion)
        // Keep the real engine loop alive. The parent must observe readiness and SIGKILL this owned process group.
        return
      }
      // Allow Chromium's normal persistent-cookie transaction to commit before graceful shutdown.
      try await Task.sleep(for: .seconds(2))
      finish(error: nil)
    } catch { finish(error: error) }
  }

  private func runNativeWindowOnlyProbe() async throws -> [String] {
    guard store.session.spaces.count >= 3 else {
      throw ProbeFailure("Native-window probe requires three restored profile Spaces.")
    }
    let primaryWindowID = runtime.primaryWindowID
    let secondaryWindowID = UUID().uuidString
    let secondaryTabID = UUID().uuidString
    try runtime.createWindowID(secondaryWindowID)
    defer { _ = runtime.closeWindowID(secondaryWindowID) }
    try runtime.openTabID(
      secondaryTabID, profileID: profileA, windowID: secondaryWindowID,
      url: fixture.absoluteString)
    fixtureStage = "NativeWindow"
    var primaryChromeID: Int32 = -1
    var secondaryChromeID: Int32 = -1
    for _ in 0..<100 {
      primaryChromeID = runtime.chromeWindowID(
        forProfileID: profileA, windowID: primaryWindowID)
      secondaryChromeID = runtime.chromeWindowID(
        forProfileID: profileA, windowID: secondaryWindowID)
      if primaryChromeID >= 0 && secondaryChromeID >= 0 { break }
      try await Task.sleep(for: .milliseconds(100))
    }
    try expect(
      primaryChromeID >= 0 && secondaryChromeID >= 0 && primaryChromeID != secondaryChromeID,
      "same-profile native windows have distinct real Chromium window IDs")
    return checks
  }

  /// Opens the shipping inspector and arms a read counter before the idle window.
  private func openMeasurementInspector(_ engine: BrowserEngine) async throws {
    guard let target = engine.siteControlTarget else {
      throw ProbeFailure("Measurement inspector has no page.")
    }
    engine.toggleInspector(for: target)
    guard let model = engine.inspectors[target.tabID], model.isOpen else {
      throw ProbeFailure("Measurement inspector did not open.")
    }
    let deadline = ProcessInfo.processInfo.systemUptime + 10
    while ProcessInfo.processInfo.systemUptime < deadline {
      if let installed = try? await model.evaluate("!!globalThis.__shaarInspectorV2") as? Bool,
        installed
      {
        _ = try await model.evaluate(Self.inspectorPollCounter)
        let locked =
          try await model.evaluate(
            "globalThis.__shaarInspectorV2.select(document.querySelector('main') || document.body) === true"
          ) as? Bool
        guard locked == true else {
          throw ProbeFailure("Measurement inspector did not lock an element.")
        }
        try await Task.sleep(for: .seconds(2))
        _ = try await model.evaluate("globalThis.__shaarInspectorPollCalls = 0; true")
        return
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw ProbeFailure("Measurement inspector script did not install.")
  }

  /// Writes how often the open inspector reads the page while the process is held.
  private func recordInspectorPoll(_ engine: BrowserEngine, seconds: Double) async throws {
    let sidecar = output.deletingLastPathComponent().appending(path: "inspector-poll.json")
    let started = Date()
    var samples: [[String: Int]] = []
    while Date().timeIntervalSince(started) < seconds {
      try await Task.sleep(for: .seconds(1))
      let elapsed = Int(Date().timeIntervalSince(started).rounded())
      let calls = try await inspectorPollCalls(engine)
      samples.append(["elapsedSeconds": elapsed, "calls": calls])
      let payload: [String: Any] = ["samples": samples]
      if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) {
        try? data.write(to: sidecar, options: .atomic)
      }
    }
  }

  private func inspectorPollCalls(_ engine: BrowserEngine) async throws -> Int {
    guard let target = engine.siteControlTarget,
      let model = engine.inspectors[target.tabID], model.isOpen
    else { throw ProbeFailure("Inspector poll counter was missing.") }
    let value = try? await model.evaluate("globalThis.__shaarInspectorPollCalls")
    let calls: Int?
    if let exact = value as? Int {
      calls = exact
    } else if let exact = value as? Double {
      calls = Int(exact)
    } else {
      calls = nil
    }
    guard let calls, calls >= 0 else {
      throw ProbeFailure("Inspector poll counter was missing.")
    }
    return calls
  }

  private static let inspectorPollCounter = """
    (() => {
      const inspector = globalThis.__shaarInspectorV2;
      if (!inspector || inspector.__shaarPollWrapped) return true;
      const read = inspector.read.bind(inspector);
      globalThis.__shaarInspectorPollCalls = 0;
      inspector.read = () => {
        globalThis.__shaarInspectorPollCalls += 1;
        return read();
      };
      inspector.__shaarPollWrapped = true;
      return true;
    })()
    """

  private func waitUntilMeasurementPage(_ tabID: String) async throws {
    let deadline = ProcessInfo.processInfo.systemUptime + 60
    while ProcessInfo.processInfo.systemUptime < deadline {
      if let value = try? await evaluate(tabID, "document.readyState"),
        let state = value as? String, state == "complete"
      {
        return
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw ProbeFailure("Measurement fixture did not finish loading in \(tabID).")
  }

  private func sleepMeasurementTabs(_ engine: BrowserEngine, target: Int) async throws {
    let deadline = ProcessInfo.processInfo.systemUptime + 30
    while store.sleepingTabIDs.count < target {
      guard ProcessInfo.processInfo.systemUptime < deadline else {
        throw ProbeFailure(
          "Only \(store.sleepingTabIDs.count) of \(target) eligible measurement tabs slept.")
      }
      engine.sleepForMemoryPressure()
      try await Task.sleep(for: .milliseconds(100))
    }
  }

  private func argumentValue(_ name: String) -> String? {
    guard let index = CommandLine.arguments.firstIndex(of: name),
      CommandLine.arguments.indices.contains(index + 1)
    else { return nil }
    return CommandLine.arguments[index + 1]
  }

  private func renderShell(name: String) throws {
    guard let host else { throw ProbeFailure("Native shell is missing.") }
    host.layoutSubtreeIfNeeded()
    guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
      throw ProbeFailure("Native shell could not create an offscreen bitmap.")
    }
    host.cacheDisplay(in: host.bounds, to: bitmap)
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
      throw ProbeFailure("Native shell could not encode its preview.")
    }
    try png.write(to: root.appending(path: name), options: .atomic)
  }

  private func finish(error: Error?) {
    guard !finished else { return }
    finished = true
    resultError = error
    if privateWindowMode {
      let report = root.appending(path: "\(phase)-private-window.json")
      if !FileManager.default.fileExists(atPath: report.path) {
        let message =
          resultError?.localizedDescription
          ?? "Private-window probe ended without its evidence report."
        do {
          try PrivateWindowProbe.writeEarlyFailure(
            root: root, phase: phase, runID: privateWindowRunID!, error: message)
        } catch {
          resultError = ProbeFailure(
            "\(message) Private-window report write failed: \(error.localizedDescription)")
        }
      }
    }
    do { try nativeHostProbe?.prepareForQuit() } catch {
      resultError = ProbeFailure(
        "\(resultError?.localizedDescription ?? "") Host quit snapshot: \(error.localizedDescription)"
      )
      localFixturesPassed = false
    }
    do { try nativeFavoritesProbe?.prepareForQuit() } catch {
      resultError = ProbeFailure(
        "\(resultError?.localizedDescription ?? "") Favorites quit snapshot: \(error.localizedDescription)"
      )
      localFixturesPassed = false
    }
    passed = resultError == nil && !externalAppConsentMode
    if !externalAppConsentMode { writeReport() }
    quit()
  }

  /// The quit probe must leave through the host's own Quit command, as a person would.
  private func quit() {
    guard let quitExitProbe else {
      if let browserEngine {
        browserEngine.events.quit()
      } else {
        runtime.quit()
      }
      return
    }
    do { try quitExitProbe.requestQuit() } catch {
      resultError = ProbeFailure(
        "\(resultError?.localizedDescription ?? "") Quit request: \(error.localizedDescription)")
      passed = false
      writeReport()
      runtime.quit()
    }
  }

  private func normalBrowsingSmoke() async throws {
    let space = store.session.selectedSpaceID
    guard store.session.selectedSpace.profileID.uuidString == profileA else {
      throw ProbeFailure("Normal smoke did not start in its owned profile.")
    }
    while store.session.selectedSpace.tabs.count < 3 {
      let previousCount = store.session.selectedSpace.tabs.count
      store.perform(.open(fixture))
      guard store.session.selectedSpace.tabs.count == previousCount + 1 else {
        throw ProbeFailure("Normal smoke could not open a product tab.")
      }
    }
    let tabs = store.session.selectedSpace.tabs.prefix(3).map { $0.id.uuidString }
    guard tabs.contains(tabA), tabs.count == 3, Set(tabs).count == 3 else {
      throw ProbeFailure("Normal smoke did not retain three tabs in one space.")
    }
    for tab in tabs {
      store.perform(.tab(space: space, tab: UUID(uuidString: tab)!))
      _ = try await snapshot(tab)
      try await waitForDisplayedNativeTab(tab, "normal smoke tab owns live displayed WebContents")
      var rendered = false
      var darkCapture = false
      for _ in 0..<Int(100 * ProbeTimeout.scale) {
        if runtime.windowID(forTabID: tab) == runtime.primaryWindowID,
          let data: Data = await withCheckedContinuation({ continuation in
            runtime.captureProbeTabID(tab) { continuation.resume(returning: $0) }
          }), data.count > 4096,
          let bitmap = NSBitmapImageRep(data: data), bitmap.pixelsWide > 100,
          bitmap.pixelsHigh > 100
        {
          let center = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?
            .usingColorSpace(.deviceRGB)
          if let center {
            let luminance =
              (center.redComponent + center.greenComponent + center.blueComponent) / 3
            if luminance > 0.5 {
              rendered = true
              break
            }
            darkCapture = true
          }
        }
        try await Task.sleep(for: .milliseconds(100))
      }
      guard rendered else {
        throw ProbeFailure(
          darkCapture
            ? "Normal smoke tab rendered a dark page."
            : "Normal smoke tab did not render in its hidden window.")
      }
    }
    checks.append("three normal tabs navigate and render in one hidden window")
    store.showCommand()
    store.commandQuery = "shaar normal smoke search"
    guard
      let action = store.results.compactMap({ result -> CommandAction? in
        if case .open(let url) = result.action,
          URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: {
            $0.name == "q" && $0.value == "shaar normal smoke search"
          }) == true
        {
          return result.action
        }
        return nil
      }).first
    else { throw ProbeFailure("Normal address bar did not offer a web search.") }
    store.perform(action)
    guard let selected = store.session.selectedSpace.selectedTab else {
      throw ProbeFailure("Normal address bar did not open its search tab.")
    }
    for _ in 0..<100 {
      if runtime.windowID(forTabID: selected.id.uuidString) == runtime.primaryWindowID,
        runtime.view(forTabID: selected.id.uuidString) != nil,
        runtime.normalProbeSelectionAudit(forTabID: selected.id.uuidString)[
          "displayedNativeWebContents"]
          as? Bool == true
      {
        checks.append("normal address bar search opens a live native tab")
        return
      }
      try await Task.sleep(for: .milliseconds(50))
    }
    throw ProbeFailure("Normal address bar search did not create live WebContents.")
  }

  private func auditNativeHostShutdown() {
    if let quitExitProbe {
      do {
        checks += try quitExitProbe.auditAfterQuit()
      } catch {
        if resultError == nil { resultError = error }
        passed = false
      }
      writeReport()
      return
    }
    if externalAppConsentMode {
      let engineClosed = browserEngine?.isClosed == true
      let primaryWindowClosed = runtime.window(forID: runtime.primaryWindowID) == nil
      let evidence = externalAppConsentProbe?.auditAfterQuit(
        engineClosed: engineClosed, primaryWindowClosed: primaryWindowClosed)
      externalAppEvidence = evidence
      passed = evidence?.complete == true && resultError == nil
      if !passed && resultError == nil {
        resultError = ProbeFailure("External-app consent proof incomplete.")
      }
      localFixturesPassed = false
      writeExternalAppReport(evidence)
      writeReport()
      return
    }
    if savedTabCapacityMode {
      do {
        let routerClientCount = browserEngine?.events.router.clients.count ?? -1
        let primaryWindowClosed = runtime.window(forID: runtime.primaryWindowID) == nil
        let engineClosed = browserEngine?.isClosed == true
        try savedTabCapacityProbe?.recordCleanupAudit(
          engineClosed: engineClosed, primaryWindowClosed: primaryWindowClosed,
          routerClientCount: routerClientCount)
        guard engineClosed, primaryWindowClosed, routerClientCount == 0 else {
          throw SavedTabCapacityFailure(
            "Owned window or runtime router client survived engine quit.")
        }
        checks.append("Engine quit closed owned window and removed its runtime router client")
      } catch {
        resultError = ProbeFailure(
          "\(resultError?.localizedDescription ?? "") Capacity cleanup audit: \(error.localizedDescription)"
        )
        passed = false
      }
      writeReport()
      return
    }
    if basicBrowsingMode || storePageOnlyMode || localExtensionInstallMode || reloadWindowMode
      || devModeOnly
      || mediaSessionOnlyMode
      || devtoolsRouteOnlyMode || pageContextOnlyMode || fullscreenOnlyMode
    {
      let engineClosed = browserEngine?.isClosed == true
      let primaryWindowClosed = runtime.window(forID: runtime.primaryWindowID) == nil
      let routerClientCount = browserEngine?.events.router.clients.count ?? -1
      if !engineClosed || !primaryWindowClosed || routerClientCount != 0 {
        resultError = ProbeFailure(
          "Basic browsing quit left engine/window/router state live: engineClosed=\(engineClosed), windowClosed=\(primaryWindowClosed), routerClients=\(routerClientCount)."
        )
        passed = false
      } else {
        checks.append("clean quit closes the normal window and engine client")
      }
      writeReport()
      return
    }
    guard localFixturesPassed else { return }
    do { checks += try nativeHostProbe?.auditAfterQuit() ?? [] } catch {
      resultError = ProbeFailure(
        "\(resultError?.localizedDescription ?? "") Host shutdown audit: \(error.localizedDescription)"
      )
      passed = false
      localFixturesPassed = false
    }
    do { checks += try nativeFavoritesProbe?.auditAfterQuit() ?? [] } catch {
      resultError = ProbeFailure(
        "\(resultError?.localizedDescription ?? "") Favorites shutdown audit: \(error.localizedDescription)"
      )
      passed = false
      localFixturesPassed = false
    }
    writeReport()
  }

  private var timeoutSeconds: Double {
    baseTimeoutSeconds * ProbeTimeout.scale
  }

  private var baseTimeoutSeconds: Double {
    if basicBrowsingMode || storePageOnlyMode || localExtensionInstallMode || reloadWindowMode
      || devModeOnly
      || mediaSessionOnlyMode
      || devtoolsRouteOnlyMode || pageContextOnlyMode || fullscreenOnlyMode
    {
      return 180
    }
    if externalAppConsentMode || savedTabCapacityMode { return 180 }
    if quitExitMode { return 90 }
    if sessionRecoveryMode { return 90 }
    if privateMultiTabMode { return 90 }
    return privateWindowMode ? 210 : 255
  }

  private var probeMode: String {
    if storePageOnlyMode { return "web-store-page-only" }
    if libraryOnlyMode { return "library-only" }
    if bitwardenOnlyMode { return "bitwarden-only" }
    if basicBrowsingMode { return "basic-browsing" }
    if localExtensionInstallMode { return "local-extension-install-only" }
    if reloadWindowMode { return "reload-window" }
    if devModeOnly { return DevelopmentModeProbe.mode }
    if mediaSessionOnlyMode { return "media-session-only" }
    if devtoolsRouteOnlyMode { return "devtools-route-only" }
    if pageContextOnlyMode { return "page-context-only" }
    if fullscreenOnlyMode { return "fullscreen-only" }
    if localizationMode { return "localization-only" }
    if privateWindowMode { return PrivateWindowProbe.mode }
    if privateMultiTabMode { return "private-multitab-owned-engine-fixture" }
    if quitExitMode { return QuitExitProbe.mode }
    if externalAppConsentMode { return ExternalAppConsentProbe.mode }
    if sessionRecoveryMode { return SessionRecoveryProbe.mode }
    return savedTabCapacityMode ? SavedTabCapacityFixture.mode : "full-fixture"
  }

  private var reportScope: String {
    if storePageOnlyMode {
      return
        "Owned hidden window and disposable profile on the public Chrome Web Store. No install is attempted."
    }
    if reloadWindowMode {
      return
        "Owned hidden windows, two authored loopback origins, and failed-page Reload. No desktop input or existing user profile is used."
    }
    if basicBrowsingMode {
      return
        "Owned hidden normal window, unauthenticated Google search results, and authored loopback tabs. No existing browser profile or account is opened."
    }
    if localExtensionInstallMode {
      return "Owned hidden normal window, an authored unpacked MV3 fixture, and one loopback tab "
        + "in a disposable profile. No existing browser profile or account is opened."
    }
    if devModeOnly {
      return
        "Owned hidden normal window and authored loopback Next.js/Vite fixtures. No existing profile or external origin."
    }
    if mediaSessionOnlyMode {
      return
        "Owned hidden normal window and authored loopback media. No user profile, external media site, or audible output is opened."
    }
    if fullscreenOnlyMode {
      return "Hidden loopback HTML fullscreen. No native Space or system input."
    }
    if pageContextOnlyMode {
      return
        "Hidden page menu actions on loopback content with a private pasteboard and disposable profiles."
    }
    if devtoolsRouteOnlyMode {
      return
        "Owned hidden normal window, DevTools frontend URL routing, and Node discovery attachment."
    }
    if localizationMode {
      return
        "Owned marked temporary engine profile and authored loopback fixture. No user profile or external origin."
    }
    if savedTabCapacityMode { return SavedTabCapacityFixture.scope }
    if externalAppConsentMode { return ExternalAppConsentProbe.scope }
    if quitExitMode {
      return quitPendingNavigation ? QuitExitProbe.pendingNavigationScope : QuitExitProbe.scope
    }
    if sessionRecoveryMode { return SessionRecoveryProbe.scope }
    if privateWindowMode {
      return
        "Owned private-window fixture composed with normal engine fixture. No real account or third-party service."
    }
    if privateMultiTabMode {
      return
        "One hidden private window, three rendered authored loopback tabs, and a disposable profile."
    }
    if includeBitwarden {
      return
        "Disposable fixtures plus a Bitwarden extension store probe. No account credentials entered."
    }
    return
      "Disposable account and component-loaded MV3 fixtures. Store installation, Google Workspace and Bitwarden are not tested."
  }

  private func writeReport() {
    let metricsURL = root.appending(path: "\(phase)-switch-metrics.json")
    let errorReport: Any
    let capacityRunID: Any
    if let savedTabCapacityFixture {
      capacityRunID = savedTabCapacityFixture.runID.uuidString
    } else {
      capacityRunID = NSNull()
    }
    errorReport = resultError.map { $0.localizedDescription } ?? NSNull()
    let report: [String: Any] = [
      "phase": phase, "passed": passed, "chromiumVersion": runtime.chromiumVersion,
      "probeMode": probeMode,
      "libraryOnly": libraryOnlyMode,
      "bitwardenOnly": bitwardenOnlyMode,
      "reloadWindowOnly": reloadWindowMode,
      "localExtensionInstallOnly": localExtensionInstallMode,
      "devModeOnly": devModeOnly,
      "savedTabCapacityOnly": savedTabCapacityMode,
      "savedTabCapacityProbe": savedTabCapacityMode,
      "savedTabCapacityRunID": capacityRunID,
      "bitwardenStoreProbe": includeBitwarden,
      "webStorePageOnly": storePageOnlyMode,
      "allWindowsHidden": NSApp.windows.allSatisfy { !$0.isVisible },
      "bitwardenOnboardingControl": bitwardenOnboardingControl,
      "externalAppConsentOnly": externalAppConsentMode,
      "externalAppConsentProbe": externalAppConsentMode,
      "externalAppConsentRunID": externalAppEvidence?.runID as Any? ?? NSNull(),
      "privateWindowOnly": privateWindowMode,
      "privateMultiTabOnly": privateMultiTabMode,
      "quitExitOnly": quitExitMode,
      "quitPendingNavigation": quitPendingNavigation,
      "privateWindowProbe": privateWindowMode,
      "sessionRecoveryOnly": sessionRecoveryMode,
      "abruptRecoveryProbe": expectedAfterTermination != nil,
      "localFixturesPassed": localFixturesPassed,
      "nativeFavoritesPassed": nativeFavoritesProbe?.passed ?? false,
      "bootstrapStage": bootstrapStage.rawValue,
      "fixtureStage": fixtureStage,
      "rendererRecoveryStatus": rendererRecoveryStatus,
      "checkCount": checks.count,
      "checks": checks,
      "error": errorReport,
      "scope": reportScope,
    ]
    do {
      try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        .write(to: output, options: .atomic)
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      try encoder.encode(switchMetrics.report(phase: phase)).write(to: metricsURL, options: .atomic)
    } catch {
      passed = false
      var staleReceiptRemains = false
      for receipt in [output, metricsURL] where FileManager.default.fileExists(atPath: receipt.path)
      {
        do {
          try FileManager.default.removeItem(at: receipt)
        } catch {
          staleReceiptRemains = true
        }
      }
      resultError = ProbeFailure("Probe report write failed.")
      let message = "Probe report failed: \(error.localizedDescription)"
      FileHandle.standardError.write(
        Data(
          "\(message)\(staleReceiptRemains ? " Prior successful receipt could not be removed." : "")\n"
            .utf8))
    }
  }

  private func writeExternalAppReport(_ evidence: ExternalAppConsentProbe.Evidence?) {
    guard let evidence else { return }
    let names = ExternalAppConsentProbe.checkNames
    var report: [String: Any] = [
      "schema": 1, "mode": ExternalAppConsentProbe.mode, "scope": ExternalAppConsentProbe.scope,
      "phase": phase, "runID": evidence.runID, "passed": evidence.complete,
      "checks": names, "checkCount": names.count,
      "approvedRequests": evidence.approvedRequests, "launchCount": evidence.launchCount,
      "deniedRequests": evidence.deniedRequests, "cleanup": evidence.cleanup,
    ]
    for (index, key) in names.enumerated() { report[key] = evidence.checks[index] }
    do {
      let data = try JSONSerialization.data(
        withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
      try data.write(
        to: root.appending(path: "\(phase)-external-app-consent.json"), options: .atomic)
    } catch {
      passed = false
      resultError = ProbeFailure("External-app consent report write failed.")
    }
  }
}

enum EngineProbeMeasurementTabCount: Equatable {
  case absent
  case valid(Int)
  case invalid

  private static let allowed: Set<Int> = [1, 10, 30, 50, 100]

  static func parse(arguments: [String]) -> Self {
    let indexes = arguments.indices.filter { arguments[$0] == "--probe-measure-tabs" }
    guard !indexes.isEmpty else { return .absent }
    guard indexes.count == 1, let index = indexes.first else { return .invalid }
    guard arguments.indices.contains(index + 1),
      let count = Int(arguments[index + 1]), allowed.contains(count)
    else { return .invalid }
    return .valid(count)
  }
}

private struct ProbeFailure: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

/// Slower machines, such as GPU-less CI virtual machines, stretch every probe deadline by
/// `SHAAR_PROBE_TIMEOUT_SCALE` (at least 1) so a slow run is not reported as a hang.
enum ProbeTimeout {
  static var scale: Double {
    scale(from: ProcessInfo.processInfo.environment["SHAAR_PROBE_TIMEOUT_SCALE"])
  }

  static func scale(from value: String?) -> Double {
    guard let scale = value.flatMap(Double.init), scale.isFinite else { return 1 }
    return max(1, scale)
  }
}

enum ProbeStability {
  static func nextSampleCount(_ count: Int, matches: Bool) -> Int {
    matches ? count + 1 : 0
  }
}
