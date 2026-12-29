// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import ChromiumBridgeVerification
import CoreFoundation
import Foundation
import SwiftUI

@testable import ArcusisBrowser

/// Native page tools on a disposable loopback site, with real protocol/renderer effects.
@MainActor final class InspectorPageToolsProbe: ReportingProbe {
  let engine: BrowserEngine
  let store: BrowserStore
  let root: URL
  let fixture: URL
  let phase: String
  private(set) var checks: [String] = []
  init(engine: BrowserEngine, store: BrowserStore, root: URL, fixture: URL, phase: String) {
    self.engine = engine
    self.store = store
    self.root = root
    self.fixture = fixture
    self.phase = phase
  }
  func exercise() async throws {
    let originalPreferences = store.preferences
    store.usePreferences(
      BrowserPreferencesStore(fileURL: root.appending(path: "page-tools-preferences.json")))
    defer { store.usePreferences(originalPreferences) }
    let returning = store.session.selectedSpaceID
    try expect(
      store.createSpace(
        name: "Page tools fixture", sharingProfile: store.session.spaces[0].profileID,
        tint: .forest), "page tools fixture space opens")
    let space = store.session.selectedSpaceID
    var address = URLComponents(url: fixture, resolvingAgainstBaseURL: false)!
    address.host = "inspector.localhost"
    address.path = "/inspector-tools"
    address.query = nil
    store.perform(.open(address.url!))
    try await wait("page tools fixture loads") {
      guard let target = self.engine.siteControlTarget,
        target.url.host == "inspector.localhost",
        self.engine.pages[target.tabID]?.loading == false
      else { return false }
      return self.engine.runtime.view(forTabID: target.tabID.uuidString)?.superview != nil
    }
    guard let target = engine.siteControlTarget else {
      throw InspectorFailure("Page tools target missing.")
    }
    let keyWindow = NSApp.keyWindow
    engine.toggleInspector(for: target)
    guard let inspector = engine.inspectors[target.tabID] else {
      throw InspectorFailure("Inspector missing.")
    }
    try await wait("element Inspector installs before page mode") {
      try await inspector.evaluate("!!globalThis.__shaarInspectorV2") as? Bool == true
    }
    inspector.setPanelMode(.page)
    guard let tools = inspector.pageTools else { throw InspectorFailure("Page tools missing.") }
    let model = tools.developer
    try await wait("page diagnostics install only after Page mode opens") {
      await tools.refresh()
      return tools.startedAt != nil
    }
    try await settled(model)
    if phase == "restart" {
      try expect(model.simulation.reducedMotion, "site simulation persists across engine restart")
    }
    model.set(DeveloperSimulation())
    try await settled(model)
    let baselineLanguage = try await model.evaluate("navigator.language") as? String
    try await performance(inspector, tools: tools)
    try await storage(tools)
    try await bugReport(model)
    for tool in [InspectorPageToolsModel.Tool.network, .console, .storage, .report] {
      tools.tool = tool
      await tools.refresh()
      try await capture(
        inspector, feature: tool.rawValue.lowercased().replacingOccurrences(of: " ", with: "-"))
    }
    try await simulations(model)
    var normalNetwork = model.simulation
    normalNetwork.network = .normal
    model.set(normalNetwork)
    try await settled(model)
    // Verify that the native target session keeps the override across an idle interval.
    try await Task.sleep(for: .seconds(18))
    try await Task.sleep(for: .seconds(18))
    try expect(
      try await model.evaluate("navigator.language") as? String == "fr-FR",
      "developer language override persists after 36 seconds")
    try await dockedDeveloperTools(model)
    tools.tool = .simulations
    try await capture(inspector, feature: "simulations")
    model.set(DeveloperSimulation())
    try await settled(model)
    try expect(
      try await model.evaluate("navigator.language") as? String == baselineLanguage,
      "one-click reset restores browser language")
    let collector = try await model.evaluate("globalThis.__shaarBugReportV1.owner") as? String
    inspector.close()
    try await wait("closing Inspector stops collectors and performance") {
      try await model.evaluate("!globalThis.__shaarBugReportV1 && !globalThis.__shaarPerformanceV1")
        as? Bool == true
    }
    try expect(
      !tools.active && !model.performanceEnabled && collector != nil,
      "closed page tools retain no active recording")
    let generation = model.documentGeneration
    store.reloadCurrentPage()
    try await wait("reload after close reaches a new document") {
      model.documentGeneration > generation && self.engine.pages[target.tabID]?.loading == false
    }
    try expect(
      try await model.evaluate("!globalThis.__shaarBugReportV1") as? Bool == true,
      "close removes the document-start bootstrap")
    var remembered = DeveloperSimulation()
    remembered.reducedMotion = phase == "initial"
    model.set(remembered)
    try await settled(model)
    try expect(
      NSApp.keyWindow === keyWindow
        && engine.runtime.window(forID: engine.windowID)?.isVisible == false,
      "page tools never order a window or steal desktop focus")
    store.perform(.space(returning))
    try expect(store.removeSpace(space), "page tools fixture tabs close")
    try await wait("closing tab retires developer model") {
      self.engine.developerModels[target.tabID] == nil
    }
  }

