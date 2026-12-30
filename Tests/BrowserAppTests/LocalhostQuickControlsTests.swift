// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import JavaScriptCore
import SwiftUI
import Synchronization
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct LocalhostQuickControlsTests {
  typealias Personas = LocalhostPersonaStore

  @Test func legacyDarkModeMigratesWithoutOverridingExplicitAppearance() throws {
    func decode(_ text: String) throws -> DeveloperSimulation {
      try JSONDecoder().decode(DeveloperSimulation.self, from: Data(text.utf8))
    }
    let legacy = try decode(#"{"darkMode":true,"device":"phone"}"#)
    #expect(legacy.colorScheme == .dark && legacy.device == .phone)
    #expect(!legacy.disableCache)
    #expect(try decode(#"{"darkMode":false}"#) == DeveloperSimulation())
    let light = try decode(#"{"darkMode":true,"colorScheme":"light","disableCache":true}"#)
    #expect(light.colorScheme == .light && light.disableCache)
    let json = String(decoding: try JSONEncoder().encode(light), as: UTF8.self)
    #expect(!json.contains("darkMode"))
    #expect(try decode(json) == light)
  }

  @Test func touchCacheAndLanguageCommands() throws {
    for device in DeveloperSimulation.Device.allCases {
      let simulation = DeveloperSimulation(
        device: device, network: .fast4G, colorScheme: .light, disableCache: true)
      let commands = Dictionary(uniqueKeysWithValues: simulation.commands(userAgent: "fixture"))
      #expect(
        commands["Emulation.setTouchEmulationEnabled"]?["enabled"] as? Bool == (device != .desktop))
      #expect(commands["Network.setCacheDisabled"]?["cacheDisabled"] as? Bool == true)
      #expect(commands["Emulation.setUserAgentOverride"] == nil)
      let network = try #require(commands["Network.emulateNetworkConditions"])
      #expect((network["downloadThroughput"] as? Int ?? 0) > 0)
      let media = commands["Emulation.setEmulatedMedia"]?["features"] as? [[String: String]]
      #expect(media?.first?["value"] == "light")
    }
  }

  @Test func offlineResetNeverNeedsPageJavaScript() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let model = fixture.model
    let runtime = fixture.runtime
    runtime.allowScripts = false
    model.set(
      DeveloperSimulation(device: .phone, network: .offline, colorScheme: .dark, disableCache: true)
    )
    try #require(await eventually { !model.applying })
    #expect(model.failure == nil)
    model.set(DeveloperSimulation())
    try #require(await eventually { !model.applying })
    #expect(model.failure == nil && !model.hasActiveSimulation)
    #expect(runtime.params["Runtime.evaluate"] == nil)
    #expect(runtime.params["Emulation.setUserAgentOverride"] == nil)
    #expect(runtime.params["Network.emulateNetworkConditions"]?["offline"] as? Bool == false)
    #expect(runtime.params["Emulation.setTouchEmulationEnabled"]?["enabled"] as? Bool == false)
    #expect(runtime.params["Network.setCacheDisabled"]?["cacheDisabled"] as? Bool == false)

    runtime.allowScripts = true
    model.set(DeveloperSimulation(language: .hebrew))
    try #require(await eventually { !model.applying })
    #expect(
      runtime.params["Emulation.setUserAgentOverride"]?["acceptLanguage"] as? String == "he-IL")
    runtime.allowScripts = false
    model.set(DeveloperSimulation())
    try #require(await eventually { !model.applying })
    #expect(model.failure == nil)
    #expect(runtime.params["Emulation.setUserAgentOverride"]?["userAgent"] as? String == "fixture")
    #expect(runtime.params["Emulation.setUserAgentOverride"]?["acceptLanguage"] == nil)
  }

  @Test func mediaMonitorSleepsOnlyDuringDockTransitionsOrWhileOpen() async throws {
    let fixture = try Fixture(mediaCheckInterval: .milliseconds(5))
    defer { fixture.close() }
    fixture.model.set(DeveloperSimulation(colorScheme: .light))
    try #require(await eventually { !fixture.model.applying })
    let idle = fixture.runtime.dockQueries
    try await Task.sleep(for: .milliseconds(50))
    #expect(fixture.runtime.dockQueries == idle)
    fixture.model.developerToolsOpening()
    try #require(await eventually { fixture.runtime.dockQueries >= idle + 5 })
    let afterTransition = fixture.runtime.dockQueries
    try await Task.sleep(for: .milliseconds(50))
    #expect(fixture.runtime.dockQueries == afterTransition)
  }

  @Test func rejectsPrivateAndNonLocalOrigins() throws {
    for address in [
      "https://localhost.example", "https://example.test", "http://192.168.1.3:3000",
      "https://localhost@evil.example", "file://localhost/tmp", "https://example.org",
    ] {
      #expect(Personas.Scope(target: try target(address), isPrivate: false) == nil)
    }
    let local = try target("http://localhost:3000")
    #expect(Personas.Scope(target: local, isPrivate: true) == nil)
    #expect(Personas.Scope(target: local, isPrivate: false) != nil)
  }

  @Test func personaRoundTripIsPrivateToItsOriginAndProfile() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let fixture = try Fixture()
    defer { fixture.close() }
    let model = fixture.model
    let scope = try #require(Personas.Scope(target: model.target, isPrivate: false))
    let saved = try await scope.capture(from: model)
    #expect(saved.storage.local == ["theme": "dark"])
    #expect(saved.storage.session == ["state": "one"])
    let store = Personas(root: root)
    let persona = try await store.save(saved, named: "First", in: scope)
    let second = try await store.save(.init(), named: "Second", in: scope)
    let url = await store.fileURL(for: scope)
    #expect(
      url.path.hasSuffix("/Profiles/\(model.target.profileID)/DevPersonas/\(url.lastPathComponent)")
    )
    #expect(url.deletingPathExtension().lastPathComponent.count == 64)
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    #expect(attributes[.posixPermissions] as? Int == 0o600)
    let reopened = Personas(root: root)
    let snapshot = try await reopened.snapshot(persona, in: scope)
    #expect(snapshot == saved)
    let otherProfile = try target(model.target.url.absoluteString)
    let otherOrigin = try target("http://app.localhost:8080", profile: model.target.profileID)
    for page in [otherProfile, otherOrigin] {
      let other = try #require(Personas.Scope(target: page, isPrivate: false))
      #expect(try await reopened.personas(in: other).isEmpty)
    }
    try await scope.restore(snapshot, on: model)
    let runtime = fixture.runtime
    #expect(runtime.deleted.count == 2 && runtime.written.count == 2)
    #expect(runtime.written.first?["domain"] == nil)
    #expect(runtime.written.first?["url"] as? String == scope.origin)
    #expect(runtime.written.first?["httpOnly"] as? Bool == true)
    #expect(runtime.written.last?["domain"] as? String == ".app.localhost")
    #expect(runtime.reloaded == [.normal])
    try await scope.restore(.init(), on: model)
    #expect(runtime.deleted.count == 4 && runtime.written.count == 2)
    #expect(runtime.reloaded == [.normal, .normal])
    try await reopened.delete(persona, in: scope)
    #expect(try await reopened.personas(in: scope) == [second])
    try await reopened.delete(second, in: scope)
    #expect(!FileManager.default.fileExists(atPath: url.path))
  }

  @Test func originGuardPrecedesCookieChangesAndNukeOnlyClearsCaches() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let scope = try #require(Personas.Scope(target: fixture.model.target, isPrivate: false))
    fixture.runtime.matchesOrigin = false
    await #expect(throws: Personas.Failure.self) {
      try await scope.restore(.init(), on: fixture.model)
    }
    #expect(fixture.runtime.deleted.isEmpty && fixture.runtime.reloaded.isEmpty)
    fixture.runtime.matchesOrigin = true
    try await fixture.model.nukeServiceWorkerAndHardReload()
    let params = try #require(fixture.runtime.params["Runtime.evaluate"])
    let script = try #require(params["expression"] as? String)
    #expect(params["awaitPromise"] as? Bool == true)
    #expect(script.contains("unregister()") && script.contains("caches.delete"))
    #expect(!script.contains("localStorage") && !script.contains("indexedDB"))
    #expect(fixture.runtime.reloaded == [.bypassingCache])
  }

  @Test func switchPreservesEncodedRouteAndIsProfileScoped() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "preferences.json")
    let page = try target("http://localhost:3000/a%2Fb?x=1&x=%23+%2B#tab%201")
    var group = try #require(LocalhostEnvironmentGroup(localURL: page.url))
    for invalid in ["https://user:pass@example.test", "https://example.test/path", "file:///tmp"] {
      let accepted = group.set(invalid, for: .prod)
      #expect(!accepted)
    }
    let accepted = group.set("https://example.test:8443/", for: .prod)
    #expect(accepted)
    let origin = try #require(group[.prod])
    let destination = try #require(URL(string: origin))
    let switched = try #require(
      LocalhostEnvironmentGroup.switchOrigin(of: page.url, to: destination))
    #expect(switched.absoluteString == "https://example.test:8443/a%2Fb?x=1&x=%23+%2B#tab%201")
    let store = BrowserPreferencesStore(fileURL: file)
    #expect(store.saveEnvironmentGroup(group, for: page.profileID))
    let reopened = BrowserPreferencesStore(fileURL: file)
    #expect(reopened.environmentGroup(for: page) == group)
    let remote = try target(switched.absoluteString, profile: page.profileID)
    #expect(reopened.environmentGroup(for: remote) == group)
    #expect(reopened.environmentGroup(for: try target(page.url.absoluteString)) == nil)
    try reopened.removeProfile(page.profileID)
    #expect(reopened.environmentGroup(for: page) == nil)
  }

  @Test func popoverFitsAtToolbarWidthInBothDirections() throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let popover = LocalhostStudioPopover(
      engine: fixture.engine, store: fixture.store, model: fixture.model,
      target: fixture.model.target,
      servers: [LocalhostServer(port: 3000), LocalhostServer(port: 5173, scheme: "https")],
      reportSiteActionFailure: {})
    for direction in [LayoutDirection.leftToRight, .rightToLeft] {
      let view = popover.environment(\.layoutDirection, direction).background(Color.white)
      let size = NSHostingView(rootView: view).fittingSize
      #expect(size.width == 320 && size.height > 250)
      let data = try VisualCapture.pngOffscreen(view, size: size)
      #expect(data.count > 512)
      if let directory = ProcessInfo.processInfo.environment["SHAAR_QUICK_CAPTURE"] {
        let file = direction == .leftToRight ? "quick-ltr.png" : "quick-rtl.png"
        try data.write(to: URL(filePath: directory).appending(path: file))
      }
    }
  }

  @Test func tallPopoverScrollsWhenConstrainedToLowHeight() throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let popover = LocalhostStudioPopover(
      engine: fixture.engine, store: fixture.store, model: fixture.model,
      target: fixture.model.target,
      servers: [LocalhostServer(port: 3000), LocalhostServer(port: 5173, scheme: "https")],
      maxHeight: 280,
      reportSiteActionFailure: {})
    let page = UnseenPage(popover.background(Color.white), size: NSSize(width: 320, height: 280))
    defer { page.close() }
    func findScrollView(in view: NSView) -> NSScrollView? {
      if let scroll = view as? NSScrollView,
        scroll.hasVerticalScroller
          || (scroll.documentView?.frame.height ?? 0) > scroll.contentView.bounds.height
      {
        return scroll
      }
      return view.subviews.lazy.compactMap(findScrollView(in:)).first
    }
    let scroll = try #require(findScrollView(in: page.host), "Popover must scroll vertically")
    let docHeight = try #require(scroll.documentView).frame.height
    #expect(docHeight > scroll.contentView.bounds.height)
  }

  @Test func editOriginsAndSaveStateSurvivePopoverGrowthAcrossMaxHeight() throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let basePopover = LocalhostStudioPopover(
      engine: fixture.engine, store: fixture.store, model: fixture.model,
      target: fixture.model.target,
      servers: [LocalhostServer(port: 3000)],
      reportSiteActionFailure: {})
    let baseHeight = NSHostingView(rootView: basePopover).fittingSize.height
    let constrainedHeight = baseHeight + 10
    let popover = LocalhostStudioPopover(
      engine: fixture.engine, store: fixture.store, model: fixture.model,
      target: fixture.model.target,
      servers: [LocalhostServer(port: 3000)],
      maxHeight: constrainedHeight,
      reportSiteActionFailure: {})
    let page = UnseenPage(
      popover.background(Color.white), size: NSSize(width: 320, height: constrainedHeight))
    defer { page.close() }

    page.press(try #require(page.element("dev.saveState"))) {
      page.element("dev.personaName") != nil
    }
    page.type("Admin")
    #expect(page.element("dev.personaName")?.value as? String == "Admin")

    page.press(try #require(page.button(InspectorToolsL10n.string("Preview")))) {
      page.element("dev.originAddress") != nil
    }
    func textFields(in view: NSView) -> [NSTextField] {
      let own = (view as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? []
      return own + view.subviews.flatMap(textFields(in:))
    }
    let originField = try #require(
      textFields(in: page.host).first { $0.stringValue != "Admin" })
    if originField.currentEditor() == nil { originField.window?.makeFirstResponder(originField) }
    if let editor = originField.currentEditor() as? NSTextView {
      editor.selectAll(nil)
      editor.insertText("https://preview.example", replacementRange: editor.selectedRange())
      page.settle()
    }
    #expect(page.element("dev.personaName")?.value as? String == "Admin")
    #expect(page.element("dev.originAddress")?.value as? String == "https://preview.example")
  }

  @Test func storageClearWaitsForAllRequestsAndReportsFailure() throws {
    let context = try #require(JSContext())
    let script = BrowserEngine.pageStorageScript(origin: "http://localhost")
    context.evaluateScript(
      """
      const location = {origin: 'http://other'}, window = globalThis;
      let log = [], request, finished;
      const timers = new Map();
      function setTimeout(callback, delay) { timers.set(delay, callback); return delay; }
      function clearTimeout(id) { timers.delete(id); }
      const localStorage = {clear() { log.push('local'); }};
      const sessionStorage = {clear() { log.push('session'); }};
      const indexedDB = {
        async databases() { return [{name: 'db'}]; },
        deleteDatabase(name) { log.push(name); return request = {}; }
      };
      window.caches = {async keys() {return ['cache'];}, async delete(key) {log.push(key); return true;}};
      const navigator = { serviceWorker: {async getRegistrations() {
        return [{async unregister() {log.push('sw'); return true;}}];
      }}};
      """)
    #expect(context.evaluateScript(script)?.toBool() == false)
    #expect(context.evaluateScript("log.length")?.toInt32() == 0)
    context.evaluateScript("location.origin = 'http://localhost'")
    for (completion, success) in [
      ("request.onsuccess()", true),
      ("request.onerror()", false),
      ("request.onblocked(); timers.get(250)()", false),
      ("request.onblocked(); request.onsuccess()", true),
      ("timers.get(2000)()", false),
    ] {
      context.evaluateScript("log = []; finished = undefined; (\(script)).then(v => finished = v)")
      #expect(context.exception == nil)
      #expect(
        context.evaluateScript("log.sort().join(',')")?.toString() == "cache,db,local,session,sw")
      #expect(context.evaluateScript("finished")?.isUndefined == true)
      context.evaluateScript(completion)
      #expect(context.exception == nil)
      #expect(context.evaluateScript("timers.size")?.toInt32() == 0)
      #expect(context.evaluateScript("finished")?.isBoolean == true)
      #expect(context.evaluateScript("finished")?.toBool() == success)
    }
  }

  private func target(_ address: String, profile: UUID = UUID()) throws -> SiteControlTarget {
    SiteControlTarget(tabID: UUID(), profileID: profile, url: try #require(URL(string: address)))
  }
}

