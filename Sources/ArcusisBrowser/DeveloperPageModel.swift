// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import Observation
import os

@MainActor @Observable
final class DeveloperPageModel {
  private(set) var target: SiteControlTarget
  #if !SHAAR_APPSTORE
    let agentBridge: AgentBridgeModel
  #endif
  let vitals: VitalsHUDModel
  private(set) var simulation: DeveloperSimulation
  var includeSensitiveHeaders = false
  var creatingBugReport = false
  var reportFailure: String?
  var reportURL: URL?
  var performanceEnabled = false
  var performanceSnapshot: PagePerformanceSnapshot?
  private(set) var documentGeneration = 0
  private(set) var applying = false
  private(set) var failure: String?
  @ObservationIgnored weak var engine: BrowserEngine?
  @ObservationIgnored private var revision = 0
  @ObservationIgnored private(set) var closed = false
  private(set) var overridesMayBeActive = false
  var hasActiveSimulation: Bool { simulation.isActive || overridesMayBeActive }
  @ObservationIgnored private var sessionRetained = false
  @ObservationIgnored private var languageOverrideAgent: String?
  @ObservationIgnored private var builtInToolsOpen = false
  @ObservationIgnored private var transitionChecks = 0
  @ObservationIgnored private var mediaRepairs = 0
  private let mediaCheckInterval: Duration
  @ObservationIgnored private var mediaMonitor: Task<Void, Never>?
  @ObservationIgnored private var drainTask: Task<Void, Never>?
  @ObservationIgnored var bugReportArchiveWriter: ([String: Data], URL) async throws -> URL = {
    files, directory in
    try await BugReportArchive.save(files: files, directory: directory)
  }

  init(
    target: SiteControlTarget, engine: BrowserEngine?,
    mediaCheckInterval: Duration = .milliseconds(500)
  ) {
    self.target = target
    self.engine = engine
    self.mediaCheckInterval = mediaCheckInterval
    // Pin the session to the original tab. Developer commands verify ownership on both
    // sides of the reply, including cleanup after this model closes.
    vitals = VitalsHUDModel {
      [weak runtime = engine?.runtime, window = engine?.windowID] method, params in
      guard let runtime, let window else { throw InspectorFailure.targetUnavailable }
      return try await runtime.developerCall(
        method, params: params, tabID: target.tabID.uuidString,
        profileID: target.profileID.uuidString, windowID: window)
    }
    #if !SHAAR_APPSTORE
      agentBridge = AgentBridgeModel(target: target) {
        [weak engine] operation, target, completion in
        guard let engine, !engine.isClosed else {
          completion(nil, AgentBridgeFailure.invalidReply)
          return
        }
        engine.runtime.agentBridgeRequest(
          UInt(operation.rawValue), forTabID: target.tabID.uuidString,
          profileID: target.profileID.uuidString, windowID: engine.windowID,
          completion: completion)
      }
    #endif
    simulation =
      target.origin.map {
        engine?.store?.preferences.developerSimulation(on: $0, for: target.profileID)
          ?? DeveloperSimulation()
      } ?? DeveloperSimulation()
  }

  func update(target: SiteControlTarget, committed: Bool = false) {
    guard !closed else { return }
    if target.origin == nil || target.tabID != self.target.tabID
      || target.profileID != self.target.profileID
    {
      vitals.stop()
    } else if committed {
      vitals.documentChanged()
    }
    let changed = self.target.origin != target.origin || self.target.profileID != target.profileID
    let toolsOpen = engine?.runtime.devToolsView(forTabID: target.tabID.uuidString) != nil
    let toolsChanged = observeDock(open: toolsOpen)
    if self.target != target { self.target = target }
    #if !SHAAR_APPSTORE
      agentBridge.update(target: target, committed: committed)
    #endif
    if changed {
      simulation =
        target.origin.map {
          engine?.store?.preferences.developerSimulation(on: $0, for: target.profileID)
            ?? DeveloperSimulation()
        } ?? DeveloperSimulation()
    }
    if committed {
      documentGeneration += 1
      performanceSnapshot = nil
      endSession()
    }
    if changed || committed {
      transitionChecks = 0
      mediaRepairs = 0
    }
    if changed || committed || toolsChanged { schedule() }
  }

