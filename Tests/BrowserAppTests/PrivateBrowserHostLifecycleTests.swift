// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

@MainActor
private final class SilentPrivateTestWindow: NSWindow {
  var simulatedVisible = false
  var simulatedMiniaturized = false
  var makeKeyCalls = 0
  var deminiaturizeCalls = 0

  override var isVisible: Bool { simulatedVisible }
  override var isMiniaturized: Bool { simulatedMiniaturized }

  override func makeKeyAndOrderFront(_ sender: Any?) {
    makeKeyCalls += 1
    simulatedVisible = true
  }

  override func deminiaturize(_ sender: Any?) {
    deminiaturizeCalls += 1
    simulatedMiniaturized = false
  }
}

@MainActor
private final class PrivateHostLifecycleRuntime: ARCChromiumRuntime {
  nonisolated(unsafe) var windows: [String: NSWindow] = [:]
  nonisolated(unsafe) var containers: [String: NSView] = [:]
  nonisolated(unsafe) var createdContexts: [String] = []
  nonisolated(unsafe) var releasedContexts: [String] = []
  nonisolated(unsafe) var openedPrivateTabs: [[String]] = []
  nonisolated(unsafe) var selectedPrivateTabs: [[String]] = []
  var holdsContextCreation = false
  var contextCompletion: (@MainActor @Sendable (Bool, Error?) -> Void)?
  nonisolated(unsafe) var failedWindowCreations = 0
  nonisolated(unsafe) var failedContextReleases = 0
  nonisolated(unsafe) var missingPrivateWindow = false
  nonisolated(unsafe) var fullscreenExits: [[String]] = []
  nonisolated(unsafe) var scriptedExits = 0
  nonisolated(unsafe) var useSilentWindows = false

  override func exitFullscreen(
    forPrivateTabID tabID: String, windowID: String, contextID: String
  ) -> Bool {
    fullscreenExits.append([contextID, windowID, tabID])
    return false
  }

  override func evaluate(
    inPrivateTabID tabID: String, windowID: String, contextID: String, script: String,
    completion: @escaping @MainActor @Sendable (String?) -> Void
  ) {
    if script.contains("document.exitFullscreen()") { scriptedExits += 1 }
    MainActor.assumeIsolated { completion(nil) }
  }

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {}

  override func createWindowID(_ windowID: String) throws {
    try createPrivateWindowID(windowID, contextID: "", tabID: "", url: "about:blank")
  }

  override func isWindowOpenID(_ windowID: String) -> Bool { windows[windowID] != nil }
  override func window(forID windowID: String) -> NSWindow? { windows[windowID] }
  override func hostView(forWindowID windowID: String) -> NSView? { containers[windowID] }

  override func createPrivateContextID(
    _ contextID: String, sourceProfileID: String,
    completion: @escaping @MainActor @Sendable (Bool, Error?) -> Void
  ) {
    createdContexts.append(contextID)
    if holdsContextCreation {
      contextCompletion = completion
    } else {
      completion(true, nil)
    }
  }

  override func createPrivateWindowID(
    _ windowID: String, contextID: String, tabID: String, url: String
  ) throws {
    if failedWindowCreations > 0 {
      failedWindowCreations -= 1
      throw NSError(domain: "PrivateHostLifecycleRuntime", code: 1)
    }
    let useSilent = useSilentWindows
    let window: NSWindow = MainActor.assumeIsolated {
      if useSilent {
        return SilentPrivateTestWindow(
          contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
          styleMask: [.titled, .closable], backing: .buffered, defer: false)
      }
      return NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
        styleMask: [.titled, .closable], backing: .buffered, defer: false)
    }
    let container = MainActor.assumeIsolated {
      NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    }
    windows[windowID] = window
    containers[windowID] = container
  }

  override func window(forPrivateWindowID windowID: String, contextID: String) -> NSWindow? {
    if missingPrivateWindow { return nil }
    return windows[windowID]
  }

  override func hostView(forPrivateWindowID windowID: String, contextID: String) -> NSView? {
    containers[windowID]
  }

  override func openPrivateTabID(
    _ tabID: String, windowID: String, contextID: String, url: String
  ) throws {
    openedPrivateTabs.append([contextID, windowID, tabID])
  }

  override func selectPrivateTabID(_ tabID: String, windowID: String, contextID: String) -> Bool {
    selectedPrivateTabs.append([contextID, windowID, tabID])
    return true
  }

  override func closePrivateWindowID(
    _ windowID: String, contextID: String, completion: @escaping @MainActor @Sendable (Bool) -> Void
  ) {
    windows.removeValue(forKey: windowID)
    containers.removeValue(forKey: windowID)
    completion(false)
  }

  override func releasePrivateContextID(_ contextID: String) -> Bool {
    releasedContexts.append(contextID)
    if failedContextReleases > 0 {
      failedContextReleases -= 1
      return false
    }
    return true
  }
}