@MainActor
private struct Fixture {
  let store: BrowserStore
  let engine: BrowserEngine
  let model: DeveloperPageModel
  let runtime: QuickControlsRuntime

  init(mediaCheckInterval: Duration = .milliseconds(500)) throws {
    let runtime = QuickControlsRuntime()
    self.runtime = runtime
    let store = BrowserStore()
    self.store = store
    store.perform(.open(try #require(URL(string: "http://app.localhost:3000/path"))))
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "quick-controls", store: store)
    self.engine = engine
    engine.liveTabs.insert(tab.id)
    store.onReloadPage = { _, _, mode in
      runtime.reloaded.append(mode)
      return true
    }
    model = DeveloperPageModel(
      target: try #require(engine.siteControlTarget), engine: engine,
      mediaCheckInterval: mediaCheckInterval)
  }

  func close() {
    model.close()
    engine.suspensionTask?.cancel()
  }
}

@MainActor
private final class QuickControlsRuntime: ARCChromiumRuntime {
  var params: [String: [AnyHashable: Any]] = [:]
  var written: [[AnyHashable: Any]] = []
  var deleted: [[AnyHashable: Any]] = []
  var reloaded: [PageReloadMode] = []
  var allowScripts = true
  var matchesOrigin = true

  override var isQuitting: Bool { false }
  override func windowID(forTabID tabID: String) -> String? { "quick-controls" }
  private let dockQueryCount = Mutex(0)
  var dockQueries: Int { dockQueryCount.withLock { $0 } }
  override func devToolsView(forTabID tabID: String) -> NSView? {
    dockQueryCount.withLock { $0 += 1 }
    return nil
  }
  override func beginDeveloperSession(
    forTabID tabID: String, profileID: String, windowID: String
  ) -> Bool { true }
  override func endDeveloperSession(forTabID tabID: String, profileID: String, windowID: String) {}

