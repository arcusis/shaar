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
  /// Browser windows decline password offers, so the probe checks that one is declined.
  case declinedPassword
  /// Address offers that end without a user choice add no decline strike, while "Not now" still
  /// does (#3907). Runs after `save(.address)`, which clears the site's strikes, and only with an
  /// engine that accepts the ignore decision (ABI minor 22).
  case addressStrikes

  static let all: [ShaarSavePromptProbeScenario] = [
    .declinedPassword,
    .dismiss(.card), .save(.card),
    .dismiss(.address), .save(.address),
    .addressStrikes,
  ]

  static func selected(
    passwordOnly: Bool, ignoredOffersSupported: Bool = true
  ) -> [ShaarSavePromptProbeScenario] {
    if passwordOnly { return [.declinedPassword] }
    return ignoredOffersSupported ? all : all.filter { $0 != .addressStrikes }
  }

  var label: String {
    switch self {
    case .save(let kind): return "save:\(kind.rawValue)"
    case .dismiss(let kind): return "dismiss:\(kind.rawValue)"
    case .declinedPassword: return "declined:password"
    case .addressStrikes: return "strikes:address"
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

/// The address-strike rounds: offers 1-3 arrive while "Offer to save cards and addresses" is off,
/// so the window ends them without a user choice. Offer 4 must still appear. "Not now" on offers
/// 4-6 records Chromium's three decline strikes, so offer 7 must not appear.
enum ShaarSavePromptStrikeRounds {
  static let ignored = 1...3
  static let declined = 4...6
  static let blocked = 7

  static func addressFields(round: Int) -> [(String, String)] {
    [
      ("address-name", "Probe strike \(round)"),
      ("address-street", "\(round)0 Strike Loopback Road"),
      ("address-city", "Mountain View"), ("address-region", "CA"),
      ("address-postal", "94043"), ("address-country", "United States"),
      ("address-email", "strike-\(round)@example.com"),
    ]
  }
}

/// A fixture form filled and submitted through trusted input in a hidden, inputless window.
struct ShaarSavePromptSubmission {
  var opened = false
  var valuesEntered = false
  var clicked = false
  var surfacePresentedSafely = false
  var renderFrameCaptured = false
  var surfaceOrderedOut = false

  var submitted: Bool {
    opened && valuesEntered && clicked && surfacePresentedSafely && renderFrameCaptured
  }

  var json: [String: Any] {
    [
      "opened": opened, "valuesEntered": valuesEntered, "clicked": clicked,
      "renderSurfacePresentedSafely": surfacePresentedSafely,
      "renderFrameCaptured": renderFrameCaptured,
      "renderSurfaceOrderedOut": surfaceOrderedOut,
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
    let scenarios = ShaarSavePromptProbeScenario.selected(
      passwordOnly: passwordOnly, ignoredOffersSupported: runtime.ignoredSaveOffersSupported)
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
          "ignoredSaveOffersSupported": runtime.ignoredSaveOffersSupported,
          "addressStrikesRan": scenarios.contains(.addressStrikes),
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
        case .declinedPassword:
          row = await declinedPassword(context: caseContext, runtime: runtime, base: base)
        case .save(let kind):
          row = await offer(
            kind: kind, decision: .save, context: caseContext, runtime: runtime,
            base: base, outputURL: outputURL)
        case .dismiss(let kind):
          row = await offer(
            kind: kind, decision: .dismiss, context: caseContext, runtime: runtime,
            base: neverBase, outputURL: outputURL)
        case .addressStrikes:
          row = await addressStrikes(context: caseContext, runtime: runtime, base: neverBase)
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

  /// Since 0.3.0 browser windows leave passwords to password managers. The engine still raises
  /// the offer, and the window declines it without showing a panel or saving the password.
  private static func declinedPassword(
    context: NativeBrowserContext, runtime: ARCShaarRuntime, base: URL
  ) async -> [String: Any] {
    let declinedBefore = context.engine.declinedSavePromptCount
    var submission = ShaarSavePromptSubmission()
    let surface = await submit(
      base.appending(path: "password"),
      fields: [("username", "parity-user"), ("password", "parity-secret")],
      context: context, runtime: runtime, into: &submission)
    let declined =
      submission.submitted
      ? await waitForDeclined(.password, after: declinedBefore, in: context) : false
    let noPanel = declined ? await waitForNoPrompt(in: context, duration: .seconds(2)) : false
    submission.surfaceOrderedOut = surface?.orderOutAndRestore() ?? false
    hideWindows()
    return [
      "name": "password-declined",
      "passed": submission.submitted && declined && noPanel && submission.surfaceOrderedOut,
      "declined": declined, "noPanel": noPanel,
      "panelPresentation": panelPresentationEvidence(),
    ].merging(submission.json) { current, _ in current }
  }

  /// Offers ended without a choice must leave the site's address offers in place (#3907), and
  /// three "Not now" answers must still block the next one as Chromium does.
  private static func addressStrikes(
    context: NativeBrowserContext, runtime: ARCShaarRuntime, base: URL
  ) async -> [String: Any] {
    let defaults = UserDefaults.standard
    let key = SavePromptPreferences.cardsAndAddressesKey
    defer { defaults.removeObject(forKey: key) }
    var rounds: [[String: Any]] = []
    defaults.set(false, forKey: key)
    for round in ShaarSavePromptStrikeRounds.ignored {
      rounds.append(
        await ignoredAddressRound(round, context: context, runtime: runtime, base: base))
    }
    defaults.set(true, forKey: key)
    for round in ShaarSavePromptStrikeRounds.declined {
      rounds.append(
        await declinedAddressRound(round, context: context, runtime: runtime, base: base))
    }
    rounds.append(
      await blockedAddressRound(
        ShaarSavePromptStrikeRounds.blocked, context: context, runtime: runtime, base: base))
    hideWindows()
    return [
      "name": "address-strikes",
      "passed": rounds.allSatisfy { $0["passed"] as? Bool == true },
      "rounds": rounds,
      "renderSurfacePresentedSafely": rounds.allSatisfy {
        $0["renderSurfacePresentedSafely"] as? Bool == true
      },
      "renderFrameCaptured": rounds.allSatisfy { $0["renderFrameCaptured"] as? Bool == true },
      "renderSurfaceOrderedOut": rounds.allSatisfy {
        $0["renderSurfaceOrderedOut"] as? Bool == true
      },
    ]
  }

  /// The setting is off, so the window ends the offer without showing it.
  private static func ignoredAddressRound(
    _ round: Int, context: NativeBrowserContext, runtime: ARCShaarRuntime, base: URL
  ) async -> [String: Any] {
    let declinedBefore = context.engine.declinedSavePromptCount
    var submission = ShaarSavePromptSubmission()
    let surface = await submit(
      base.appending(path: "address"),
      fields: ShaarSavePromptStrikeRounds.addressFields(round: round),
      context: context, runtime: runtime, into: &submission)
    let ignored =
      submission.submitted
      ? await waitForDeclined(.address, after: declinedBefore, in: context) : false
    let noPanel = ignored ? await waitForNoPrompt(in: context, duration: .seconds(1)) : false
    submission.surfaceOrderedOut = surface?.orderOutAndRestore() ?? false
    hideWindows()
    return [
      "round": round, "expected": "ignored", "ignored": ignored, "noPanel": noPanel,
      "passed": submission.submitted && ignored && noPanel && submission.surfaceOrderedOut,
    ].merging(submission.json) { current, _ in current }
  }

  /// The offer appears even after the ignored rounds, and "Not now" declines it.
  private static func declinedAddressRound(
    _ round: Int, context: NativeBrowserContext, runtime: ARCShaarRuntime, base: URL
  ) async -> [String: Any] {
    var submission = ShaarSavePromptSubmission()
    let surface = await submit(
      base.appending(path: "address"),
      fields: ShaarSavePromptStrikeRounds.addressFields(round: round),
      context: context, runtime: runtime, into: &submission)
    let prompt = submission.submitted ? await waitForPrompt(in: context, kind: .address) : nil
    let actionSent = prompt != nil && click(ShaarSavePromptPanel.dismissIdentifier)
    let cleared = actionSent ? await waitForCleared(in: context) : false
    submission.surfaceOrderedOut = surface?.orderOutAndRestore() ?? false
    hideWindows()
    return [
      "round": round, "expected": "offered", "prompt": prompt?.kind.rawValue ?? "",
      "decision": SavePromptRequest.Decision.dismiss.rawValue, "decisionSent": actionSent,
      "cleared": cleared,
      "passed": submission.submitted && prompt?.kind == .address && actionSent && cleared
        && submission.surfaceOrderedOut,
    ].merging(submission.json) { current, _ in current }
  }

  /// Three declines block new address offers on the site, so this one never arrives.
  private static func blockedAddressRound(
    _ round: Int, context: NativeBrowserContext, runtime: ARCShaarRuntime, base: URL
  ) async -> [String: Any] {
    var submission = ShaarSavePromptSubmission()
    let surface = await submit(
      base.appending(path: "address"),
      fields: ShaarSavePromptStrikeRounds.addressFields(round: round),
      context: context, runtime: runtime, into: &submission)
    let noPrompt =
      submission.submitted ? await waitForNoPrompt(in: context, duration: .seconds(5)) : false
    submission.surfaceOrderedOut = surface?.orderOutAndRestore() ?? false
    hideWindows()
    return [
      "round": round, "expected": "blocked", "noPrompt": noPrompt,
      "passed": submission.submitted && noPrompt && submission.surfaceOrderedOut,
    ].merging(submission.json) { current, _ in current }
  }

  /// Opens a fixture page, fills its fields and clicks submit through trusted input. The caller
  /// orders the returned render surface out once the offer is answered.
  private static func submit(
    _ url: URL, fields: [(String, String)], context: NativeBrowserContext,
    runtime: ARCShaarRuntime, into submission: inout ShaarSavePromptSubmission
  ) async -> ShaarSavePromptRenderSurface? {
    submission.opened = await open(url, context: context)
    hideWindows()
    guard submission.opened else { return nil }
    let surface = renderSurface(context: context, runtime: runtime)
    submission.surfacePresentedSafely = surface?.isPresentingFramesWithoutInputOrFocus == true
    if submission.surfacePresentedSafely {
      submission.renderFrameCaptured = await captureFrame(context: context, runtime: runtime)
    }
    submission.valuesEntered = await trustedText(fields, context: context, runtime: runtime)
    if submission.valuesEntered {
      submission.clicked = await trustedClick(context: context, runtime: runtime)
    }
    return surface
  }

  private static func offer(
    kind: SavePromptRequest.Kind, decision: SavePromptRequest.Decision,
    context: NativeBrowserContext,
    runtime: ARCShaarRuntime, base: URL, outputURL: URL
  ) async -> [String: Any] {
    let name = "\(kind.rawValue)-\(decision.rawValue)"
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
    var submission = ShaarSavePromptSubmission()
    let surface = await submit(
      base.appending(path: kind.rawValue), fields: fields, context: context, runtime: runtime,
      into: &submission)
    let prompt = submission.submitted ? await waitForPrompt(in: context, kind: kind) : nil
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
    // The panel has no ignore button; an offer is ignored by leaving it unanswered.
    case .ignore: identifier = ""
    }
    let actionSent = prompt != nil && click(identifier)
    let cleared = await waitForCleared(in: context)
    submission.surfaceOrderedOut = surface?.orderOutAndRestore() ?? false
    hideWindows()
    let passed =
      submission.submitted && prompt?.kind == kind && offscreen && actionSent && cleared
      && screenshot && neverAvailabilityMatchesKind && submission.surfaceOrderedOut
    return [
      "name": name, "passed": passed,
      "prompt": prompt?.kind.rawValue ?? "", "offscreen": offscreen,
      "decision": decision.rawValue, "decisionSent": actionSent,
      "saved": actionSent && decision == .save,
      "neverAvailabilityMatchesKind": neverAvailabilityMatchesKind,
      "cleared": cleared, "screenshot": screenshot,
      "panelPresentation": panelPresentationEvidence(),
    ].merging(submission.json) { current, _ in current }
  }

  private static func waitForCleared(in context: NativeBrowserContext) async -> Bool {
    markStage("wait-cleared")
    return await wait {
      context.store.savePrompt == nil && promptPanel()?.isVisible != true
    }
  }

  /// The window declined an offer of `kind` without showing it, after `count` earlier declines.
  private static func waitForDeclined(
    _ kind: SavePromptRequest.Kind, after count: Int, in context: NativeBrowserContext
  ) async -> Bool {
    markStage("wait-declined \(kind.rawValue)")
    return await wait {
      context.engine.declinedSavePromptCount > count
        && context.engine.declinedSavePromptKind == kind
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
