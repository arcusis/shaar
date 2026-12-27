// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct InspectorWiringTests {
  @Test func viewportFollowsTheInspectedTabAndRejectsUnavailableTargets() throws {
    let store = BrowserStore(session: .fresh())
    store.perform(.open(try #require(URL(string: "https://example.test/one"))))
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let profile = try #require(store.session.profileID(forTabID: tab.id))
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: WiringRuntime()), windowID: "workbench",
      store: store, presentsNativePanels: false)
    defer { engine.suspensionTask?.cancel() }
    let inspector = InspectorModel(
      target: .init(tabID: tab.id, profileID: profile, url: tab.url), engine: engine)
    #expect(inspector.viewportTarget == nil)
    inspector.open()
    inspector.endPoll()
    defer { inspector.close() }
    let target = TabPanelLeaseCenter.Target(
      tabID: tab.id.uuidString, profileID: profile.uuidString, windowID: engine.windowID)
    #expect(inspector.viewportTarget == target)
    inspector.documentChanged(url: try #require(URL(string: "https://example.test/two")))
    #expect(inspector.viewportTarget == target)
    inspector.documentChanged(url: try #require(URL(string: "about:blank")))
    #expect(inspector.viewportTarget == nil)
    let stale = InspectorModel(
      target: .init(tabID: tab.id, profileID: UUID(), url: tab.url), engine: engine)
    stale.open()
    defer { stale.close() }
    #expect(stale.viewportTarget == nil)
  }

  @Test func vitalsAndSimulationsShareRenderingControlsUntilTheToolChanges() async throws {
    let app = NSApplication.shared
    let previous = app.keyWindow
    let target = SiteControlTarget(
      tabID: UUID(), profileID: UUID(), url: try #require(URL(string: "https://example.test")))
    let inspector = InspectorModel(target: target, engine: nil)
    let developer = DeveloperPageModel(target: target, engine: nil)
    let tools = InspectorPageToolsModel(inspector: inspector, developer: developer)
    tools.tool = .vitals
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 320, height: 780), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer {
      window.contentView = nil
      window.close()
      developer.close()
      #expect(app.keyWindow === previous)
    }
    let host = NSHostingView(
      rootView: InspectorPageToolsView(inspector: inspector, model: tools)
        .frame(width: 320, height: 780))
    window.contentView = host
    func layout() {
      host.layoutSubtreeIfNeeded()
      host.displayIfNeeded()
    }
    layout()
    try #require(
      await eventually {
        layout()
        return developer.vitals.active
      })
    developer.vitals.set(.paint, enabled: true)
    tools.tool = .simulations
    host.layoutSubtreeIfNeeded()
    #expect(developer.vitals.overlays == [.paint])
    tools.tool = .report
    try #require(
      await eventually {
        layout()
        return !developer.vitals.active
      })
    #expect(developer.vitals.overlays.isEmpty)
    #expect(!window.isVisible)
  }

  @Test func developerShortcutsHaveExactlyOneOwner() throws {
    let commands: [BrowserMenuCommand] = [
      .developerTools, .chromiumDeveloperTools, .inspector, .inspectorCopy,
      .inspectorAgentCopy, .inspectorSource,
    ]
    for command in commands {
      let keys = try #require(ShortcutCatalog.displayKeys(for: command))
      #expect(
        BrowserMenuCommand.allCases.filter { ShortcutCatalog.displayKeys(for: $0) == keys } == [
          command
        ])
    }
  }
}

@MainActor
private final class WiringRuntime: ARCChromiumRuntime {
  override func endInspector(forTabID tabID: String) {}
  override func devToolsView(forTabID tabID: String) -> NSView? { nil }
  override func endDeveloperSession(forTabID tabID: String, profileID: String, windowID: String) {}
}
