// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Foundation

@testable import ArcusisBrowser

enum ShaarSavePromptProbeScenario: Equatable {
  case save(SavePromptRequest.Kind)
  case dismiss(SavePromptRequest.Kind)
  case neverPassword

  static let all: [ShaarSavePromptProbeScenario] = [
    .dismiss(.password), .save(.password),
    .dismiss(.card), .save(.card),
    .dismiss(.address), .save(.address),
    .neverPassword,
  ]

  static func selected(passwordOnly: Bool) -> [ShaarSavePromptProbeScenario] {
    passwordOnly ? [.save(.password)] : all
  }

  var label: String {
    switch self {
    case .save(let kind): return "save:\(kind.rawValue)"
    case .dismiss(let kind): return "dismiss:\(kind.rawValue)"
    case .neverPassword: return "never:password"
    }
  }
}

/// Where the probe is, so a run killed mid-scenario still names the stalled step.
struct ShaarSavePromptProbeProgress {
  let totalScenarios: Int
  private let started = Date()
  private(set) var rows: [[String: Any]] = []
  private var scenario = ""
  private var stage = ""
  private var stageStartedSeconds = 0.0

  init(totalScenarios: Int) {
    self.totalScenarios = totalScenarios
  }

  mutating func begin(_ scenario: String) {
    self.scenario = scenario
    mark("start")
  }

  mutating func mark(_ stage: String) {
    self.stage = stage
    stageStartedSeconds = Date().timeIntervalSince(started)
  }

  mutating func record(_ row: [String: Any]) {
    rows.append(row)
    mark("done")
  }

  var json: [String: Any] {
    [
      "scenario": scenario, "stage": stage,
      "stageStartedSeconds": (stageStartedSeconds * 10).rounded() / 10,
      "completedScenarios": rows.count, "totalScenarios": totalScenarios,
    ]
  }
}

@MainActor
final class ShaarSavePromptRenderSurface {
  private let window: NSWindow
  private let previousAlphaValue: CGFloat
  private let previouslyIgnoredMouseEvents: Bool
  private var finished = false

  init(window: NSWindow, focusTab: () -> Void) {
    self.window = window
    previousAlphaValue = window.alphaValue
    previouslyIgnoredMouseEvents = window.ignoresMouseEvents
    focusTab()
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    // orderFront does not activate the app or make the browser window key.
    window.orderFront(nil)
  }

  var isPresentingFramesWithoutInputOrFocus: Bool {
    window.isVisible && window.alphaValue == 0 && window.ignoresMouseEvents
      && !window.isKeyWindow
  }

  @discardableResult
  func orderOutAndRestore() -> Bool {
    guard !finished else { return !window.isVisible }
    finished = true
    window.orderOut(nil)
    window.alphaValue = previousAlphaValue
    window.ignoresMouseEvents = previouslyIgnoredMouseEvents
    return !window.isVisible
  }
}

/// Hidden verification check for Chromium save offers.
@MainActor enum ShaarSavePromptProbe {
  static func seedNormalProfileSavePreferences(
    profileIDs: [UUID], dataRoot: URL, fileManager: FileManager = .default
  ) throws -> [URL] {
    try profileIDs.map { profileID in
      let directory = dataRoot.appending(
        path: "Profile \(profileID.uuidString.lowercased())", directoryHint: .isDirectory)
      try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
      let preferencesURL = directory.appending(path: "Preferences")
      var preferences =
        (try? JSONSerialization.jsonObject(with: Data(contentsOf: preferencesURL)))
        as? [String: Any] ?? [:]
      preferences["credentials_enable_service"] = true
      var autofill = preferences["autofill"] as? [String: Any] ?? [:]
      autofill["profile_enabled"] = true
      autofill["credit_card_enabled"] = true
      preferences["autofill"] = autofill
      let data = try JSONSerialization.data(withJSONObject: preferences, options: [.sortedKeys])
      try data.write(to: preferencesURL, options: .atomic)
      return preferencesURL
    }
  }

  static func cardExpiryYear(relativeTo date: Date) -> String {
    String(Calendar.current.component(.year, from: date) + 4)
  }

  private static var trustedTextDiagnostics: [[String: Any]] = []
  private static var progress = ShaarSavePromptProbeProgress(totalScenarios: 0)
  private static var progressURL: URL?

