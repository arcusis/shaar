// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Foundation

@testable import ArcusisBrowser

/// Hidden proof that regular windows open, reload, duplicate, reopen, and wake local HTML and
/// PDF files through `shaar_tab_open_file` (ABI minor 26+), while private windows reject `file:`.
@MainActor
final class LocalFileTabProbe {
  private static let idleGap: TimeInterval = 3 * 60 * 60
  private let config: LocalFileTabProbeConfiguration
  private let runtime: ARCShaarRuntime
  private let host: NativeBrowserHost
  private let workspace: BrowserWorkspaceStore
  private let store: BrowserStore
  private let savedTab: BrowserTab?
  private var requiredChecks: [String] {
    config.restoreTabID == nil
      ? LocalFileTabProbeEvaluation.initialChecks : LocalFileTabProbeEvaluation.restoreChecks
  }
  private var checks: [String: Bool] = [:]
  private var details: [String: Any] = [:]
  private var visibleWindows: [[String: String]] = []
  private var step = "launch"
  private var errors: [String] = []
  private var error: String?
  private var finished = false

  private init(config: LocalFileTabProbeConfiguration) throws {
    self.config = config
    guard
      let selected = try NativeBrowserHost.makeRuntime(frameworkURL: config.frameworkURL)
        as? ARCShaarRuntime
    else { throw LocalFileTabProbeConfiguration.Failure("Shaar runtime could not be created.") }
    runtime = selected
    let file = WorkspaceFile(
      url: config.dataRoot.appending(path: "workspace.json"),
      legacySessionURL: config.dataRoot.appending(path: "session.json"))
    workspace = try BrowserWorkspaceStore(file: file)
    guard let window = workspace.workspace.windows.first,
      let store = workspace.stores[window.id]
    else { throw LocalFileTabProbeConfiguration.Failure("Fresh workspace has no window.") }
    self.store = store
    // Capture before host.restore() can process a single engine event or mint a bookmark.
    savedTab = store.session.selectedPage?.tab
    host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
      presentation: .hiddenProbe)
  }

  static func run(arguments: [String]) -> Int32 {
    do {
      let config = try LocalFileTabProbeConfiguration.parse(
        arguments: arguments, executableURL: Bundle.main.executableURL)
      return try LocalFileTabProbe(config: config).run()
    } catch {
      FileHandle.standardError.write(
        Data("Local file tab probe: \(error.localizedDescription)\n".utf8))
      return 1
    }
  }

  private func run() -> Int32 {
    runtime.onReady = { [weak self] in
      guard let self else { return }
      NSApp.setActivationPolicy(.prohibited)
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
    let result = runtime.run(
      withDataDirectory: config.dataRoot.appending(path: "Chromium"), testing: true)
    host.detach()
    do {
      try workspace.flushSaves()
      workspace.markCleanShutdown()
    } catch {
      self.error = "Workspace flush failed."
    }
    let passed = LocalFileTabProbeEvaluation.passed(
      checks: checks, required: requiredChecks, error: error, exitCode: result)
    writeReport(passed: passed)
    return passed ? 0 : 1
  }

  private func scenario() async {
    guard let context = host.contexts.values.first else {
      return finish("The hidden host has no browser window.")
    }
    let engine = context.engine
    let spaceID = store.session.selectedSpaceID
    let profileID = store.session.selectedSpace.profileID
    engine.sleepingTabs.policy = {
      SleepingTabsPolicy(enabled: true, timeout: 2 * 60 * 60, neverSleepHosts: [])
    }

    step = "capability"
    checks["supportsOpenFileTab"] = runtime.supportsOpenFileTab
    recordWindowsHidden()
    guard runtime.supportsOpenFileTab else {
      return finish("Loaded engine does not support shaar_tab_open_file (ABI minor 26+).")
    }

    if let id = config.restoreTabID {
      await verifyRestoredTab(id, context: context, profileID: profileID)
      return
    }

    // 1. Open local HTML file and read rendered document.title.
    step = "html-open"
    store.perform(.open(config.htmlURL))
    let htmlTab = store.session.selectedPage?.tab.id
    if let htmlTab {
      engine.reconcile()
      let htmlReady = await waitForHTML(
        tabID: htmlTab, requested: config.htmlURL,
        expectedTitle: LocalFileTabProbeEvaluation.expectedHTMLTitle,
        context: context, profileID: profileID, key: "html")
      checks["htmlLoaded"] = htmlReady
      if !htmlReady {
        recordError("Local HTML file failed to load (notice=\(engine.notice ?? "none")).")
      }

      // 1b. Reload HTML file and confirm it stays loaded with no notice.
      step = "html-reload"
      let htmlDocBefore = engine.pages[htmlTab]?.documentID
      if store.reloadTab(htmlTab) {
        _ = await waitUntil(seconds: 10) { engine.pages[htmlTab]?.documentID != htmlDocBefore }
        let htmlReloaded = await waitForHTML(
          tabID: htmlTab, requested: config.htmlURL,
          expectedTitle: LocalFileTabProbeEvaluation.expectedHTMLTitle,
          context: context, profileID: profileID, key: "htmlReload")
        checks["htmlReloaded"] = htmlReloaded
        if !htmlReloaded {
          recordError("Local HTML file failed to reload (notice=\(engine.notice ?? "none")).")
        }
      } else {
        checks["htmlReloaded"] = false
        recordError("HTML reload was rejected.")
      }
      recordWindowsHidden()
    } else {
      checks["htmlLoaded"] = false
      recordError("HTML file tab was not created in store.")
    }

    // 2. Open local PDF file and confirm Chromium's PDF viewer renders it with no downloads.
    step = "pdf-open"
    store.perform(.open(config.pdfURL))
    let pdfTab = store.session.selectedPage?.tab.id
    if let pdfTab {
      engine.reconcile()
      let pdfReady = await waitForPDF(
        tabID: pdfTab, requested: config.pdfURL, context: context, profileID: profileID, key: "pdf")
      checks["pdfLoaded"] = pdfReady
      if !pdfReady {
        recordError("Local PDF file failed to load (notice=\(engine.notice ?? "none")).")
      }

      // 2b. Reload PDF file and confirm it stays rendered with no notice.
      step = "pdf-reload"
      if store.reloadTab(pdfTab) {
        try? await Task.sleep(for: .milliseconds(300))
        let pdfReloaded = await waitForPDF(
          tabID: pdfTab, requested: config.pdfURL, context: context, profileID: profileID,
          key: "pdfReload")
        checks["pdfReloaded"] = pdfReloaded
        if !pdfReloaded {
          recordError("Local PDF file failed to reload (notice=\(engine.notice ?? "none")).")
        }
      } else {
        checks["pdfReloaded"] = false
        recordError("PDF reload was rejected.")
      }
      recordWindowsHidden()
    } else {
      checks["pdfLoaded"] = false
      recordError("PDF file tab was not created in store.")
    }

    // 3. Open local HTML file with Hebrew + space filename.
    step = "unicode-open"
    store.perform(.open(config.unicodeHTMLURL))
    let unicodeTab = store.session.selectedPage?.tab.id
    if let unicodeTab {
      engine.reconcile()
      let unicodeReady = await waitForHTML(
        tabID: unicodeTab, requested: config.unicodeHTMLURL,
        expectedTitle: LocalFileTabProbeEvaluation.expectedUnicodeTitle,
        context: context, profileID: profileID, key: "unicode")
      checks["unicodeLoaded"] = unicodeReady
      if !unicodeReady {
        recordError("Unicode local HTML file failed to load (notice=\(engine.notice ?? "none")).")
      }
      recordWindowsHidden()
    } else {
      checks["unicodeLoaded"] = false
      recordError("Unicode file tab was not created in store.")
    }

    // 4. Duplicate local HTML tab.
    var duplicateTab: UUID?
    if let htmlTab {
      step = "duplicate"
      duplicateTab = store.duplicateTab(htmlTab, in: spaceID)
      if let duplicateTab {
        engine.reconcile()
        let duplicateReady = await waitForHTML(
          tabID: duplicateTab, requested: config.htmlURL,
          expectedTitle: LocalFileTabProbeEvaluation.expectedHTMLTitle,
          context: context, profileID: profileID, key: "duplicate")
        checks["duplicateLoaded"] = duplicateReady
        if !duplicateReady {
          recordError(
            "Duplicated local HTML file failed to load (notice=\(engine.notice ?? "none")).")
        }
      } else {
        checks["duplicateLoaded"] = false
        recordError("Duplicating the local HTML tab returned nil.")
      }
    }

    // 5. Close and reopen the duplicated local file tab.
    if let duplicateTab {
      step = "reopen-closed"
      store.closeTab(duplicateTab)
      let closed = await waitUntil(seconds: 15) {
        !engine.liveTabs.contains(duplicateTab)
          && store.session.page(forTabID: duplicateTab) == nil
      }
      if closed, store.reopenLastClosedTab(),
        let reopenedTab = store.session.selectedPage?.tab.id, reopenedTab != duplicateTab
      {
        engine.reconcile()
        let reopenedReady = await waitForHTML(
          tabID: reopenedTab, requested: config.htmlURL,
          expectedTitle: LocalFileTabProbeEvaluation.expectedHTMLTitle,
          context: context, profileID: profileID, key: "reopenClosed")
        checks["reopenClosedLoaded"] = reopenedReady
        if !reopenedReady {
          recordError(
            "Reopened local HTML file failed to load (notice=\(engine.notice ?? "none")).")
        }
      } else {
        checks["reopenClosedLoaded"] = false
        recordError("Could not close and reopen the duplicated local file tab.")
      }
    }

    // 6. Sleep and wake the background HTML file tab.
    if let htmlTab, let backgroundTab = pdfTab ?? unicodeTab {
      step = "sleep-wake"
      store.session.selectTab(backgroundTab, in: spaceID)
      engine.reconcile()
      let now = Date()
      engine.suspendInactiveTabs(now: now)
      engine.suspendInactiveTabs(now: now.addingTimeInterval(Self.idleGap))
      let slept = await waitUntil(seconds: 15) { store.sleepingTabIDs.contains(htmlTab) }
      store.session.selectTab(htmlTab, in: spaceID)
      engine.reconcile()
      engine.wakeIfSleeping(htmlTab)
      let woke = await waitUntil(seconds: 15) { !store.sleepingTabIDs.contains(htmlTab) }
      let wokeReady = await waitForHTML(
        tabID: htmlTab, requested: config.htmlURL,
        expectedTitle: LocalFileTabProbeEvaluation.expectedHTMLTitle,
        context: context, profileID: profileID, key: "sleepWake")
      checks["sleepWakeLoaded"] = slept && woke && wokeReady
      details["sleepWake"] = ["slept": slept, "woke": woke, "loaded": wokeReady]
      if !(slept && woke && wokeReady) {
        recordError(
          "Sleep/wake local HTML check failed (slept=\(slept), woke=\(woke), loaded=\(wokeReady)).")
      }
      recordWindowsHidden()
    }

    // 7. Verify private windows reject local file URLs.
    step = "private-reject"
    let privateRejected = await verifyPrivateWindowRejectsFile(profileID: profileID)
    checks["privateWindowRejectedFile"] = privateRejected
    if !privateRejected {
      recordError("Private window did not reject local file URLs.")
    }
    recordWindowsHidden()
    step = "save-workspace"
    guard let htmlTab else { return finish("No HTML tab to restore.") }
    store.session.selectTab(htmlTab, in: spaceID)
    store.save()
    host.persistQuitSnapshot()
    details["snapshot"] = [
      "selected": store.session.selectedPage?.tab.id == htmlTab,
      "hasBookmark": store.session.selectedPage?.tab.fileBookmark?.isEmpty == false,
      "scopeHeld": store.fileAccess.holdsScope(for: htmlTab),
      "storageNotice": workspace.storageNotice ?? "",
    ]
    checks["bookmarkSaved"] =
      workspace.storageNotice == nil
      && LocalFileTabProbeEvaluation.matchesSavedTab(
        store.session.selectedPage?.tab, id: htmlTab, requested: config.htmlURL)
    details["savedTabID"] = htmlTab.uuidString
    finish(errors.isEmpty ? nil : errors.joined(separator: " | "))
  }

  private func verifyRestoredTab(
    _ id: UUID, context: NativeBrowserContext, profileID: UUID
  ) async {
    step = "cold-restore"
    checks["savedTabRestored"] =
      !workspace.previousExitWasUnclean
      && LocalFileTabProbeEvaluation.matchesSavedTab(savedTab, id: id, requested: config.htmlURL)
    guard checks["savedTabRestored"] == true else {
      return finish("The selected file tab and its bookmark did not survive quit.")
    }
    // The runner rewrote the file in place after the first process exited. Neither the
    // saved tab title nor a cached document can supply the new renderer title.
    let loaded = await waitForHTML(
      tabID: id, requested: config.htmlURL,
      expectedTitle: LocalFileTabProbeEvaluation.restoredHTMLTitle,
      context: context, profileID: profileID, key: "restoredHTML")
    checks["scopeHeld"] = store.fileAccess.holdsScope(for: id)
    checks["restoredHTMLLoaded"] =
      loaded && store.session.selectedPage?.tab.id == id
      && store.rendererFailures[id] == nil
    recordWindowsHidden()
    step = "close-restored-tab"
    store.closeTab(id)
    checks["scopeReleased"] = await waitUntil(seconds: 10) {
      !context.engine.liveTabs.contains(id) && self.store.session.page(forTabID: id) == nil
        && !self.store.fileAccess.holdsScope(for: id)
    }
    recordWindowsHidden()
    finish(nil)
  }

  private func waitForHTML(
    tabID: UUID, requested: URL, expectedTitle: String,
    context: NativeBrowserContext, profileID: UUID, key: String
  ) async -> Bool {
    var lastDocTitle: String?
    let ok = await waitUntil(seconds: 20) {
      guard context.engine.liveTabs.contains(tabID),
        context.engine.pages[tabID]?.loading == false,
        context.engine.notice == nil,
        store.session.page(forTabID: tabID)?.tab.title == expectedTitle
      else { return false }
      return true
    }
    if ok {
      lastDocTitle = await evaluateString(
        "document.title", tabID: tabID, profileID: profileID, windowID: context.nativeID)
    }
    let matched = LocalFileTabProbeEvaluation.matchesLoadedDocument(
      tabURL: store.session.page(forTabID: tabID)?.tab.url, requested: requested,
      title: store.session.page(forTabID: tabID)?.tab.title, documentTitle: lastDocTitle,
      expectedTitle: expectedTitle, loading: context.engine.pages[tabID]?.loading,
      notice: context.engine.notice)
    details[key] = [
      "tabTitle": store.session.page(forTabID: tabID)?.tab.title ?? "",
      "documentTitle": lastDocTitle ?? "",
      "notice": context.engine.notice ?? "",
      "live": context.engine.liveTabs.contains(tabID),
    ]
    return matched
  }

  private func waitForPDF(
    tabID: UUID, requested: URL, context: NativeBrowserContext,
    profileID: UUID, key: String
  ) async -> Bool {
    var contentType = ""
    var hasEmbed = false
    for _ in 0..<200 {
      if context.engine.liveTabs.contains(tabID), context.engine.pages[tabID]?.loading == false,
        context.engine.notice == nil
      {
        if let json = await evaluateString(
          "JSON.stringify({contentType: document.contentType, hasEmbed: Boolean(document.querySelector('embed'))})",
          tabID: tabID, profileID: profileID, windowID: context.nativeID),
          let data = json.data(using: .utf8),
          let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
          contentType = parsed["contentType"] as? String ?? ""
          hasEmbed = parsed["hasEmbed"] as? Bool ?? false
        }
        let downloads = context.engine.downloads.libraryItems(in: profileID).count
        if LocalFileTabProbeEvaluation.matchesLoadedPDF(
          tabURL: store.session.page(forTabID: tabID)?.tab.url, requested: requested,
          tabTitle: store.session.page(forTabID: tabID)?.tab.title, contentType: contentType,
          hasEmbed: hasEmbed, loading: context.engine.pages[tabID]?.loading,
          notice: context.engine.notice, downloadCount: downloads)
        {
          details[key] = [
            "tabTitle": store.session.page(forTabID: tabID)?.tab.title ?? "",
            "contentType": contentType,
            "hasEmbed": hasEmbed,
            "downloads": downloads,
            "notice": context.engine.notice ?? "",
          ]
          return true
        }
      }
      try? await Task.sleep(for: .milliseconds(100))
    }
    let downloads = context.engine.downloads.libraryItems(in: profileID).count
    details[key] = [
      "tabTitle": store.session.page(forTabID: tabID)?.tab.title ?? "",
      "contentType": contentType,
      "hasEmbed": hasEmbed,
      "downloads": downloads,
      "notice": context.engine.notice ?? "",
    ]
    return false
  }

  private func verifyPrivateWindowRejectsFile(profileID: UUID) async -> Bool {
    let contextID = UUID().uuidString
    let created: Bool = await withCheckedContinuation { continuation in
      runtime.createPrivateContextID(contextID, sourceProfileID: profileID.uuidString) { ok, _ in
        continuation.resume(returning: ok)
      }
    }
    guard created else { return false }
    defer { _ = runtime.releasePrivateContextID(contextID) }

    var createRejected = false
    do {
      try runtime.createPrivateWindowID(
        UUID().uuidString, contextID: contextID, tabID: UUID().uuidString,
        url: config.htmlURL.absoluteString)
    } catch {
      createRejected = true
    }

    let privateWindowID = UUID().uuidString
    let initialTabID = UUID().uuidString
    var openRejected = false
    do {
      try runtime.createPrivateWindowID(
        privateWindowID, contextID: contextID, tabID: initialTabID, url: "about:blank")
      do {
        try runtime.openPrivateTabID(
          UUID().uuidString, windowID: privateWindowID, contextID: contextID,
          url: config.htmlURL.absoluteString)
      } catch {
        openRejected = true
      }
      let _: Bool = await withCheckedContinuation { continuation in
        runtime.closePrivateWindowID(privateWindowID, contextID: contextID) { closed in
          continuation.resume(returning: closed)
        }
      }
    } catch {
      return false
    }
    ProbeHiddenWindows.orderOutVisibleWindows()
    details["privateWindow"] = [
      "createWindowRejected": createRejected, "openTabRejected": openRejected,
    ]
    return createRejected && openRejected
  }

  private func evaluateString(
    _ expression: String, tabID: UUID, profileID: UUID, windowID: String
  ) async -> String? {
    guard
      let reply = try? await runtime.developerCall(
        "Runtime.evaluate", params: ["expression": expression, "returnByValue": true],
        tabID: tabID.uuidString, profileID: profileID.uuidString, windowID: windowID),
      let result = reply["result"] as? [String: Any]
    else { return nil }
    return result["value"] as? String
  }

  private func recordError(_ message: String) {
    errors.append(message)
  }

  private func recordWindowsHidden() {
    let hidden = windowsHidden()
    checks["windowsHidden"] = (checks["windowsHidden"] ?? true) && hidden
  }

  private func windowsHidden() -> Bool {
    let visible = NSApp.windows.filter(\.isVisible)
    for window in visible {
      visibleWindows.append([
        "step": step, "class": String(describing: type(of: window)), "title": window.title,
      ])
    }
    return visible.isEmpty
  }

  private func finish(_ message: String?) {
    guard !finished else { return }
    finished = true
    error = message
    writeReport(passed: false)
    runtime.quit()
  }

  private func writeReport(passed: Bool) {
    let report: [String: Any] = [
      "schemaVersion": 2,
      "phase": config.restoreTabID == nil ? "initial" : "restore",
      "probeMode": "local-file-tabs",
      "passed": passed,
      "checks": checks,
      "failedChecks": LocalFileTabProbeEvaluation.failedChecks(
        checks: checks, required: requiredChecks),
      "notRunChecks": LocalFileTabProbeEvaluation.notRunChecks(
        checks: checks, required: requiredChecks),
      "details": details,
      "visibleWindows": visibleWindows,
      "step": step,
      "error": error ?? "",
    ]
    do {
      try FileManager.default.createDirectory(
        at: config.outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      let data = try JSONSerialization.data(
        withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
      try data.write(to: config.outputURL, options: .atomic)
    } catch {
      FileHandle.standardError.write(Data("Local file tab report failed: \(error)\n".utf8))
    }
  }
}
