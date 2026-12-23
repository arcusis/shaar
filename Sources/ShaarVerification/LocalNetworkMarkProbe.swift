// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import ChromiumBridgeVerification
import Foundation

@testable import ArcusisBrowser

/// Hidden check of a tab that is kept away from this Mac and the local network. The page comes
/// from one local server, and asks a second one that nobody allowed.
/// `scripts/test-tabs-without-local-network.py` serves both and counts what arrives.
@MainActor
final class LocalNetworkMarkProbe {
  private let runtime: ARCShaarRuntime
  private let host: NativeBrowserHost
  private let store: BrowserStore
  private let home: URL
  private let other: URL
  private let output: URL
  private let dataRoot: URL
  private var checks: [String: Bool] = [
    "normalUsesWorker": false, "normalUsesSharedWorker": false, "refusesWithoutMark": false,
    "marks": false, "loadsAllowed": false, "markedHasNoWorker": false,
    "markedCannotRegister": false, "markedCannotShareWorker": false, "workerCannotTakeOver": false,
    "reloadKeepsAllowance": false, "workerDoesNotAnswer": false, "popupIsTab": false,
    "downloadNamesItsTab": false, "normalDownloadOutlivesFrame": false,
    "markedDownloadNeedsFrame": false, "normalOpensFilePanels": false,
    "markedOpensNoFilePanel": false, "markedTakesFiles": false, "unmarkedOpensFilePanel": false,
    "backgroundPopupStaysBehind": false, "childHasNoAllowance": false,
    "allowanceIsNotLeftBehind": false, "typedIsRefused": false, "allowanceEnds": false,
    "backIsRefused": false, "blankCanBeMarked": false, "unmarkedUsesWorker": false,
    "windowsHidden": false,
  ]
  private var details: [String: Any] = [:]
  private var downloads: [[String: Any]] = []
  private var step = "launch"
  private var error: String?
  private var finished = false