  static func run(
    frameworkURL: URL, outputURL: URL, pageURL: URL?, neverPageURL: URL?,
    passwordOnly: Bool = false
  ) -> Int32 {
    guard isLoopbackPage(pageURL), isLoopbackPage(neverPageURL),
      let pageURL, let neverPageURL
    else { return 2 }
    let root = outputURL.deletingLastPathComponent().appending(path: "profile")
    do {
      let workspace = try BrowserWorkspaceStore(
        file: WorkspaceFile(
          url: root.appending(path: "workspace.json"),
          legacySessionURL: root.appending(path: "session.json")))
      let runtime = try ARCShaarRuntime(frameworkURL: frameworkURL)
      let dataRoot = outputURL.deletingLastPathComponent().appending(path: "Chromium")
      _ = try seedNormalProfileSavePreferences(
        profileIDs: workspace.workspace.catalog.profiles.map(\.id), dataRoot: dataRoot)
      let host = NativeBrowserHost(
        events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
        presentation: .hiddenProbe)
      runtime.onReady = { [weak host] in
        guard let host else { return }
        NSApp.setActivationPolicy(.prohibited)
        Task {
          await exercise(
            host: host, runtime: runtime, base: pageURL, neverBase: neverPageURL,
            outputURL: outputURL, passwordOnly: passwordOnly)
        }
      }
      return withExtendedLifetime(host) {
        let code = runtime.run(withDataDirectory: dataRoot, testing: true)
        host.detach()
        return code
      }
    } catch {
      write(["passed": false, "error": error.localizedDescription], to: outputURL)
      return 1
    }
  }

  private static func isLoopbackPage(_ url: URL?) -> Bool {
    url?.scheme == "http" && url?.host == "127.0.0.1" && url?.port != nil
  }

  private static func exercise(
    host: NativeBrowserHost, runtime: ARCShaarRuntime, base: URL, neverBase: URL,
    outputURL: URL, passwordOnly: Bool
  ) async {
    trustedTextDiagnostics = []
    let scenarios = ShaarSavePromptProbeScenario.selected(passwordOnly: passwordOnly)
    progress = ShaarSavePromptProbeProgress(totalScenarios: scenarios.count)
    progressURL = outputURL
    defer {
      progressURL = nil
      let rows = progress.rows
      hideWindows()
      let hidden = NSApp.windows.allSatisfy { !$0.isVisible }
      let onScreen = windowsOnScreen()
      let surfacePresentedSafely =
        rows.count == scenarios.count
        && rows.allSatisfy { $0["renderSurfacePresentedSafely"] as? Bool == true }
      let surfaceOrderedOut =
        rows.count == scenarios.count
        && rows.allSatisfy { $0["renderSurfaceOrderedOut"] as? Bool == true }
      let renderFramesCaptured =
        rows.count == scenarios.count
        && rows.allSatisfy { $0["renderFrameCaptured"] as? Bool == true }
      let passed =
        rows.count == scenarios.count
        && rows.allSatisfy { $0["passed"] as? Bool == true }
        && surfacePresentedSafely && surfaceOrderedOut && renderFramesCaptured
        && hidden && !onScreen
      write(
        [
          "passed": passed, "rows": rows, "allWindowsHidden": hidden,
          "windowsOnScreen": onScreen,
          "renderSurface": [
            "presentedSafely": surfacePresentedSafely, "orderedOut": surfaceOrderedOut,
            "framesCaptured": renderFramesCaptured,
          ],
          "trustedTextDiagnostics": trustedTextDiagnostics,
          "partial": false, "progress": progress.json,
        ],
        to: outputURL)
      host.events.quit()
    }
    do {
      try host.restore()
      guard let context = host.contexts.values.first else { throw Failure("No hidden window") }
      for scenario in scenarios {
        progress.begin(scenario.label)
        writePartialReport()
        let caseContext = try freshContext(host: host, from: context)
        let row: [String: Any]
        switch scenario {
        case .save(.password):
          row = await password(
            context: caseContext, runtime: runtime, base: base, outputURL: outputURL,
            passwordOnly: passwordOnly)
        case .save(let kind):
          row = await offer(
            kind: kind, decision: .save, context: caseContext, runtime: runtime,
            base: base, outputURL: outputURL)
        case .dismiss(let kind):
          row = await offer(
            kind: kind, decision: .dismiss, context: caseContext, runtime: runtime,
            base: neverBase, outputURL: outputURL)
        case .neverPassword:
          row = await neverPassword(
            context: caseContext, runtime: runtime, base: neverBase,
            outputURL: outputURL)
        }
        progress.record(row)
        writePartialReport()
      }
    } catch {
      progress.record(["name": "setup", "passed": false, "detail": error.localizedDescription])
    }
  }