  func set(_ value: DeveloperSimulation) {
    guard !closed, target.origin != nil || value == DeveloperSimulation() else { return }
    if value != simulation { mediaRepairs = 0 }
    simulation = value
    if let origin = target.origin {
      engine?.store?.preferences.setDeveloperSimulation(value, on: origin, for: target.profileID)
    }
    schedule()
  }

  func schedule() {
    guard !closed else { return }
    revision += 1
    monitorInspectorMedia()
    guard !applying else { return }
    guard simulation.isActive || overridesMayBeActive || performanceEnabled else {
      if sessionRetained { endSession() }
      if failure != nil { failure = nil }
      return
    }
    applying = true
    drainTask = Task { [weak self] in
      guard let self else { return }
      await self.drain()
      self.drainTask = nil
    }
  }

  private func observeDock(open: Bool) -> Bool {
    guard open != builtInToolsOpen else { return false }
    builtInToolsOpen = open
    mediaRepairs = 0
    // The frontend can reset overrides after the first successful close response.
    transitionChecks = open ? 0 : 4
    return true
  }

  private var needsMediaChecks: Bool {
    simulation.colorScheme != .system || simulation.reducedMotion || simulation.language != .system
  }

  /// showDevTools accepts the request before the native dock is attached. Unlike the
  /// toggle path it has no completion callback, so allow a bounded window for attachment.
  func developerToolsOpening() {
    guard !closed, needsMediaChecks, !builtInToolsOpen else { return }
    transitionChecks = 4
    monitorInspectorMedia()
  }

  private func monitorInspectorMedia() {
    let open = engine?.runtime.devToolsView(forTabID: target.tabID.uuidString) != nil
    _ = observeDock(open: open)
    guard needsMediaChecks, open || (transitionChecks > 0 && mediaRepairs < 2) else {
      mediaMonitor?.cancel()
      mediaMonitor = nil
      transitionChecks = 0
      return
    }
    guard mediaMonitor == nil else { return }
    mediaMonitor = Task { [weak self, mediaCheckInterval] in
      while !Task.isCancelled {
        do {
          try await Task.sleep(for: mediaCheckInterval, tolerance: mediaCheckInterval / 10)
        } catch { return }
        await WindowPresence.waitUntilVisible()
        guard let self, !Task.isCancelled, self.engine?.isClosed == false else { return }
        await self.checkInspectorMedia()
      }
    }
  }

  func checkInspectorMedia() async {
    guard !closed, needsMediaChecks, let engine, !engine.isClosed else { return }
    let open = engine.runtime.devToolsView(forTabID: target.tabID.uuidString) != nil
    if observeDock(open: open) && !open {
      schedule()
      return
    }
    defer {
      if !builtInToolsOpen && (transitionChecks == 0 || mediaRepairs >= 2) {
        mediaMonitor?.cancel()
        mediaMonitor = nil
      }
    }
    // A page can report a persistent mismatch. Limit repairs even while the dock stays open.
    guard !applying, mediaRepairs < 2 else { return }
    if !open {
      guard transitionChecks > 0 else { return }
      transitionChecks -= 1
    }
    let current = revision
    let expression = """
      (\(simulation.colorScheme == .system) || matchMedia('(prefers-color-scheme: \(simulation.colorScheme.rawValue))').matches) &&
      (!\(simulation.reducedMotion) || matchMedia('(prefers-reduced-motion: reduce)').matches) &&
      (\(simulation.locale.isEmpty) || navigator.language === '\(simulation.locale)')
      """
    // A navigation or a settings change can supersede this sample while CDP replies.
    guard let matches = try? await evaluate(expression) as? Bool, !matches,
      !Task.isCancelled, current == revision, !closed, !engine.isClosed
    else { return }
    mediaRepairs += 1
    schedule()
  }