  override func developerCall(
    _ method: String, params: [AnyHashable: Any], tabID: String, profileID: String,
    windowID: String,
    completion: @escaping @MainActor @Sendable ([String: Any]?, (any Error)?) -> Void
  ) {
    self.params[method] = params
    switch method {
    case "Runtime.evaluate":
      guard allowScripts else { return completion(nil, CocoaError(.featureUnsupported)) }
      let expression = params["expression"] as? String ?? ""
      let value: Any
      if expression == "navigator.userAgent" {
        value = "fixture"
      } else if expression.contains("JSON.stringify") {
        value = #"{"local":{"theme":"dark"},"session":{"state":"one"}}"#
      } else {
        value = matchesOrigin
      }
      completion(["result": ["value": value]], nil)
    case "Network.getCookies":
      let cookies: [[String: Any]] = ["app.localhost", ".app.localhost"].map { domain in
        [
          "name": "id", "value": "fixture", "domain": domain, "path": "/", "httpOnly": true,
          "secure": false,
        ]
      }
      completion(["cookies": cookies], nil)
    case "Network.setCookie":
      written.append(params)
      completion(["success": true], nil)
    case "Network.deleteCookies":
      deleted.append(params)
      completion([:], nil)
    default: completion([:], nil)
    }
  }
}