  private static func markStage(_ stage: String) {
    progress.mark(stage)
    writePartialReport()
  }

  /// A failing report that is replaced by the final one; it survives a killed run.
  private static func writePartialReport() {
    guard let progressURL else { return }
    write(
      [
        "passed": false, "partial": true, "rows": progress.rows, "progress": progress.json,
        "trustedTextDiagnostics": trustedTextDiagnostics,
      ],
      to: progressURL)
  }

  private static func freshContext(
    host: NativeBrowserHost, from source: NativeBrowserContext
  ) throws -> NativeBrowserContext {
    let id = try host.newWindow(from: source.id)
    guard let context = host.contexts[id] else { throw Failure("No fresh hidden window") }
    return context
  }

  private static func password(
    context: NativeBrowserContext, runtime: ARCShaarRuntime, base: URL, outputURL: URL,
    passwordOnly: Bool
  ) async -> [String: Any] {
    let opened = await open(base.appending(path: "password"), context: context)
    hideWindows()
    let renderSurface = opened ? renderSurface(context: context, runtime: runtime) : nil
    let surfacePresentedSafely =
      renderSurface?.isPresentingFramesWithoutInputOrFocus == true
    let renderFrameCaptured: Bool
    if surfacePresentedSafely {
      renderFrameCaptured = await captureFrame(context: context, runtime: runtime)
    } else {
      renderFrameCaptured = false
    }
    let valuesEntered =
      opened
      ? await trustedText(
        [("username", "parity-user"), ("password", "parity-secret")],
        context: context, runtime: runtime)
      : false
    let clicked = valuesEntered ? await trustedClick(context: context, runtime: runtime) : false
    let prompt = clicked ? await waitForPrompt(in: context, kind: .password) : nil
    let screenshot = prompt != nil && capturePrompt(name: "password-save", outputURL: outputURL)
    let offscreen = promptPanelIsVisibleOffscreenAndNonKey()
    let saved = prompt != nil && click(ShaarSavePromptPanel.saveIdentifier)
    let cleared = await waitForCleared(in: context)
    let saveProfileID = context.engine.siteControlTarget?.profileID.uuidString
    if saved && cleared { try? await Task.sleep(for: .seconds(1)) }
    let loginEvidence =
      saved
      ? await filledLogin(context: context, runtime: runtime, base: base)
      : (false, false, false, false)
    let loginProfileID = context.engine.siteControlTarget?.profileID.uuidString
    let surfaceOrderedOut = renderSurface?.orderOutAndRestore() ?? false
    hideWindows()
    let promptPlacementCheckPassed = passwordOnly || offscreen
    let passed =
      opened && valuesEntered && clicked && prompt != nil && promptPlacementCheckPassed
      && saved && cleared
      && loginEvidence.0 && loginEvidence.1 && loginEvidence.2 && loginEvidence.3 && screenshot
      && surfacePresentedSafely
      && renderFrameCaptured && surfaceOrderedOut
    return [
      "name": "password", "passed": passed, "opened": opened,
      "valuesEntered": valuesEntered,
      "clicked": clicked,
      "prompt": prompt != nil, "offscreen": offscreen, "saved": saved, "cleared": cleared,
      "promptPlacementCheckBypassedForFocusedRun": passwordOnly,
      "filledUsername": loginEvidence.0, "filledPassword": loginEvidence.1,
      "loginRenderFrameCaptured": loginEvidence.2,
      "loginUsernameFocused": loginEvidence.3, "screenshot": screenshot,
      "saveProfileID": saveProfileID ?? "", "loginProfileID": loginProfileID ?? "",
      "panelPresentation": panelPresentationEvidence(),
      "renderSurfacePresentedSafely": surfacePresentedSafely,
      "renderFrameCaptured": renderFrameCaptured,
      "renderSurfaceOrderedOut": surfaceOrderedOut,
    ]
  }