  private func drain() async {
    defer {
      applying = false
      if closed { endSession() }
    }
    var completed = -1
    while completed != revision && !closed {
      let current = revision
      let desired = simulation
      let destination = target
      var lastMethod = ""
      do {
        if performanceEnabled { try retainDeveloperSession() }
        if desired.isActive || overridesMayBeActive {
          guard let engine,
            engine.runtime.beginDeveloperSession(
              forTabID: destination.tabID.uuidString, profileID: destination.profileID.uuidString,
              windowID: engine.windowID)
          else {
            throw DeveloperModeFailure(
              InspectorToolsL10n.string("The developer session could not start."))
          }
          sessionRetained = true
          var agent = languageOverrideAgent
          if desired.language != .system, agent == nil {
            guard let currentAgent = try await evaluate("navigator.userAgent") as? String,
              !currentAgent.isEmpty
            else {
              throw DeveloperModeFailure(
                InspectorToolsL10n.string("The page's user agent is unavailable."))
            }
            agent = currentAgent
          }
          overridesMayBeActive = true
          for (method, params) in desired.commands(
            userAgent: agent, clearingLanguage: languageOverrideAgent != nil)
          {
            guard current == revision else { break }
            lastMethod = method
            // Keep the UA even if a navigation supersedes the reply. Clearing must not
            // depend on JavaScript being available in the next document.
            if method == "Emulation.setUserAgentOverride" { languageOverrideAgent = agent }
            _ = try await call(method, params: params)
            if method == "Emulation.setUserAgentOverride", desired.language == .system {
              languageOverrideAgent = nil
            }
          }
          if current == revision {
            overridesMayBeActive = desired.isActive
            if !desired.isActive && !performanceEnabled {
              endSession()
            }
          }
        }
        if !desired.isActive && !overridesMayBeActive && !performanceEnabled {
          endSession()
        }
        if current == revision && destination == target { failure = nil }
      } catch {
        if current == revision {
          failure = Self.failureMessage(for: error)
          Self.logFailure(error, method: lastMethod)
        }
      }
      completed = current
    }
  }

  static func failureMessage(for error: Error) -> String {
    if let message = (error as? DeveloperModeFailure)?.errorDescription { return message }
    return InspectorToolsL10n.string("Could not apply developer settings. Try again.")
  }

  private static let log = Logger(subsystem: "com.arcusis.browser", category: "DeveloperSimulation")

  /// Backend detail is diagnostic only; the panel shows the localized message.
  private static func logFailure(_ error: Error, method: String) {
    log.error(
      "Developer simulation failed in \(method, privacy: .public): \(String(describing: error), privacy: .private)"
    )
  }

  func nukeServiceWorkerAndHardReload() async throws {
    let destination = target
    guard let engine, engine.siteControlTarget == destination, let origin = destination.origin,
      BrowserEngine.pageStorageWasCleared(
        try await evaluate(BrowserEngine.pageStorageScript(origin: origin, cachesOnly: true)))
    else {
      throw DeveloperModeFailure(ShellL10n.string("Site data was not fully cleared."))
    }
    try await engine.perform(.hardReload, for: destination)
  }

  func endSession() {
    sessionRetained = false
    guard let engine else { return }
    engine.runtime.endDeveloperSession(
      forTabID: target.tabID.uuidString,
      profileID: target.profileID.uuidString, windowID: engine.windowID)
  }

  isolated deinit {
    mediaMonitor?.cancel()
    drainTask?.cancel()
  }

  func close() {
    vitals.stop()
    #if !SHAAR_APPSTORE
      agentBridge.close()
    #endif
    closed = true
    revision += 1
    drainTask?.cancel()
    drainTask = nil
    mediaMonitor?.cancel()
    mediaMonitor = nil
    performanceEnabled = false
    endSession()
  }

  func retainDeveloperSession() throws {
    guard !closed, let engine,
      engine.runtime.beginDeveloperSession(
        forTabID: target.tabID.uuidString,
        profileID: target.profileID.uuidString, windowID: engine.windowID)
    else {
      throw DeveloperModeFailure(
        InspectorToolsL10n.string("The developer session could not start."))
    }
    sessionRetained = true
  }