  private init(arguments: [String]) throws {
    func value(after flag: String) throws -> String {
      guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1)
      else { throw Failure("Missing \(flag).") }
      return arguments[index + 1]
    }
    func page(after flag: String) throws -> URL {
      guard let page = URL(string: try value(after: flag)),
        PlatformPromptProbeConfiguration.acceptsPageURL(page)
      else { throw Failure("The probe requires an authored loopback page.") }
      return page
    }
    let framework = URL(filePath: try value(after: "--probe-framework"))
    guard let executable = Bundle.main.executableURL,
      ShaarFirstTabProbe.isBundledFramework(framework, for: executable)
    else { throw Failure("The probe requires Shaar Verification.app and its bundled engine.") }
    home = try page(after: "--probe-url")
    other = try page(after: "--probe-other-url")
    output = URL(filePath: try value(after: "--probe-output"))
    dataRoot = URL(filePath: try value(after: "--probe-data-dir"), directoryHint: .isDirectory)
    runtime = try ARCShaarRuntime(frameworkURL: framework)
    let workspace = try BrowserWorkspaceStore()
    guard let window = workspace.workspace.windows.first,
      let store = workspace.stores[window.id]
    else { throw Failure("The fresh workspace has no browser window.") }
    self.store = store
    store.perform(.open(home))
    host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
      presentation: .hiddenProbe)
  }

  static func run(arguments: [String]) -> Int32 {
    do {
      return try LocalNetworkMarkProbe(arguments: arguments).run()
    } catch {
      let message = "Local network probe: \(error.localizedDescription)\n"
      FileHandle.standardError.write(Data(message.utf8))
      return 1
    }
  }

  private func run() -> Int32 {
    let previousDownload = runtime.onDownloadChanged
    runtime.onDownloadChanged = { [weak self] profile, record in
      previousDownload?(profile, record)
      self?.downloads.append(record)
    }
    runtime.onReady = { [weak self] in
      guard let self else { return }
      NSApp.setActivationPolicy(.prohibited)
      SurfaceGuard.install()
      SurfaceGuard.startWatchdog()
      do {
        try self.host.restore()
        Task { await self.scenario() }
      } catch {
        self.finish("Browser host restore failed: \(error)")
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 150) { [weak self] in
      guard let self else { return }
      self.finish("Timed out at \(self.step).")
    }
    let code = runtime.run(withDataDirectory: dataRoot.appending(path: "Chromium"), testing: true)
    let passed = error == nil && code == 0 && checks.values.allSatisfy { $0 }
    writeReport(passed: passed)
    host.detach()
    return passed ? 0 : 1
  }

  private func scenario() async {
    step = "normal tab"
    guard let normal = store.session.selectedSpace.selectedTabID, await isReady(normal)
    else { return finish("The fixture page did not load.") }
    await checkNormalTab(normal)
    await checkNormalDownloads(normal)
    await checkNormalFilePanels(normal)
    step = "marked tab"
    store.perform(.open(home))
    guard let marked = store.session.selectedSpace.selectedTabID, marked != normal,
      await isReady(marked)
    else { return finish("The second tab did not load.") }
    checks["refusesWithoutMark"] = !loadAllowed(home, in: marked)
    checks["marks"] = mark(marked, true)
    guard checks["marks"] == true else { return finish("The engine cannot mark a tab.") }
    await checkAllowedPage(marked, normal: normal)
    await checkMarkedDownload(marked)
    await checkMarkedFilePanels(marked)
    await checkPopup(from: marked, normal: normal)
    await checkAllowanceLeftBehind(marked)
    await checkEndOfAllowance(marked)
    checkBlankTab()
    await checkRemovedMark(marked)
    checks["windowsHidden"] = NSApp.windows.allSatisfy { !$0.isVisible }
    finish(nil)
  }

  // MARK: Cases

  /// The control: everything the marked tab must not do works in a normal one.
  private func checkNormalTab(_ tab: UUID) async {
    let worker = await outcome(of: "registerWorker()", in: tab)
    // From here on the site's worker can answer the page and the workers it starts.
    _ = await wait { await self.outcome(of: "controller()", in: tab) == "controlled" }
    await attempt("normal", in: tab)
    checks["normalUsesSharedWorker"] = await outcome(of: "shareWorker()", in: tab) == "connected"
    navigate(tab, to: page("answered"))
    let answered = await title(of: tab, becomes: "from the worker")
    checks["normalUsesWorker"] = worker == "registered" && answered
    navigate(tab, to: home)
    _ = await wait { await self.outcome(of: "controller()", in: tab) == "controlled" }
  }

  /// Each download gets a fresh page, because a page may start only one without a question.
  private func checkNormalDownloads(_ tab: UUID) async {
    step = "normal downloads"
    navigate(tab, to: page("page?stays"))
    guard await shows("?stays", in: tab) else { return }
    _ = await outcome(of: "loadFile('stays', true)", in: tab)
    let named = download("/slow/stays")?["tabId"] as? String
    checks["downloadNamesItsTab"] = named?.lowercased() == tab.uuidString.lowercased()
    navigate(tab, to: page("page?leaves"))
    guard await shows("?leaves", in: tab) else { return }
    _ = await outcome(of: "loadFile('normal')", in: tab)
    checks["normalDownloadOutlivesFrame"] = await wait {
      self.download("/slow/normal")?["state"] as? String == "finished"
    }
    navigate(tab, to: home)
    _ = await wait { await self.outcome(of: "controller()", in: tab) == "controlled" }
  }

  /// The control. Only an answer to a file field is known: the pickers may ask again about the file.
  private func checkNormalFilePanels(_ tab: UUID) async {
    step = "normal file panels"
    let field = await askForFile("field", in: tab)
    let picker = await askForFile("open", in: tab)
    checks["normalOpensFilePanels"] =
      field?.opensPanel == true && field?.answer == Self.fileName && picker?.opensPanel == true
    navigate(tab, to: home)
    _ = await wait { await self.outcome(of: "controller()", in: tab) == "controlled" }
  }

  /// Every way ends as if the user had cancelled. A file that the app hands over still arrives.
  private func checkMarkedFilePanels(_ tab: UUID) async {
    step = "marked file panels"
    var refused = true
    for way in ["field", "open", "save", "directory"] {
      let asked = await askForFile(way, in: tab)
      details["file \(way)"] = asked?.answer ?? "no answer"
      refused = refused && asked?.opensPanel == false && asked?.answer == "AbortError"
    }
    checks["markedOpensNoFilePanel"] = refused
    guard await handOverFile(to: tab) else { return }
    checks["markedTakesFiles"] = await outcome(of: "fieldHolds()", in: tab) == Self.fileName
  }

  /// The page removes the frame that asked, so nobody could tell whose download it is.
  private func checkMarkedDownload(_ tab: UUID) async {
    step = "marked download"
    navigate(tab, to: page("page?leaves"))
    guard await shows("?leaves", in: tab) else { return }
    let asked = await outcome(of: "loadFile('marked')", in: tab) == "asked"
    checks["markedDownloadNeedsFrame"] = asked && download("/slow/marked") == nil
  }

  /// The tab was already under the site's worker when it got the mark.
  private func checkAllowedPage(_ tab: UUID, normal: UUID) async {
    checks["loadsAllowed"] = loadAllowed(page("page?marked"), in: tab)
    guard await shows("?marked", in: tab) else { return }
    checks["markedHasNoWorker"] = await outcome(of: "controller()", in: tab) == "alone"
    checks["markedCannotRegister"] = await outcome(of: "registerWorker()", in: tab) == "refused"
    checks["markedCannotShareWorker"] = await outcome(of: "shareWorker()", in: tab) == "refused"
    let claimed = await outcome(of: "claimPages()", in: normal) == "claimed"
    let alone = await outcome(of: "controller()", in: tab) == "alone"
    checks["workerCannotTakeOver"] = claimed && alone
    await attempt("marked", in: tab)
    navigate(tab, to: page("answered"))
    checks["workerDoesNotAnswer"] = await title(of: tab, becomes: "from the server")
    store.selectPage(tab)
    _ = store.reloadTab(tab)
    try? await Task.sleep(for: .seconds(1))
    checks["reloadKeepsAllowance"] = await title(of: tab, becomes: "from the server")
  }

  /// A window with a size becomes a tab, and that tab may not even load the allowed address.
  private func checkPopup(from tab: UUID, normal: UUID) async {
    step = "popup"
    navigate(tab, to: page("page?opener"))
    guard await shows("?opener", in: tab) else { return }
    let windows = Set(host.contexts.keys)
    guard let child = await openedTab(by: "popup", in: tab) else { return }
    checks["popupIsTab"] = Set(host.contexts.keys) == windows
    checks["childHasNoAllowance"] = await staysAway(child)
    store.closeTab(child)
    store.selectPage(tab)
    let behind = await openedTab(by: "later", in: tab, whileShowing: normal)
    checks["backgroundPopupStaysBehind"] =
      behind != nil && store.session.selectedSpace.selectedTabID == normal
    if let behind { store.closeTab(behind) }
    store.selectPage(tab)
  }

  /// The allowed address answers with nothing, so the page from before is still there.
  private func checkAllowanceLeftBehind(_ tab: UUID) async {
    step = "allowance left behind"
    guard loadAllowed(other.deletingLastPathComponent().appending(path: "empty"), in: tab)
    else { return }
    try? await Task.sleep(for: .seconds(1))
    _ = await outcome(of: "useWhatIsLeft()", in: tab)
    checks["allowanceIsNotLeftBehind"] = await staysAway(tab)
  }

  private func checkEndOfAllowance(_ tab: UUID) async {
    step = "end of the allowance"
    navigate(tab, to: other.deletingLastPathComponent().appending(path: "hit/marked-typed"))
    checks["typedIsRefused"] = await staysAway(tab)
    navigate(tab, to: page("answered?later"))
    checks["allowanceEnds"] = await staysAway(tab)
    runtime.goBack(inTabID: tab.uuidString)
    checks["backIsRefused"] = await staysAway(tab)
  }

  private func checkBlankTab() {
    step = "blank tab"
    guard let (profile, window) = place else { return }
    let blank = UUID()
    guard
      (try? runtime.openTabID(
        blank.uuidString, profileID: profile, windowID: window, url: "")) != nil
    else { return }
    checks["blankCanBeMarked"] = mark(blank, true)
    runtime.closeTabID(blank.uuidString)
  }

  /// What Take Over does: after the next load the tab is an ordinary one again.
  private func checkRemovedMark(_ tab: UUID) async {
    step = "removed mark"
    guard mark(tab, false) else { return }
    navigate(tab, to: page("answered?free"))
    checks["unmarkedUsesWorker"] = await title(of: tab, becomes: "from the worker")
    navigate(tab, to: page("page?free"))
    guard await shows("?free", in: tab) else { return }
    checks["unmarkedOpensFilePanel"] = await askForFile("field", in: tab)?.opensPanel == true
  }

  // MARK: Tab access

  private var place: (profile: String, window: String)? {
    guard let context = host.contexts.values.first(where: { $0.store === store }) else {
      return nil
    }
    return (store.session.selectedSpace.profileID.uuidString, context.nativeID)
  }

  private static let fileName = "handed-over.txt"
  private var file: URL { dataRoot.appending(path: Self.fileName) }

  /// What the page hears after it asked for a file from a trusted click, and whether a panel was
  /// to open. No panel is shown: a stand-in answers with the file.
  private func askForFile(
    _ way: String, in tab: UUID
  ) async -> (answer: String?, opensPanel: Bool)? {
    guard (try? Data("handed over".utf8).write(to: file)) != nil,
      BrowsingEdgeFilePickerSelection.install(fileURL: file)
    else { return nil }
    defer { BrowsingEdgeFilePickerSelection.uninstall() }
    _ = await evaluate(tab, "(window.__picked = null, true)")
    guard await click(way, in: tab) else { return nil }
    var answer: String?
    _ = await wait {
      answer = await self.evaluate(tab, "window.__picked") as? String
      return answer != nil
    }
    return (answer, BrowsingEdgeFilePickerSelection.wasRequested)
  }

  /// The engine takes a file only by its real path, and temporary folders are behind a link.
  private var realFilePath: String? {
    guard let path = realpath(file.path, nil) else { return nil }
    defer { free(path) }
    return String(cString: path)
  }

  /// What the app does after the user's yes.
  private func handOverFile(to tab: UUID) async -> Bool {
    guard let (profile, window) = place, let path = realFilePath else { return false }
    do {
      let document = try await runtime.automationCall(
        "DOM.getDocument", params: ["depth": 8], tabID: tab.uuidString,
        profileID: profile, windowID: window)
      guard let field = Self.node("field", in: document["root"]) else {
        details["hand over"] = "The page has no file field."
        return false
      }
      _ = try await runtime.automationCall(
        "DOM.setFileInputFiles", params: ["files": [path], "backendNodeId": field],
        tabID: tab.uuidString, profileID: profile, windowID: window)
      return true
    } catch {
      details["hand over"] = error.localizedDescription
      return false
    }
  }

  /// The engine's number for the element with this ID.
  private static func node(_ id: String, in tree: Any?) -> Int? {
    guard let node = tree as? [String: Any] else { return nil }
    let attributes = node["attributes"] as? [String] ?? []
    if let name = attributes.firstIndex(of: "id"), attributes.dropFirst(name + 1).first == id {
      return node["backendNodeId"] as? Int
    }
    let children = node["children"] as? [Any] ?? []
    return children.lazy.compactMap { Self.node(id, in: $0) }.first
  }

  private var tabIDs: Set<UUID> { Set(store.session.spaces.flatMap(\.tabs).map(\.id)) }

  private func page(_ path: String) -> URL {
    URL(string: path, relativeTo: home)!.absoluteURL
  }

  private func mark(_ tab: UUID, _ refused: Bool) -> Bool {
    guard let (profile, window) = place else { return false }
    return runtime.setLocalNetworkRefused(
      refused, tabID: tab.uuidString, windowID: window, profileID: profile)
  }

  private func loadAllowed(_ url: URL, in tab: UUID) -> Bool {
    guard let (profile, window) = place else { return false }
    return runtime.loadAllowedLocalURL(
      url, tabID: tab.uuidString, windowID: window, profileID: profile)
  }

  private func navigate(_ tab: UUID, to url: URL) {
    guard let (profile, window) = place else { return }
    _ = runtime.navigateTabID(
      tab.uuidString, profileID: profile, windowID: window, url: url.absoluteString)
  }

  private func isReady(_ tab: UUID) async -> Bool {
    await wait { await self.evaluate(tab, "window.__ready === true") as? Bool == true }
  }

  private func shows(_ query: String, in tab: UUID) async -> Bool {
    let arrived = await wait {
      await self.evaluate(tab, "location.search") as? String == query
    }
    return arrived ? await isReady(tab) : false
  }

  /// The latest that the engine said about a download, by the end of its address.
  private func download(_ path: String) -> [String: Any]? {
    downloads.last { ($0["url"] as? String)?.hasSuffix(path) == true }
  }

  private func title(of tab: UUID, becomes expected: String) async -> Bool {
    await wait { await self.evaluate(tab, "document.title") as? String == expected }
  }

  /// Neither server answers. The error page has none of the titles that they give.
  private func staysAway(_ tab: UUID) async -> Bool {
    try? await Task.sleep(for: .seconds(2))
    let title = await evaluate(tab, "document.title") as? String ?? ""
    details[step] = title
    return !title.hasPrefix("from the") && title != "Home"
  }

  /// Asks the second server in every way a page can. The server counts what arrives.
  private func attempt(_ label: String, in tab: UUID) async {
    details[label] = await outcome(of: "attempt('\(label)')", in: tab)
  }

  /// Runs one of the page's functions and waits for what it settles on.
  private func outcome(of call: String, in tab: UUID) async -> String? {
    let start = """
      (window.__outcome = null, window.\(call).then(
        value => { window.__outcome = value; }, () => { window.__outcome = 'refused'; }), true)
      """
    _ = await evaluate(tab, start)
    var outcome: String?
    _ = await wait {
      outcome = await self.evaluate(tab, "window.__outcome") as? String
      return outcome != nil
    }
    return outcome
  }

  /// The one tab that a page opens from a trusted click. Only a selected tab takes the click, and
  /// another one can come to the front before the page opens its tab.
  private func openedTab(
    by action: String, in tab: UUID, whileShowing shown: UUID? = nil
  ) async -> UUID? {
    let tabs = tabIDs
    guard await click(action, in: tab) else { return nil }
    if let shown { store.selectPage(shown) }
    _ = await wait { self.tabIDs.count == tabs.count + 1 }
    let opened = tabIDs.subtracting(tabs)
    return opened.count == 1 ? opened.first : nil
  }

  /// Runs one of the page's named actions from a trusted click.
  private func click(_ action: String, in tab: UUID) async -> Bool {
    _ = await evaluate(tab, "(window.__next = '\(action)')")
    return await withCheckedContinuation { continuation in
      runtime.submitTrustedProbeClick(inTabID: tab.uuidString, elementID: "parity-action") {
        continuation.resume(returning: $0)
      }
    }
  }

  private func evaluate(_ tab: UUID, _ script: String) async -> Any? {
    let json: String? = await withCheckedContinuation { continuation in
      runtime.evaluate(inTabID: tab.uuidString, script: script) {
        continuation.resume(returning: $0)
      }
    }
    guard let data = json?.data(using: .utf8) else { return nil }
    return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
  }

  private func wait(_ condition: () async -> Bool) async -> Bool {
    for _ in 0..<60 {
      if await condition() { return true }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return false
  }

  // MARK: Report

  private func finish(_ message: String?) {
    guard !finished else { return }
    finished = true
    error = message
    SurfaceGuard.stopWatchdog()
    host.events.quit()
  }

  private func writeReport(passed: Bool) {
    var report: [String: Any] = ["passed": passed, "checks": checks, "details": details]
    if let error { report["error"] = error }
    guard
      let data = try? JSONSerialization.data(
        withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
    else { return }
    try? data.write(to: output, options: .atomic)
  }

  private struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
  }
}