  private static func offer(
    kind: SavePromptRequest.Kind, decision: SavePromptRequest.Decision,
    context: NativeBrowserContext,
    runtime: ARCShaarRuntime, base: URL, outputURL: URL
  ) async -> [String: Any] {
    let name = "\(kind.rawValue)-\(decision.rawValue)"
    let path = "/\(kind.rawValue)"
    let opened = await open(base.appending(path: path), context: context)
    hideWindows()
    let renderSurface = opened ? renderSurface(context: context, runtime: runtime) : nil
    let surfacePresentedSafely =
      renderSurface?.isPresentingFramesWithoutInputOrFocus == true
    let renderFrameCaptured: Bool
    if surfacePresentedSafely {
      renderFrameCaptured = await captureFrame(context: context, runtime: runtime)
    } else {
      renderFrameCaptured = false
    }
    let fields: [(String, String)]
    switch kind {
    case .password:
      let prefix = decision == .save ? "parity" : "dismiss"
      fields = [("username", "\(prefix)-user"), ("password", "\(prefix)-secret")]
    case .card:
      fields = [
        ("card-name", "Probe \(decision.rawValue)"),
        ("card-number", "4111111111111111"), ("card-exp-month", "12"),
        ("card-exp-year", Self.cardExpiryYear(relativeTo: .now)),
      ]
    case .address:
      fields = [
        ("address-name", "Probe \(decision.rawValue)"),
        ("address-street", "1 \(decision.rawValue) Loopback Road"),
        ("address-city", "Mountain View"), ("address-region", "CA"),
        ("address-postal", "94043"), ("address-country", "United States"),
        ("address-email", "parity@example.com"),
      ]
    }
    let valuesEntered =
      opened
      ? await trustedText(fields, context: context, runtime: runtime) : false
    let clicked =
      valuesEntered
      ? await trustedClick(context: context, runtime: runtime) : false
    let prompt = clicked ? await waitForPrompt(in: context, kind: kind) : nil
    let screenshot = prompt?.kind == kind && capturePrompt(name: name, outputURL: outputURL)
    let offscreen = promptPanelIsVisibleOffscreenAndNonKey()
    let neverButton = SavePromptButtons.find(
      promptPanel()?.contentView, identifier: ShaarSavePromptPanel.neverIdentifier)
    let neverAvailabilityMatchesKind = kind == .password ? neverButton != nil : neverButton == nil
    let identifier: String
    switch decision {
    case .save: identifier = ShaarSavePromptPanel.saveIdentifier
    case .dismiss: identifier = ShaarSavePromptPanel.dismissIdentifier
    case .never: identifier = ShaarSavePromptPanel.neverIdentifier
    }
    let actionSent = prompt != nil && click(identifier)
    let cleared = await waitForCleared(in: context)
    let surfaceOrderedOut = renderSurface?.orderOutAndRestore() ?? false
    hideWindows()
    let passed =
      opened && valuesEntered && clicked && prompt?.kind == kind && offscreen && actionSent
      && cleared
      && screenshot && neverAvailabilityMatchesKind && surfacePresentedSafely && renderFrameCaptured
      && surfaceOrderedOut
    return [
      "name": name, "passed": passed, "opened": opened,
      "valuesEntered": valuesEntered,
      "clicked": clicked,
      "prompt": prompt?.kind.rawValue ?? "", "offscreen": offscreen,
      "decision": decision.rawValue, "decisionSent": actionSent,
      "saved": actionSent && decision == .save,
      "neverAvailabilityMatchesKind": neverAvailabilityMatchesKind,
      "cleared": cleared, "screenshot": screenshot,
      "panelPresentation": panelPresentationEvidence(),
      "renderSurfacePresentedSafely": surfacePresentedSafely,
      "renderFrameCaptured": renderFrameCaptured,
      "renderSurfaceOrderedOut": surfaceOrderedOut,
    ]
  }