  private func simulations(_ model: DeveloperPageModel) async throws {
    var value = DeveloperSimulation()
    for (device, width) in [(DeveloperSimulation.Device.phone, 390), (.tablet, 820)] {
      value.device = device
      model.set(value)
      try await settled(model)
      try await Task.sleep(for: .milliseconds(300))
      let viewport =
        try await model.evaluate(
          "({width:innerWidth,screen:screen.width,scale:visualViewport.scale})") as? [String: Any]
      try JSONSerialization.data(withJSONObject: viewport ?? [:], options: [.prettyPrinted]).write(
        to: root.appending(path: "\(phase)-viewport-\(device).json"))
      try expect(
        viewport?["width"] as? Int == width,
        "\(device) viewport has expected CSS width")
    }
    value.device = .desktop
    value.darkMode = true
    value.reducedMotion = true
    value.timezone = .newYork
    value.language = .french
    value.location = .sanFrancisco
    model.set(value)
    try await settled(model)
    let page =
      try await model.evaluate(
        "({dark:matchMedia('(prefers-color-scheme: dark)').matches,motion:matchMedia('(prefers-reduced-motion: reduce)').matches,language:navigator.language,zone:Intl.DateTimeFormat().resolvedOptions().timeZone})"
      ) as? [String: Any]
    try expect(
      page?["dark"] as? Bool == true && page?["motion"] as? Bool == true,
      "dark mode and reduced motion affect matchMedia")
    try expect(
      page?["language"] as? String == "fr-FR" && page?["zone"] as? String == "America/New_York",
      "language and timezone affect page APIs")
    try await locationSimulation(model)
    try await cpuSimulations(model, value: value)
    value.cpu = .six
    value.network = .slow3G
    model.set(value)
    try await settled(model)
    let elapsed =
      try await model.evaluate(
        "(async()=>{let t=performance.now();await fetch('/inspector-tools?slow='+Math.random(),{cache:'no-store'});return performance.now()-t})()"
      ) as? Double ?? 0
    try expect(elapsed >= 250, "slow 3G delays loopback request")
    value.network = .offline
    model.set(value)
    try await settled(model)
    try expect(
      try await model.evaluate(
        "fetch('/inspector-tools?offline='+Math.random()).then(()=>false,()=>true)") as? Bool
        == true,
      "offline makes page request fail")
    let other = UUID()
    try expect(
      !store.preferences.developerSimulation(on: model.target.origin!, for: other).isActive
        && !store.preferences.developerSimulation(
          on: "http://other.localhost", for: model.target.profileID
        ).isActive, "simulations stay isolated by site and profile")
  }