  func call(_ method: String, params: [String: Any] = [:]) async throws -> [String: Any] {
    guard !closed, let engine, !engine.isClosed,
      engine.store?.session.profileID(forTabID: target.tabID) == target.profileID,
      engine.runtime.windowID(forTabID: target.tabID.uuidString) == engine.windowID
    else {
      throw DeveloperModeFailure(
        InspectorToolsL10n.string("The developer tools target is no longer available."))
    }
    let destination = target
    let generation = documentGeneration
    let result = try await Self.call(
      method, params: params, target: destination, runtime: engine.runtime,
      windowID: engine.windowID)
    guard !closed, destination == target && generation == documentGeneration else {
      throw DeveloperModeFailure(InspectorToolsL10n.string("The page changed. Try again."))
    }
    return result
  }

  /// A one-shot framework probe shares the cancellable transport without owning a page model.
  static func call(
    _ method: String, params: [String: Any], target destination: SiteControlTarget,
    runtime: ARCChromiumRuntime, windowID: String
  ) async throws -> [String: Any] {
    let call = CancellableContinuation<DeveloperCallValue, any Error>()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        call.install(continuation)
        guard !Task.isCancelled else {
          call.resume(throwing: CancellationError())
          return
        }
        runtime.developerCall(
          method, params: params, tabID: destination.tabID.uuidString,
          profileID: destination.profileID.uuidString, windowID: windowID
        ) { result, error in
          if let error {
            call.resume(throwing: error)
          } else if let result {
            call.resume(returning: DeveloperCallValue(result))
          } else {
            call.resume(
              throwing:
                DeveloperModeFailure(
                  InspectorToolsL10n.string("The developer tools returned no result.")))
          }
        }
      }
    } onCancel: {
      call.resume(throwing: CancellationError())
    }
    .value
  }

  func evaluate(_ expression: String) async throws -> Any? {
    let result = try await call(
      "Runtime.evaluate",
      params: [
        "expression": expression, "returnByValue": true, "awaitPromise": true,
      ])
    if let exception = result["exceptionDetails"] as? [String: Any] {
      let detail =
        (exception["exception"] as? [String: Any])?["description"] as? String
        ?? exception["text"] as? String ?? InspectorToolsL10n.string("Unknown script error")
      throw DeveloperModeFailure(
        InspectorToolsL10n.format(
          "The page script could not complete: %@",
          arguments: [.string(String(detail.prefix(240)))]))
    }
    return (result["result"] as? [String: Any])?["value"]
  }
}

struct DeveloperModeFailure: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

private struct DeveloperCallValue: @unchecked Sendable {
  let value: [String: Any]

  init(_ value: [String: Any]) { self.value = value }
}

extension BrowserEngine {
  func developerModel(for target: SiteControlTarget) -> DeveloperPageModel {
    if let model = developerModels[target.tabID] {
      model.update(target: target)
      return model
    }
    let model = DeveloperPageModel(target: target, engine: self)
    developerModels[target.tabID] = model
    model.schedule()
    return model
  }

  func developerDocumentChanged(
    _ tab: UUID, url: URL, committed: Bool = false, profileID: UUID? = nil
  ) {
    guard !isClosed, let store, let profile = profileID ?? store.session.profileID(forTabID: tab)
    else { return }
    let target = SiteControlTarget(tabID: tab, profileID: profile, url: url)
    // The bridge belongs to the model, so an enabled bridge always takes this path.
    if let model = developerModels[tab] {
      model.update(target: target, committed: committed)
      return
    }
    guard
      inspectors[tab]?.isOpen == true || runtime.devToolsView(forTabID: tab.uuidString) != nil
        || target.origin.map({
          store.preferences.developerSimulation(on: $0, for: profile).isActive
        }) == true
    else { return }
    let model = developerModel(for: target)
    if committed { model.update(target: target, committed: true) }
  }
}