@Suite @MainActor
struct PrivateBrowserHostLifecycleTests {
  @Test func privateDocumentCommitsStayBoundToTheirWindowContextAndTab() throws {
    let runtime = PrivateHostLifecycleRuntime()
    let profile = UUID().uuidString
    let host = PrivateBrowserHost(
      runtime: runtime, presentsWindows: false, sourceProfileID: { profile })
    host.installCallbacks()
    defer { host.detach() }
    try host.openWindow()
    let owner = try #require(host.ownedWindows.first)
    let tab = try #require(owner.store.session.selectedPage?.tab.id)
    let commit = try #require(runtime.onPrivateDocumentCommitted)
    owner.page.tabChanged(
      tab, url: "https://example.org", title: "Page", loading: false, back: false, forward: false)
    commit(owner.contextID, owner.windowID, tab.uuidString, false)
    let document = try #require(owner.page.pages[tab]?.documentID)
    commit(UUID().uuidString, owner.windowID, tab.uuidString, false)
    commit(owner.contextID, UUID().uuidString, tab.uuidString, false)
    commit(owner.contextID, owner.windowID, UUID().uuidString, false)
    commit(owner.contextID, owner.windowID, tab.uuidString, true)
    #expect(owner.page.pages[tab]?.documentID == document)
    commit(owner.contextID, owner.windowID, tab.uuidString, false)
    #expect(owner.page.pages[tab]?.documentID != document)
    host.detach()
    #expect(runtime.onPrivateDocumentCommitted == nil)
  }

  @Test func privateFullscreenChecksOwnershipAndDismissesOnlyItsOwnTab() throws {
    let runtime = PrivateHostLifecycleRuntime()
    let profile = UUID().uuidString
    var keyWindow: NSWindow?
    let host = PrivateBrowserHost(
      runtime: runtime, presentsWindows: false, keyWindow: { keyWindow },
      sourceProfileID: { profile })
    host.installCallbacks()
    try host.openWindow()
    try host.openWindow()
    let first = try #require(host.ownedWindows.first)
    let other = try #require(host.ownedWindows.first { $0.windowID != first.windowID })
    let tab = try #require(first.store.session.selectedPage?.tab.id.uuidString)
    let callback = try #require(runtime.onPrivateTabFullscreenChanged)
    callback(UUID().uuidString, first.windowID, tab, true)
    callback(first.contextID, other.windowID, tab, true)
    #expect(!first.store.isHTMLFullscreen)
    #expect(!other.store.isHTMLFullscreen)
    callback(first.contextID, first.windowID, tab, true)
    #expect(first.store.isHTMLFullscreen)
    #expect(!other.store.isHTMLFullscreen)
    keyWindow = first.window
    host.perform(.fullScreen)
    #expect(!first.store.isHTMLFullscreen)
    #expect(runtime.fullscreenExits == [[first.contextID, first.windowID, tab]])
    first.store.bindHTMLFullscreen(first.htmlFullscreen)
    callback(first.contextID, first.windowID, tab, true)
    first.htmlFullscreen.windowDidFailToEnterFullScreen(first.window)
    #expect(!first.store.isHTMLFullscreen)
    #expect(runtime.fullscreenExits.count == 2)
    callback(first.contextID, first.windowID, tab, true)
    runtime.onPrivateTabClosed?(first.contextID, first.windowID, tab)
    #expect(!first.store.isHTMLFullscreen)
    first.store.exitHTMLFullscreen()
    #expect(runtime.fullscreenExits.count == 2)
    #expect(runtime.scriptedExits == 0)
    host.detach()
    #expect(runtime.onPrivateTabFullscreenChanged == nil)
  }