  private func dockedDeveloperTools(_ model: DeveloperPageModel) async throws {
    let identity = model.target.tabID.uuidString
    let runtime = engine.runtime
    let receipt = root.appending(path: "\(phase)-docked-simulation.json")
    var samples: [String: [String: Bool]] = [:]
    var check = "built-in DevTools opens while simulations are active"

    func record(failed: Bool) throws {
      var evidence: [String: Any] = [
        "samples": samples, "modelFailure": model.failure != nil, "applying": model.applying,
      ]
      if failed { evidence["failedCheck"] = check }
      try JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys])
        .write(to: receipt, options: .atomic)
    }

    // ClosePage accepts a request before the engine has released its DevTools window.
    func closed(_ stage: String) async -> Bool {
      let open: Bool? = await withCheckedContinuation { continuation in
        runtime.probeDevToolsUIOpen(forTabID: identity) { value in
          continuation.resume(returning: value?.boolValue)
        }
      }
      let detached = runtime.devToolsView(forTabID: identity) == nil
      samples[stage] = [
        "nativeDetached": detached, "engineStateAvailable": open != nil,
        "engineClosed": open == false,
      ]
      return detached && open == false
    }

    // Opening the docked frontend can reset prefers-color-scheme until the model repairs it,
    // so while it is open only the language and reduced motion must hold.
    func retained(_ stage: String, includingDark: Bool = false) async throws -> Bool {
      let state =
        try await model.evaluate(
          """
          ({french:navigator.language==='fr-FR',
            reducedMotion:matchMedia('(prefers-reduced-motion: reduce)').matches,
            dark:matchMedia('(prefers-color-scheme: dark)').matches,
            newYork:Intl.DateTimeFormat().resolvedOptions().timeZone==='America/New_York'})
          """
        ) as? [String: Bool]
      let sample = [
        "french": state?["french"] == true, "reducedMotion": state?["reducedMotion"] == true,
        "dark": state?["dark"] == true, "newYork": state?["newYork"] == true,
        "modelFailure": model.failure != nil, "applying": model.applying,
      ]
      samples[stage, default: [:]].merge(sample) { _, value in value }
      return sample["french"] == true && sample["reducedMotion"] == true
        && (!includingDark || sample["dark"] == true)
    }

    // The frontend's late cleanup can reset an override after the close, and the model then
    // replays it (DeveloperPageModel.observeDock). A sample taken during that replay shows
    // `applying` or the reset value, so a stage passes only on consecutive clean samples
    // (`waitSteady`). A failed replay ends the wait at once.
    func converged(_ stage: String) async throws -> Bool {
      if let failure = model.failure { throw DeveloperModeFailure(failure) }
      let stillClosed = await closed(stage)
      let preserved = try await retained(stage, includingDark: true)
      return stillClosed && preserved && !model.applying && model.failure == nil
    }

    do {
      try expect(engine.openChromiumDeveloperTools(for: model.target), check)
      check = "built-in DevTools stays docked beside the simulated page"
      for _ in 0..<100 {
        if devToolsDocked(beside: identity) { break }
        try await Task.sleep(for: .milliseconds(100))
      }
      try expect(devToolsDocked(beside: identity), check)
      check = "simulation protocol remains usable with docked DevTools open"
      try await settled(model)
      try await wait(check) { try await retained("docked") }
      check = "active simulations survive built-in DevTools initialization"
      try await Task.sleep(for: .seconds(1))
      try await waitSteady(check) {
        if let failure = model.failure { throw DeveloperModeFailure(failure) }
        return try await retained("initialized") && !model.applying && model.failure == nil
      }
      check = "coexisting developer tools keep the probe window offscreen"
      try expect(runtime.window(forID: engine.windowID)?.isVisible == false, check)
      check = "built-in DevTools closes independently"
      try expect(runtime.closeDevTools(forTabID: identity), check)
      check = "native dock detaches and Chromium reports DevTools closed"
      var didClose = false
      for _ in 0..<100 {
        didClose = await closed("closing")
        if didClose { break }
        try await Task.sleep(for: .milliseconds(100))
      }
      try expect(didClose, check)
      check = "closing DevTools reapplies active media overrides"
      try await wait(check) { try await retained("restoring", includingDark: true) }
      check = "closing built-in DevTools preserves active simulations"
      try await waitSteady(check) { try await converged("settled") }
      check = "active simulations survive delayed DevTools cleanup"
      try await Task.sleep(for: .seconds(1))
      try await waitSteady(check) { try await converged("delayed") }
    } catch {
      try? record(failed: true)
      if error is CancellationError { throw error }
      throw InspectorFailure("Failed to verify that \(check) (samples: \(Self.describe(samples)))")
    }
    try record(failed: false)
  }

  private func cpuSimulations(
    _ model: DeveloperPageModel, value: DeveloperSimulation
  ) async throws {
    // Reuse a warmed function and observable checksum so JIT tier changes cannot dominate
    // a single short sample. Bracket each slowdown with unthrottled fixed-work samples.
    _ = try await model.evaluate(
      """
      (()=>{globalThis.__shaarCPUProbe=count=>{
        const start=performance.now();let checksum=0;
        for(let i=0;i<count;i++)checksum+=Math.sqrt(i);
        return {elapsed:performance.now()-start,checksum};
      };for(let i=0;i<10;i++)__shaarCPUProbe(3000000);return true})()
      """)
    func measure(_ count: Int) async throws -> [Double] {
      guard
        let rows = try await model.evaluate(
          "Array.from({length:5},()=>__shaarCPUProbe(\(count)))") as? [[String: Double]],
        rows.count == 5,
        rows.allSatisfy({
          ($0["elapsed"] ?? 0).isFinite && ($0["elapsed"] ?? 0) > 0
            && ($0["checksum"] ?? 0).isFinite && ($0["checksum"] ?? 0) > 0
        })
      else { throw DeveloperModeFailure("CPU benchmark samples are invalid.") }
      return rows.map { $0["elapsed"]! }
    }
    func median(_ samples: [Double]) -> Double { samples.sorted()[samples.count / 2] }
    var count = 3_000_000
    while median(try await measure(count)) < 40 && count < 96_000_000 { count *= 2 }
    var samples: [String: [Double]] = [:]
    for (label, cpu) in [
      ("normalBefore", DeveloperSimulation.CPU.normal), ("four", .four),
      ("normalBetween", .normal), ("six", .six), ("normalAfter", .normal),
    ] {
      var simulation = value
      simulation.cpu = cpu
      model.set(simulation)
      try await settled(model)
      samples[label] = try await measure(count)
      try JSONSerialization.data(
        withJSONObject: ["iterations": count, "milliseconds": samples],
        options: [.prettyPrinted, .sortedKeys]
      ).write(to: root.appending(path: "\(phase)-cpu-timings.json"), options: .atomic)
    }
    _ = try await model.evaluate("delete globalThis.__shaarCPUProbe")
    for (label, cpu, before, after) in [
      ("four", 4, "normalBefore", "normalBetween"),
      ("six", 6, "normalBetween", "normalAfter"),
    ] {
      let normal = median(samples[before]! + samples[after]!)
      try expect(
        median(samples[label]!) > normal * 1.2,
        "\(cpu)× CPU slowdown increases authored loop timing")
    }
  }

  private func bugReport(_ model: DeveloperPageModel) async throws {
    _ = try await model.evaluate(
      "console.error('shaar-report-fixture-error');fetch('/inspector-slow?report='+Math.random(),{headers:{Authorization:'Bearer fixture-report-secret','X-Shaar-Report':'fixture-optional'}}).then(r=>r.text()).then(()=>true)"
    )
    _ = try await model.evaluate(
      "new Promise((resolve,reject)=>{const request=new XMLHttpRequest();request.open('GET','/inspector-slow?xhr='+Math.random());request.setRequestHeader('Authorization','Bearer fixture-xhr-secret');request.onload=()=>resolve(true);request.onerror=()=>reject(Error('XHR fixture failed'));request.send();})"
    )
    try await Task.sleep(for: .milliseconds(200))
    try expect(
      !model.includeSensitiveHeaders, "bug report defaults to sensitive HAR header redaction")
    guard let file = await model.createBugReport() else {
      throw DeveloperModeFailure(model.reportFailure ?? "Bug report export failed.")
    }
    let members = try Self.readZip(file, member: nil)
    for name in ["screenshot.png", "metadata.json", "console.json", "network.har", "README.txt"] {
      try expect(
        String(decoding: members, as: UTF8.self).contains(name),
        "bug report archive includes \(name)")
    }
    let png = try Self.readZip(file, member: "screenshot.png")
    try expect(
      png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
      "report screenshot contains a real page PNG")
    let console = String(decoding: try Self.readZip(file, member: "console.json"), as: UTF8.self)
    let har = String(decoding: try Self.readZip(file, member: "network.har"), as: UTF8.self)
    try expect(
      console.contains("shaar-report-fixture-error"),
      "active page collector preserves console errors")
    try expect(
      har.contains("inspector-slow") && har.lowercased().contains("authorization")
        && har.contains("[redacted]")
        && !har.contains("fixture-optional") && !har.contains("fixture-report-secret")
        && !har.contains("fixture-xhr-secret"),
      "default HAR contains requests with authorization value redacted")
    let metadata = try Self.reportMetadata(file)
    try expect(
      metadata["engineVersion"] as? String == engine.runtime.chromiumVersion
        && metadata["viewport"] != nil && metadata["activeSimulations"] != nil,
      "report includes versions, viewport and simulation metadata")
    try expect(
      engine.downloads.libraryItems(in: model.target.profileID).contains {
        $0.fileURL?.resolvingSymlinksInPath() == file.resolvingSymlinksInPath()
      }, "saved ZIP appears in Library Downloads")
    try expect(
      store.libraryDrawerSection == .downloads,
      "successful export opens the Library Downloads section")
    store.closeLibraryDrawer()
    model.includeSensitiveHeaders = true
    guard let included = await model.createBugReport() else {
      throw DeveloperModeFailure(model.reportFailure ?? "Opted-in export failed.")
    }
    let sensitive = String(
      decoding: try Self.readZip(included, member: "network.har"), as: UTF8.self)
    try expect(
      sensitive.contains("fixture-optional") && sensitive.lowercased().contains("authorization")
        && sensitive.contains("[redacted]") && !sensitive.contains("fixture-report-secret")
        && !sensitive.contains("fixture-xhr-secret"),
      "opt-in includes additional headers while Chromium keeps credentials masked")
    store.closeLibraryDrawer()
    model.includeSensitiveHeaders = false
  }

  static func reportMetadata(_ file: URL) throws -> [String: Any] {
    let data = try readZip(file, member: "metadata.json")
    guard let metadata = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let version = metadata["engineVersion"] as? String, !version.isEmpty,
      let viewport = metadata["viewport"] as? [String: Any],
      metadata["activeSimulations"] is [String: Any],
      metadata["sensitiveHeadersIncluded"] is Bool
    else {
      throw DeveloperModeFailure("Bug report metadata is incomplete.")
    }
    for key in ["width", "height", "devicePixelRatio"] {
      guard let number = viewport[key] as? NSNumber,
        CFGetTypeID(number) != CFBooleanGetTypeID()
      else {
        throw DeveloperModeFailure("Bug report viewport is invalid.")
      }
      let value = number.doubleValue
      guard value.isFinite, value > 0 else {
        throw DeveloperModeFailure("Bug report viewport is invalid.")
      }
    }
    return metadata
  }

  static func readZip(_ file: URL, member: String?) throws -> Data {
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/unzip")
    process.arguments = member.map { ["-p", file.path, $0] } ?? ["-Z", "-1", file.path]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw DeveloperModeFailure("Bug report ZIP member could not be read.")
    }
    return data
  }

  private func settled(_ model: DeveloperPageModel) async throws {
    for _ in 0..<300 {
      if !model.applying {
        if let failure = model.failure { throw DeveloperModeFailure(failure) }
        return
      }
      try await Task.sleep(for: .milliseconds(50))
    }
    throw DeveloperModeFailure("Simulation did not settle.")
  }

  /// While macOS was never asked about this app, an allowed page makes Chromium ask it.
  /// Nobody answers that question in a hidden run, and it stays on the screen afterwards.
  nonisolated static func canSampleLocation(_ status: MacPermissionStatus) -> Bool {
    status != .notDetermined
  }

  private func locationSimulation(_ model: DeveloperPageModel) async throws {
    guard Self.canSampleLocation(await MacPermissionStatusReader.status(of: .location)) else {
      checks.append(Self.locationNotVerifiable)
      return
    }
    let reading = try await sampleGeolocation(model)
    try JSONSerialization.data(withJSONObject: reading ?? [:], options: [.prettyPrinted])
      .write(to: root.appending(path: "\(phase)-geolocation.json"))
    try await expectLocationOverride(reading)
  }

  private static let locationNotVerifiable =
    "location override not verifiable: macOS location access is not authorized on this host"

  /// Chromium does not start `getCurrentPosition`, or its timeout, while the page
  /// is hidden. The sample stays off-screen. A location prompt of the page that still
  /// appears is allowed here; the latitude check is unchanged.
  /// Chromium refuses geolocation, overrides included, while macOS has not authorized
  /// location for this app. Hosts without that authorization (such as CI runners)
  /// cannot verify the override, so record that instead of failing; an authorized
  /// host must deliver the overridden latitude.
  private func expectLocationOverride(_ reading: [String: Any]?) async throws {
    let latitude = reading?["latitude"] as? Double
    let systemDenied = reading?["code"] as? Int == 1
    if latitude == nil, systemDenied,
      await MacPermissionStatusReader.status(of: .location) != .allowed
    {
      checks.append(Self.locationNotVerifiable)
      return
    }
    try expect(
      latitude.map { abs($0 - 37.7749) < 0.001 } == true,
      "location override reaches geolocation API")
  }

  private func sampleGeolocation(_ model: DeveloperPageModel) async throws -> [String: Any]? {
    let profileID = model.target.profileID.uuidString
    let documentOrigin = try await model.evaluate("location.origin") as? String
    var origins: [String] = []
    for origin in [model.target.origin, documentOrigin] {
      guard let origin, !origins.contains(origin) else { continue }
      origins.append(origin)
      try await engine.runtime.setSiteSetting(
        "location", value: "allow", origin: origin, profileID: profileID)
    }
    let tabID = model.target.tabID.uuidString
    engine.runtime.probeSetRendererMetricsVisible(true, forTabID: tabID)
    let flag = GeolocationDoneFlag()
    let evaluation = Task { @MainActor () -> GeolocationReading in
      defer { flag.done = true }
      let value =
        try await model.evaluate(
          "new Promise(async resolve=>{const permission=await navigator.permissions.query({name:'geolocation'});navigator.geolocation.getCurrentPosition(p=>resolve({latitude:p.coords.latitude,permission:permission.state,origin:location.origin}),e=>resolve({error:e.message,code:e.code,permission:permission.state,origin:location.origin}),{timeout:5000})})"
        ) as? [String: Any]
      return GeolocationReading(value)
    }
    do {
      for _ in 0..<60 {
        if let request = store.websitePermissionRequests.first(where: {
          $0.tabID == model.target.tabID && $0.kinds.contains(.location)
        }) {
          store.resolveWebsitePermission(request.id, accepted: true)
        }
        if flag.done { break }
        try await Task.sleep(for: .milliseconds(100))
      }
      let reading = try await evaluation.value
      engine.runtime.probeSetRendererMetricsVisible(false, forTabID: tabID)
      return reading.payload
    } catch {
      evaluation.cancel()
      engine.runtime.probeSetRendererMetricsVisible(false, forTabID: tabID)
      throw error
    }
  }

  private func sampleVisibleMetrics(
    _ model: DeveloperPageModel, inspector: InspectorModel, tabID: String
  ) async throws -> Bool {
    engine.runtime.probeSetRendererMetricsVisible(true, forTabID: tabID)
    do {
      // Ordering the sample can count as recent input. Layout shift ignores the
      // next 500ms, so wait that out before moving the fixture.
      try await Task.sleep(for: .milliseconds(700))
      _ = try await model.evaluate(
        "document.getElementById('shift').style.marginTop='180px'; true")
      try await Task.sleep(for: .milliseconds(150))
      _ = try await model.evaluate(
        "fetch('/inspector-slow?metrics='+Math.random(),{cache:'no-store'}).then(r=>r.text()).then(()=>true)"
      )
      try await Task.sleep(for: .milliseconds(200))
      // Page mode suspend is its own task. Click only after the picking shield
      // no longer covers the button, while the renderer is still shown off-screen.
      try await exposeFixtureButton(inspector)
      let clicked: Bool = await withCheckedContinuation { continuation in
        engine.runtime.inspectorProbePointer(
          inTabID: tabID, selector: "#performance-input", frames: [], click: true, modifiers: 0
        ) { continuation.resume(returning: $0) }
      }
      engine.runtime.probeSetRendererMetricsVisible(false, forTabID: tabID)
      return clicked
    } catch {
      engine.runtime.probeSetRendererMetricsVisible(false, forTabID: tabID)
      throw error
    }
  }

  private func exposeFixtureButton(_ inspector: InspectorModel) async throws {
    try await wait("page mode leaves the fixture button exposed") {
      try await inspector.evaluate(
        """
        (()=>{const api=globalThis.__shaarInspectorV2;if(!api)return false;api.suspend(true);
        const node=document.getElementById('performance-input');if(!node)return false;
        node.scrollIntoView({block:'center',inline:'nearest'});
        const r=node.getBoundingClientRect();
        const hit=document.elementFromPoint(r.x+r.width/2,r.y+r.height/2);
        return hit===node||!!(hit&&node.contains(hit));})()
        """
      ) as? Bool == true
    }
  }

  private func waitForLiveVitals(_ tools: InspectorPageToolsModel, model: DeveloperPageModel)
    async throws
  {
    var last = "no snapshot"
    for _ in 0..<Int(150 * ProbeTimeout.scale) {
      await tools.refresh()
      if let snapshot = model.performanceSnapshot {
        let ready =
          snapshot.lcp != nil && snapshot.inp != nil && (snapshot.cls ?? 0) > 0
          && (snapshot.heapBytes ?? 0) > 0 && snapshot.requests >= 2
          && snapshot.transferredBytes > 0 && tools.cpu != nil
        last =
          "lcp=\(String(describing: snapshot.lcp)) inp=\(String(describing: snapshot.inp)) cls=\(String(describing: snapshot.cls)) heap=\(String(describing: snapshot.heapBytes)) requests=\(snapshot.requests) bytes=\(snapshot.transferredBytes) cpu=\(String(describing: tools.cpu))"
        if ready {
          checks.append("live LCP, CLS, INP, heap and transfer values arrive")
          return
        }
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw InspectorFailure(
      "Timed out: live LCP, CLS, INP, heap and transfer values arrive (\(last))")
  }

  private func performance(_ inspector: InspectorModel, tools: InspectorPageToolsModel) async throws
  {
    tools.tool = .vitals
    let model = tools.developer
    await tools.refresh()
    try await settled(model)
    try await model.refreshPerformance()
    // Chromium records LCP and layout shift only while the renderer is visible.
    // The sample window stays off-screen, at alpha 0, and does not become key.
    try await Task.sleep(for: .milliseconds(650))
    let tabID = model.target.tabID.uuidString
    let clicked = try await sampleVisibleMetrics(model, inspector: inspector, tabID: tabID)
    try expect(clicked, "trusted page input works while element picking is suspended")
    let clicks = try await model.evaluate("window.clicked")
    let clickCount =
      (clicks as? Int) ?? (clicks as? Double).map(Int.init) ?? (clicks as? NSNumber)?.intValue
    try expect(clickCount == 1, "Page mode does not intercept the page button")
    try await waitForLiveVitals(tools, model: model)
    try await capture(inspector, feature: "vitals")
    let origin = model.performanceSnapshot?.timeOrigin
    let generation = model.documentGeneration
    store.reloadCurrentPage()
    try await wait("navigation resets page diagnostics") {
      model.documentGeneration > generation
        && self.engine.pages[model.target.tabID]?.loading == false
    }
    try await wait("document-start collector records the next navigation") {
      await tools.refresh()
      return tools.console.contains { $0.message.contains("page-tools-document-start") }
    }
    try await wait("new navigation gets fresh performance observers") {
      await tools.refresh()
      return model.performanceSnapshot?.timeOrigin != nil
        && model.performanceSnapshot?.timeOrigin != origin
    }
    try expect(
      model.performanceSnapshot?.cls == 0 && model.performanceSnapshot?.inp == nil,
      "navigation clears old shifts and interactions")
  }

  private func storage(_ tools: InspectorPageToolsModel) async throws {
    tools.tool = .storage
    tools.storageArea = "local"
    try await tools.loadStorage()
    try expect(
      tools.storage.contains { $0.key == "inspector-key" && $0.preview == "original" },
      "local storage lists current-origin values")
    await tools.writeStorage(key: "inspector-key", value: "edited")
    try expect(
      try await tools.storageValue(key: "inspector-key") == "edited",
      "local storage editor saves full values")
    await tools.writeStorage(key: "temporary", value: "remove")
    await tools.writeStorage(key: "temporary", value: nil)
    try expect(
      !tools.storage.contains { $0.key == "temporary" }, "local storage editor deletes entries")
    tools.storageArea = "session"
    try await tools.loadStorage()
    await tools.writeStorage(key: "session-key", value: "session-edited")
    try expect(
      try await tools.storageValue(key: "session-key") == "session-edited",
      "session storage editor saves to the selected document")
    tools.storageArea = "cookies"
    try await tools.loadStorage()
    guard let original = tools.cookies.first(where: { $0.name == "inspector-http-only" }) else {
      throw InspectorFailure("HttpOnly fixture cookie missing.")
    }
    try expect(
      original.raw["httpOnly"] as? Bool == true,
      "cookie inspector reads HttpOnly values through Chromium")
    await tools.writeCookie(original, name: original.name, value: "cookie-edited")
    try expect(
      tools.cookies.contains {
        $0.name == original.name && $0.value == "cookie-edited"
          && $0.raw["httpOnly"] as? Bool == true && $0.path == original.path
      }, "cookie editor preserves HttpOnly, domain and path")
    await tools.writeCookie(nil, name: "inspector-new-cookie", value: "created")
    guard let created = tools.cookies.first(where: { $0.name == "inspector-new-cookie" }) else {
      throw InspectorFailure(tools.failure ?? "New cookie missing.")
    }
    await tools.deleteCookie(created)
    try expect(
      !tools.cookies.contains { $0.name == created.name }, "cookie editor deletes the exact cookie")
  }

  private func capture(_ inspector: InspectorModel, feature: String) async throws {
    for (name, scheme) in [("light", ColorScheme.light), ("dark", .dark)] {
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 320, height: 960), styleMask: [], backing: .buffered,
        defer: false)
      window.isReleasedWhenClosed = false
      window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
      let host = NSHostingView(
        rootView: InspectorPanel(model: inspector).frame(width: 320, height: 960).environment(
          \.colorScheme, scheme))
      window.contentView = host
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(100))
      guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
        throw InspectorFailure("Page tools could not render.")
      }
      host.cacheDisplay(in: host.bounds, to: bitmap)
      guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw InspectorFailure("Page tools PNG missing.")
      }
      try png.write(to: root.appending(path: "\(phase)-page-tools-\(feature)-\(name).png"))
      try expect(!window.isVisible, "page tools \(feature) capture stays offscreen")
      window.contentView = nil
      window.close()
    }
  }
  /// The pinned engine parents the frontend and the page as siblings. The
  /// frontend covers the container and the page is cropped beside it.
  private func devToolsDocked(beside identity: String) -> Bool {
    let runtime = engine.runtime
    guard let page = runtime.view(forTabID: identity), let container = page.superview,
      let tools = runtime.devToolsView(forTabID: identity),
      tools.superview === container, page.superview === container,
      tools.frame.width > 0, tools.frame.height > 0, page.frame.width > 0, page.frame.height > 0
    else { return false }
    let bounds = container.bounds
    let tolerance = bounds.insetBy(dx: -1, dy: -1)
    let toolsCoverContainer =
      abs(tools.frame.width - bounds.width) <= 1
      && abs(tools.frame.height - bounds.height) <= 1
    return tolerance.contains(tools.frame) && tolerance.contains(page.frame) && toolsCoverContainer
      && page.frame.width + 1 < bounds.width && container.subviews.last === page
  }

  /// Stable one-line form of the recorded stage samples, so a failed run explains itself.
  private static func describe(_ samples: [String: [String: Bool]]) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: samples, options: [.sortedKeys]),
      let text = String(data: data, encoding: .utf8)
    else { return "unavailable" }
    return text
  }

  private func expect(_ condition: Bool, _ message: String) throws {
    guard condition else { throw InspectorFailure(message) }
    checks.append(message)
  }
  private func wait(_ message: String, _ condition: () async throws -> Bool) async throws {
    for _ in 0..<Int(150 * ProbeTimeout.scale) {
      if try await condition() {
        checks.append(message)
        return
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw InspectorFailure("Timed out: \(message)")
  }
  /// Passes once `condition` holds on `count` consecutive samples `interval` apart. After a
  /// DevTools close the model runs four media checks 500 ms apart (DeveloperPageModel
  /// `postCloseChecks`), so five clean samples span every check that could still reset an
  /// override. Errors thrown by `condition` end the wait at once.
  private func waitSteady(
    _ message: String, samples count: Int = 5, interval: Duration = .milliseconds(500),
    _ condition: () async throws -> Bool
  ) async throws {
    let deadline = ContinuousClock.now + .seconds(15 * ProbeTimeout.scale)
    var streak = 0
    while ContinuousClock.now < deadline {
      streak = ProbeStability.nextSampleCount(streak, matches: try await condition())
      if streak >= count {
        checks.append(message)
        return
      }
      try await Task.sleep(for: interval)
    }
    throw InspectorFailure("Timed out: \(message)")
  }
  func report(error: Error?) throws {
    try InspectorProbe.reportData(checks: checks, error: error).write(
      to: root.appending(path: "\(phase)-page-tools-report.json"))
  }
}

private final class GeolocationDoneFlag: @unchecked Sendable {
  var done = false
}

struct GeolocationReading: Sendable {
  var latitude: Double?
  var permission: String?
  var message: String?
  var code: Int?
  var origin: String?

  init(_ value: [String: Any]?) {
    if let number = value?["latitude"] as? NSNumber,
      CFGetTypeID(number) != CFBooleanGetTypeID()
    {
      latitude = number.doubleValue
    }
    permission = value?["permission"] as? String
    message = value?["error"] as? String
    if let number = value?["code"] as? NSNumber,
      CFGetTypeID(number) != CFBooleanGetTypeID()
    {
      code = number.intValue
    }
    origin = value?["origin"] as? String
  }

  var payload: [String: Any] {
    var result: [String: Any] = [:]
    if let latitude { result["latitude"] = latitude }
    if let permission { result["permission"] = permission }
    if let message { result["error"] = message }
    if let code { result["code"] = code }
    if let origin { result["origin"] = origin }
    return result
  }
}