  private static func neverPassword(
    context: NativeBrowserContext, runtime: ARCShaarRuntime, base: URL, outputURL: URL
  ) async -> [String: Any] {
    let page = base.appending(path: "password")
    let opened = await open(page, context: context)
    hideWindows()
    let firstSurface = opened ? renderSurface(context: context, runtime: runtime) : nil
    let firstSurfacePresentedSafely =
      firstSurface?.isPresentingFramesWithoutInputOrFocus == true
    let firstFrameCaptured: Bool
    if firstSurfacePresentedSafely {
      firstFrameCaptured = await captureFrame(context: context, runtime: runtime)
    } else {
      firstFrameCaptured = false
    }
    let valuesEntered =
      opened
      ? await trustedText(
        [("username", "never-user"), ("password", "never-secret")],
        context: context, runtime: runtime)
      : false
    let clicked = valuesEntered ? await trustedClick(context: context, runtime: runtime) : false
    let prompt = clicked ? await waitForPrompt(in: context, kind: .password) : nil
    let visibleOffscreen = prompt != nil && promptPanelIsVisibleOffscreenAndNonKey()
    let screenshot = prompt != nil && capturePrompt(name: "password-never", outputURL: outputURL)
    let neverButtonAvailable =
      SavePromptButtons.find(
        promptPanel()?.contentView, identifier: ShaarSavePromptPanel.neverIdentifier) != nil
    let neverClicked = prompt != nil && click(ShaarSavePromptPanel.neverIdentifier)
    let cleared = await waitForCleared(in: context)
    let firstSurfaceOrderedOut = firstSurface?.orderOutAndRestore() ?? false
    hideWindows()
    let reopened = await open(page, context: context)
    hideWindows()
    let secondSurface = reopened ? renderSurface(context: context, runtime: runtime) : nil
    let secondSurfacePresentedSafely =
      secondSurface?.isPresentingFramesWithoutInputOrFocus == true
    let secondFrameCaptured: Bool
    if secondSurfacePresentedSafely {
      secondFrameCaptured = await captureFrame(context: context, runtime: runtime)
    } else {
      secondFrameCaptured = false
    }
    let resubmittedValuesEntered =
      reopened
      ? await trustedText(
        [("username", "never-user"), ("password", "never-secret")],
        context: context, runtime: runtime)
      : false
    let resubmitted =
      resubmittedValuesEntered
      ? await trustedClick(context: context, runtime: runtime) : false
    let suppressed =
      resubmitted
      ? await waitForNoPrompt(in: context, duration: .seconds(2)) : false
    let secondSurfaceOrderedOut = secondSurface?.orderOutAndRestore() ?? false
    hideWindows()
    let surfacePresentedSafely = firstSurfacePresentedSafely && secondSurfacePresentedSafely
    let renderFrameCaptured = firstFrameCaptured && secondFrameCaptured
    let surfaceOrderedOut = firstSurfaceOrderedOut && secondSurfaceOrderedOut
    return [
      "name": "password-never",
      "passed": opened && valuesEntered && clicked
        && visibleOffscreen && neverClicked && cleared && reopened
        && resubmittedValuesEntered && resubmitted && suppressed
        && screenshot && neverButtonAvailable && surfacePresentedSafely
        && renderFrameCaptured && surfaceOrderedOut,
      "opened": opened, "valuesEntered": valuesEntered,
      "clicked": clicked, "prompt": prompt != nil,
      "visibleOffscreen": visibleOffscreen, "never": neverClicked,
      "screenshot": screenshot, "neverButtonAvailable": neverButtonAvailable,
      "cleared": cleared, "reopened": reopened,
      "resubmittedValuesEntered": resubmittedValuesEntered,
      "resubmitted": resubmitted, "suppressed": suppressed,
      "renderSurfacePresentedSafely": surfacePresentedSafely,
      "renderFrameCaptured": renderFrameCaptured,
      "renderSurfaceOrderedOut": surfaceOrderedOut,
    ]
  }

  private static func waitForCleared(in context: NativeBrowserContext) async -> Bool {
    markStage("wait-cleared")
    return await wait {
      context.store.savePrompt == nil && promptPanel()?.isVisible != true
    }
  }