  @Test func nativeCopyURLValidationUsesPrivatePageIndependentlyOfEditSpace() throws {
    let runtime = PrivateHostLifecycleRuntime()
    var keyWindow: NSWindow?
    let host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: try BrowserWorkspaceStore(),
      presentation: .hiddenProbe, usesPrimaryWindow: false, keyWindow: { keyWindow })
    defer { host.detach() }
    try host.restore()
    host.perform(.newPrivateWindow)
    let owner = try #require(host.privateWindowOwners.first)
    keyWindow = owner.window
    let menu = NativeBrowserHost.makeMenu(target: host)
    let item = try #require(
      menu.items.compactMap(\.submenu).flatMap(\.items).first {
        $0.identifier?.rawValue == "Copy URL"
      })
    #expect(!host.validateMenuItem(item))
    let tab = try #require(owner.store.session.selectedPage?.tab.id)
    owner.page.tabChanged(
      tab, url: "https://private.example/path", title: "Private", loading: false,
      back: false, forward: false)
    #expect(!host.canPerform(.editSpace))
    #expect(host.validateMenuItem(item))
    owner.store.showAddressEditor()
    #expect(!host.validateMenuItem(item))
    owner.store.dismissCommand()
    #expect(host.validateMenuItem(item))
    keyWindow = try #require(host.contexts.values.first?.window)
    #expect(!host.validateMenuItem(item))
  }

  @Test func failedContextCreationReportsErrorAndDropsQueuedWindows() throws {
    let runtime = PrivateHostLifecycleRuntime()
    runtime.holdsContextCreation = true
    let sourceProfileID = UUID().uuidString
    var reportedErrors: [Error] = []
    let host = PrivateBrowserHost(
      runtime: runtime, presentsWindows: false,
      reportError: { reportedErrors.append($0) },
      sourceProfileID: { sourceProfileID })
    host.installCallbacks()

    try host.openWindow()
    try host.openWindow()
    let completion = try #require(runtime.contextCompletion)
    completion(false, NSError(domain: "PrivateHostLifecycleRuntime", code: 2))

    #expect(host.windowCount == 0)
    #expect(runtime.createdContexts.count == 1)
    #expect(reportedErrors.count == 1)
    #expect((reportedErrors.first as NSError?)?.code == 2)
    host.detach()
  }

  @Test func fullScreenMenuCommandRoutesToActivePrivateWindow() throws {
    let runtime = PrivateHostLifecycleRuntime()
    let sourceProfileID = UUID().uuidString
    var activeWindow: NSWindow?
    var toggledWindow: NSWindow?
    let host = PrivateBrowserHost(
      runtime: runtime, presentsWindows: false, keyWindow: { activeWindow },
      toggleFullScreen: { toggledWindow = $0 }, sourceProfileID: { sourceProfileID })
    host.installCallbacks()
    try host.openWindow()
    activeWindow = try #require(host.ownedWindows.first?.window)

    host.perform(.fullScreen)

    #expect(toggledWindow === activeWindow)
    host.detach()
  }

  @Test func completingContextCreationAfterDetachDoesNotCreateAWindow() throws {
    let runtime = PrivateHostLifecycleRuntime()
    runtime.holdsContextCreation = true
    let sourceProfileID = UUID().uuidString
    let host = PrivateBrowserHost(
      runtime: runtime, presentsWindows: false,
      sourceProfileID: { sourceProfileID })
    host.installCallbacks()
    try host.openWindow()
    let contextID = try #require(runtime.createdContexts.first)
    let completion = try #require(runtime.contextCompletion)

    host.detach()
    completion(true, nil)

    #expect(host.windowCount == 0)
    #expect(runtime.windows.isEmpty)
    #expect(runtime.releasedContexts == [contextID])
  }

  @Test func failedContextReleaseAfterDetachIsRetriedImmediately() throws {
    let runtime = PrivateHostLifecycleRuntime()
    runtime.holdsContextCreation = true
    runtime.failedContextReleases = 1
    let sourceProfileID = UUID().uuidString
    let host = PrivateBrowserHost(
      runtime: runtime, presentsWindows: false,
      sourceProfileID: { sourceProfileID })
    host.installCallbacks()
    try host.openWindow()
    let contextID = try #require(runtime.createdContexts.first)
    let completion = try #require(runtime.contextCompletion)

    host.detach()
    completion(true, nil)

    #expect(host.windowCount == 0)
    #expect(runtime.windows.isEmpty)
    #expect(runtime.releasedContexts == [contextID, contextID])
  }

  @Test func contextReleaseKeepsRetryingAfterDetachedHostCreationCompletes() async throws {
    let runtime = PrivateHostLifecycleRuntime()
    runtime.holdsContextCreation = true
    runtime.failedContextReleases = 2
    let sourceProfileID = UUID().uuidString
    var host: PrivateBrowserHost? = PrivateBrowserHost(
      runtime: runtime, presentsWindows: false,
      sourceProfileID: { sourceProfileID })
    host?.installCallbacks()
    try host?.openWindow()
    let contextID = try #require(runtime.createdContexts.first)
    let completion = try #require(runtime.contextCompletion)

    host?.detach()
    host = nil
    completion(true, nil)
    for _ in 0..<300 where runtime.releasedContexts.count < 3 {
      try await Task.sleep(for: .milliseconds(10))
    }

    #expect(runtime.windows.isEmpty)
    #expect(runtime.releasedContexts == [contextID, contextID, contextID])
  }

  @Test func pendingReleaseRetrySurvivesHostDeallocation() async throws {
    let runtime = PrivateHostLifecycleRuntime()
    runtime.holdsContextCreation = true
    runtime.failedContextReleases = 2
    let sourceProfileID = UUID().uuidString
    var host: PrivateBrowserHost? = PrivateBrowserHost(
      runtime: runtime, presentsWindows: false,
      sourceProfileID: { sourceProfileID })
    host?.installCallbacks()
    try host?.openWindow()
    let contextID = try #require(runtime.createdContexts.first)
    let completion = try #require(runtime.contextCompletion)

    host?.detach()
    completion(true, nil)
    host = nil
    for _ in 0..<300 where runtime.releasedContexts.count < 3 {
      try await Task.sleep(for: .milliseconds(10))
    }

    #expect(runtime.windows.isEmpty)
    #expect(runtime.releasedContexts == [contextID, contextID, contextID])
  }

  @Test func failedQueuedWindowCreationDoesNotReleaseContextNeededByNextRequest() throws {
    let runtime = PrivateHostLifecycleRuntime()
    runtime.holdsContextCreation = true
    runtime.failedWindowCreations = 1
    let sourceProfileID = UUID().uuidString
    let host = PrivateBrowserHost(
      runtime: runtime, presentsWindows: false,
      sourceProfileID: { sourceProfileID })
    host.installCallbacks()

    try host.openWindow()
    try host.openWindow()
    let contextID = try #require(runtime.createdContexts.first)
    let completion = try #require(runtime.contextCompletion)
    completion(true, nil)

    #expect(host.windowCount == 1)
    #expect(host.ownedWindows.first?.contextID == contextID)
    #expect(runtime.releasedContexts.isEmpty)

    let windowID = try #require(host.ownedWindows.first?.windowID)
    runtime.onPrivateWindowClosed?(contextID, windowID)
    #expect(runtime.releasedContexts == [contextID])
    host.detach()
  }

  @Test func missingNativeWindowStillReleasesEmptyPrivateContext() throws {
    let runtime = PrivateHostLifecycleRuntime()
    runtime.missingPrivateWindow = true
    let sourceProfileID = UUID().uuidString
    let host = PrivateBrowserHost(
      runtime: runtime, presentsWindows: false,
      sourceProfileID: { sourceProfileID })
    host.installCallbacks()

    try host.openWindow()

    #expect(host.windowCount == 0)
    #expect(runtime.releasedContexts == runtime.createdContexts)
    host.detach()
  }

  @Test func failedContextReleaseIsRetriedBeforeCreatingAnotherPrivateContext() throws {
    let runtime = PrivateHostLifecycleRuntime()
    runtime.failedContextReleases = 1
    let sourceProfileID = UUID().uuidString
    let host = PrivateBrowserHost(
      runtime: runtime, presentsWindows: false,
      sourceProfileID: { sourceProfileID })
    host.installCallbacks()

    try host.openWindow()
    let first = try #require(host.ownedWindows.first)
    runtime.onPrivateWindowClosed?(first.contextID, first.windowID)
    #expect(runtime.releasedContexts == [first.contextID])

    try host.openWindow()

    #expect(runtime.releasedContexts == [first.contextID, first.contextID])
    #expect(runtime.createdContexts.count == 2)
    #expect(runtime.createdContexts[1] != first.contextID)
    host.detach()
  }

  @Test func failedContextReleaseRetriesWithoutAnotherWindowRequest() async throws {
    let runtime = PrivateHostLifecycleRuntime()
    runtime.failedContextReleases = 1
    let sourceProfileID = UUID().uuidString
    let host = PrivateBrowserHost(
      runtime: runtime, presentsWindows: false,
      sourceProfileID: { sourceProfileID })
    host.installCallbacks()

    try host.openWindow()
    let owner = try #require(host.ownedWindows.first)
    runtime.onPrivateWindowClosed?(owner.contextID, owner.windowID)

    for _ in 0..<150 where runtime.releasedContexts.count < 2 {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(runtime.releasedContexts == [owner.contextID, owner.contextID])
    #expect(host.windowCount == 0)
    host.detach()
  }

  @Test func closingOneOfSeveralPrivateWindowsKeepsContextUntilTheLastWindowCloses() throws {
    let runtime = PrivateHostLifecycleRuntime()
    let sourceProfileID = UUID().uuidString
    let host = PrivateBrowserHost(
      runtime: runtime, presentsWindows: false,
      sourceProfileID: { sourceProfileID })
    host.installCallbacks()

    try host.openWindow()
    try host.openWindow()
    let owners = host.ownedWindows
    #expect(owners.count == 2)
    #expect(Set(owners.map(\.contextID)).count == 1)
    let contextID = try #require(owners.first?.contextID)

    runtime.onPrivateWindowClosed?(contextID, owners[0].windowID)
    #expect(host.windowCount == 1)
    #expect(runtime.releasedContexts.isEmpty)

    runtime.onPrivateWindowClosed?(contextID, owners[1].windowID)
    #expect(host.windowCount == 0)
    #expect(runtime.releasedContexts == [contextID])
    host.detach()
  }

  @Test func privateActivationRequestSelectsOwnedTabAndRaisesVisibleWindowOnly() throws {
    let runtime = PrivateHostLifecycleRuntime()
    runtime.useSilentWindows = true
    let profile = UUID().uuidString
    var raisedWindows: [NSWindow] = []
    let host = PrivateBrowserHost(
      runtime: runtime, presentsWindows: true,
      raiseWindow: { raisedWindows.append($0) },
      sourceProfileID: { profile })
    host.installCallbacks()
    defer { host.detach() }

    try host.openWindow()
    try host.openWindow()
    let first = try #require(host.ownedWindows.first)
    let other = try #require(host.ownedWindows.first { $0.windowID != first.windowID })
    let firstWindow = try #require(first.window as? SilentPrivateTestWindow)
    let firstTab = try #require(first.store.session.selectedPage?.tab.id)
    first.store.openTab()
    let secondTab = try #require(first.store.session.selectedPage?.tab.id)
    #expect(secondTab != firstTab)
    let callback = try #require(runtime.onPrivateTabActivationRequest)

    // Unknown, cross-session, cross-window, and invalid tab IDs are ignored.
    callback(UUID().uuidString, first.windowID, firstTab.uuidString, "pictureInPicture")
    callback(first.contextID, other.windowID, firstTab.uuidString, "pictureInPicture")
    callback(first.contextID, first.windowID, UUID().uuidString, "pictureInPicture")
    callback(first.contextID, first.windowID, "not-a-uuid", "pictureInPicture")
    #expect(first.store.session.selectedPage?.tab.id == secondTab)
    #expect(raisedWindows.isEmpty)

    // Valid private activation selects the owning tab and raises the visible window.
    callback(first.contextID, first.windowID, firstTab.uuidString, "pictureInPicture")
    #expect(first.store.session.selectedPage?.tab.id == firstTab)
    #expect(raisedWindows.count == 1)
    #expect(raisedWindows.first === firstWindow)
    #expect(
      runtime.selectedPrivateTabs.last
        == [first.contextID, first.windowID, firstTab.uuidString])

    // Miniaturized private windows are also eligible to be raised.
    firstWindow.simulatedVisible = false
    firstWindow.simulatedMiniaturized = true
    callback(first.contextID, first.windowID, secondTab.uuidString, "pictureInPicture")
    #expect(first.store.session.selectedPage?.tab.id == secondTab)
    #expect(raisedWindows.count == 2)

    // Offscreen windows are never raised even when presentsWindows is true.
    firstWindow.simulatedVisible = false
    firstWindow.simulatedMiniaturized = false
    callback(first.contextID, first.windowID, firstTab.uuidString, "pictureInPicture")
    #expect(first.store.session.selectedPage?.tab.id == firstTab)
    #expect(raisedWindows.count == 2)

    // Detaching clears the callback and stops handling stale invocations.
    first.store.selectPage(secondTab)
    firstWindow.simulatedVisible = true
    host.detach()
    #expect(runtime.onPrivateTabActivationRequest == nil)
    callback(first.contextID, first.windowID, firstTab.uuidString, "pictureInPicture")
    #expect(first.store.session.selectedPage?.tab.id == secondTab)
    #expect(raisedWindows.count == 2)
  }

  @Test func privateActivationRequestInHiddenProbeSelectsTabWithoutRaisingWindow() throws {
    let runtime = PrivateHostLifecycleRuntime()
    runtime.useSilentWindows = true
    var raisedWindows: [NSWindow] = []
    let profile = UUID().uuidString
    let host = PrivateBrowserHost(
      runtime: runtime, presentsWindows: false,
      raiseWindow: { raisedWindows.append($0) },
      sourceProfileID: { profile })
    host.installCallbacks()
    defer { host.detach() }

    try host.openWindow()
    let owner = try #require(host.ownedWindows.first)
    let silentWindow = try #require(owner.window as? SilentPrivateTestWindow)
    let firstTab = try #require(owner.store.session.selectedPage?.tab.id)
    owner.store.openTab()
    let secondTab = try #require(owner.store.session.selectedPage?.tab.id)
    #expect(secondTab != firstTab)

    // Even if window reports visible, presentsWindows == false (.hiddenProbe) must never raise.
    silentWindow.simulatedVisible = true
    let callback = try #require(runtime.onPrivateTabActivationRequest)
    callback(owner.contextID, owner.windowID, firstTab.uuidString, "pictureInPicture")

    #expect(owner.store.session.selectedPage?.tab.id == firstTab)
    #expect(raisedWindows.isEmpty)
    #expect(silentWindow.makeKeyCalls == 0)

    // NativeBrowserHost in .hiddenProbe also keeps private windows hidden on activation request.
    let nativeRuntime = PrivateHostLifecycleRuntime()
    nativeRuntime.useSilentWindows = true
    let nativeHost = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: nativeRuntime),
      workspace: try BrowserWorkspaceStore(),
      presentation: .hiddenProbe, usesPrimaryWindow: false, keyWindow: { nil })
    defer { nativeHost.detach() }
    try nativeHost.restore()
    nativeHost.perform(.newPrivateWindow)
    let nativeOwner = try #require(nativeHost.privateWindowOwners.first)
    let nativeWindow = try #require(nativeOwner.window as? SilentPrivateTestWindow)
    let openerTab = try #require(nativeOwner.store.session.selectedPage?.tab.id)
    nativeOwner.store.openTab()
    let otherTab = try #require(nativeOwner.store.session.selectedPage?.tab.id)
    #expect(otherTab != openerTab)

    nativeRuntime.onPrivateTabActivationRequest?(
      nativeOwner.contextID, nativeOwner.windowID, openerTab.uuidString, "pictureInPicture")
    #expect(nativeOwner.store.session.selectedPage?.tab.id == openerTab)
    #expect(!nativeWindow.isVisible)
    #expect(nativeWindow.makeKeyCalls == 0)
  }

  @Test func raiseWindowDeminiaturizesActivatesAndMakesKey() {
    let window = SilentPrivateTestWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.simulatedVisible = true
    var activations = 0

    PrivateBrowserHost.raiseWindow(window, activate: { activations += 1 })
    #expect(window.deminiaturizeCalls == 0)
    #expect(activations == 1)
    #expect(window.makeKeyCalls == 1)

    window.simulatedMiniaturized = true
    PrivateBrowserHost.raiseWindow(window, activate: { activations += 1 })
    #expect(window.deminiaturizeCalls == 1)
    #expect(!window.isMiniaturized)
    #expect(activations == 2)
    #expect(window.makeKeyCalls == 2)
  }
}