  private static func waitForNoPrompt(
    in context: NativeBrowserContext, duration: Duration
  ) async -> Bool {
    markStage("wait-no-prompt")
    let iterations = max(1, Int(duration.components.seconds * 10))
    for _ in 0..<iterations {
      if context.store.savePrompt != nil || promptPanel()?.isVisible == true {
        if promptPanel()?.isVisible == true { _ = click(ShaarSavePromptPanel.dismissIdentifier) }
        return false
      }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return context.store.savePrompt == nil && promptPanel()?.isVisible != true
  }

  private static func captureFrame(
    context: NativeBrowserContext, runtime: ARCShaarRuntime
  ) async -> Bool {
    guard let tab = context.engine.siteControlTarget?.tabID else { return false }
    markStage("capture-frame")
    for attempt in 0..<4 {
      let captured = await withCheckedContinuation { continuation in
        runtime.captureProbeTabID(tab.uuidString) {
          continuation.resume(returning: $0?.isEmpty == false)
        }
      }
      if captured { return true }
      if attempt < 3 { try? await Task.sleep(for: .milliseconds(75)) }
    }
    return false
  }

  private static func renderSurface(
    context: NativeBrowserContext, runtime: ARCShaarRuntime
  ) -> ShaarSavePromptRenderSurface? {
    guard let tab = context.engine.siteControlTarget?.tabID else { return nil }
    return ShaarSavePromptRenderSurface(window: context.window) {
      runtime.focusTabID(tab.uuidString)
    }
  }

  private static func open(_ url: URL, context: NativeBrowserContext) async -> Bool {
    markStage("open \(url.path)")
    context.store.perform(.open(url))
    return await wait {
      context.engine.siteControlTarget?.url.path == url.path
        && context.engine.siteControlTarget.flatMap { context.engine.pages[$0.tabID] }?.loading
          == false
    }
  }

  private static func trustedClick(
    context: NativeBrowserContext, runtime: ARCShaarRuntime
  ) async -> Bool {
    guard let tab = context.engine.siteControlTarget?.tabID else { return false }
    return await trustedClick(inTabID: tab.uuidString, elementID: "plain", runtime: runtime)
  }

  private static func trustedClick(
    inTabID tabID: String, elementID: String, runtime: ARCShaarRuntime
  ) async -> Bool {
    markStage("trusted-click \(elementID)")
    return await withCheckedContinuation { continuation in
      runtime.submitTrustedProbeClick(inTabID: tabID, elementID: elementID) {
        continuation.resume(returning: $0)
      }
    }
  }

  private static func trustedText(
    _ fields: [(String, String)], context: NativeBrowserContext, runtime: ARCShaarRuntime
  ) async -> Bool {
    guard let tab = context.engine.siteControlTarget?.tabID else { return false }
    for (elementID, text) in fields {
      markStage("trusted-text \(elementID)")
      let accepted = await withCheckedContinuation { continuation in
        runtime.submitTrustedProbeText(
          inTabID: tab.uuidString, elementID: elementID, text: text
        ) { continuation.resume(returning: $0) }
      }
      if !accepted { return false }
    }
    let expected = Dictionary(uniqueKeysWithValues: fields)
    guard let data = try? JSONSerialization.data(withJSONObject: expected),
      let json = String(data: data, encoding: .utf8)
    else { return false }
    let script = """
      (() => {
        const expected = \(json);
        const fields = Object.entries(expected).map(([id, value]) => {
          const field = document.getElementById(id);
          return {
            id,
            present: field instanceof HTMLInputElement,
            valueMatches: field?.value === value,
            valueLength: field instanceof HTMLInputElement ? field.value.length : null,
            focused: document.activeElement === field,
          };
        });
        const active = document.activeElement;
        return {
          valuesEntered: fields.every(field => field.valueMatches),
          fields,
          activeElementIsInput: active instanceof HTMLInputElement,
          activeInputType: active instanceof HTMLInputElement ? active.type : null,
        };
      })()
      """
    markStage("verify-text")
    var lastVerification: [String: Any]?
    for _ in 0..<20 {
      let verification = await evaluate(context.engine.runtime, tab: tab, script: script)
      lastVerification = verification
      if verification?["valuesEntered"] as? Bool == true {
        trustedTextDiagnostics.append(verification ?? [:])
        return true
      }
      try? await Task.sleep(for: .milliseconds(50))
    }
    trustedTextDiagnostics.append(lastVerification ?? ["evaluationReturned": false])
    return false
  }

  private static func waitForPrompt(
    in context: NativeBrowserContext, kind: SavePromptRequest.Kind
  ) async -> SavePromptRequest? {
    markStage("wait-prompt \(kind.rawValue)")
    let appeared = await wait {
      context.store.savePrompt?.kind == kind && promptPanel()?.isVisible == true
    }
    if appeared { _ = movePromptPanelOffscreen() }
    return appeared ? context.store.savePrompt : nil
  }

  static func offscreenPanelFrame(
    _ frame: NSRect, visibleScreenFrames: [NSRect]
  ) -> NSRect {
    var result = frame
    let leftmostScreen = visibleScreenFrames.map(\.minX).min() ?? 0
    result.origin.x = leftmostScreen - frame.width - 1
    return result
  }

  private static func movePromptPanelOffscreen() -> Bool {
    guard let panel = promptPanel(), panel.isVisible else { return false }
    let screenFrames = NSScreen.screens.map(\.frame)
    panel.setFrame(
      offscreenPanelFrame(panel.frame, visibleScreenFrames: screenFrames), display: false)
    return !screenFrames.contains { $0.intersects(panel.frame) }
  }

  private static func filledLogin(
    context: NativeBrowserContext, runtime: ARCShaarRuntime, base: URL
  ) async -> (Bool, Bool, Bool, Bool) {
    let login = base.appending(path: "login")
    guard await open(login, context: context),
      let tab = context.engine.siteControlTarget?.tabID
    else { return (false, false, false, false) }
    runtime.focusTabID(tab.uuidString)
    let loginFrameCaptured = await captureFrame(context: context, runtime: runtime)
    let loginUsernameFocused = await trustedClick(
      inTabID: tab.uuidString, elementID: "username", runtime: runtime)
    markStage("wait-login-fill")
    var username = false
    var password = false
    for _ in 0..<50 {
      let fields = await evaluate(
        context.engine.runtime, tab: tab,
        script:
          "({username:document.getElementById('username')?.value||'',password:document.getElementById('password')?.value||''})"
      )
      username = fields?["username"] as? String == "parity-user"
      password = fields?["password"] as? String == "parity-secret"
      if username && password { break }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return (username, password, loginFrameCaptured, loginUsernameFocused)
  }

  private static func click(_ identifier: String) -> Bool {
    guard let button = SavePromptButtons.find(promptPanel()?.contentView, identifier: identifier),
      button.isEnabled
    else { return false }
    button.performClick(nil)
    return true
  }

  private static func promptPanel() -> ShaarSavePromptPanel? {
    NSApp.windows.compactMap { $0 as? ShaarSavePromptPanel }.first
  }

  private static func capturePrompt(name: String, outputURL: URL) -> Bool {
    guard let view = promptPanel()?.contentView, view.bounds.width > 0, view.bounds.height > 0,
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2),
        pixelsHigh: Int(view.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
        bitsPerPixel: 0)
    else { return false }
    view.cacheDisplay(in: view.bounds, to: bitmap)
    guard let png = bitmap.representation(using: .png, properties: [:]) else { return false }
    do {
      try png.write(
        to: outputURL.deletingLastPathComponent().appending(path: "save-prompt-\(name).png"),
        options: .atomic)
      return true
    } catch { return false }
  }

  private static func promptPanelIsVisibleOffscreenAndNonKey() -> Bool {
    guard let panel = promptPanel(), panel.isVisible, !panel.isKeyWindow else { return false }
    return !NSScreen.screens.contains { $0.frame.intersects(panel.frame) }
  }

  private static func panelPresentationEvidence() -> [String: Any] {
    guard let panel = promptPanel() else { return ["exists": false] }
    let intersectsScreen = NSScreen.screens.contains { $0.frame.intersects(panel.frame) }
    return [
      "exists": true, "visible": panel.isVisible, "key": panel.isKeyWindow,
      "intersectsScreen": intersectsScreen,
      "originX": panel.frame.origin.x, "originY": panel.frame.origin.y,
    ]
  }

  private static func windowsOnScreen() -> Bool {
    NSApp.windows.contains { window in
      window.isVisible && NSScreen.screens.contains { $0.frame.intersects(window.frame) }
    }
  }

  private static func hideWindows() {
    for window in NSApp.windows where window.isVisible {
      window.orderOut(nil)
    }
  }

  private static func evaluate(
    _ runtime: ARCChromiumRuntime, tab: UUID, script: String
  ) async -> [String: Any]? {
    let json: String? = await withCheckedContinuation { continuation in
      runtime.evaluate(inTabID: tab.uuidString, script: script) {
        continuation.resume(returning: $0)
      }
    }
    guard let data = json?.data(using: .utf8) else { return nil }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  }

  private static func wait(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<200 {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return condition()
  }

  private static func write(_ value: [String: Any], to url: URL) {
    guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted])
    else { return }
    try? data.write(to: url, options: .atomic)
  }

  private struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
  }
}
