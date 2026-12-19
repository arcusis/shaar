// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import ArcusisBrowser

@Suite(.serialized) @MainActor
struct BrowserExternalDropTests {
  @Test func dropAcceptsOnlyWebURLsAndReadableRegularFiles() throws {
    let webURL = try #require(URL(string: "https://drop.example/page"))
    #expect(BrowserExternalDrop.openableURL(from: webURL as NSURL) == webURL)
    #expect(
      BrowserExternalDrop.openableURL(
        from: NSURL(string: "https://user:secret@drop.example/")!) == nil)

    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "dropped.html")
    try Data("<h1>Page</h1>".utf8).write(to: file)
    let expected = file.resolvingSymlinksInPath().standardizedFileURL
    #expect(BrowserExternalDrop.openableURL(from: file as NSURL) == expected)
    #expect(
      BrowserExternalDrop.openableURL(
        from: Data((file.absoluteString + "\0\n").utf8) as NSData) == expected)
    #expect(BrowserExternalDrop.openableURL(from: root as NSURL) == nil)
    #expect(
      BrowserExternalDrop.openableURL(from: URL(string: "javascript:alert(1)")! as NSURL) == nil)
  }

  @Test func urlItemProviderDeliversAValidatedWebAddress() async throws {
    let expected = try #require(URL(string: "https://drop.example/from-provider"))
    let provider = NSItemProvider()
    provider.registerDataRepresentation(
      forTypeIdentifier: UTType.url.identifier, visibility: .all
    ) { completion in
      completion(Data(expected.absoluteString.utf8), nil)
      return nil
    }

    let delivered: URL? = await withCheckedContinuation { continuation in
      let accepted = BrowserExternalDrop.receive([provider]) { continuation.resume(returning: $0) }
      if !accepted { continuation.resume(returning: nil) }
    }
    #expect(delivered == expected)
  }

  @Test func livePageHasNoOverlappingExternalFileDropReceiver() throws {
    var session = BrowserSession.fresh()
    let maybeTabID = session.open(URL(string: "https://upload.example")!)
    let tabID = try #require(maybeTabID)
    let store = BrowserStore(session: session)
    let runtime = LiveDropTestRuntime(
      tabID: tabID, profileID: store.session.selectedSpace.profileID)
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime),
      windowID: "drop-test-window", store: store)
    defer { engine.suspensionTask?.cancel() }
    engine.liveTabs.insert(tabID)
    #expect(engine.events.router.bindTab(tabID.uuidString, windowID: "drop-test-window"))
    let client = try #require(
      engine.events.router.client(
        forTab: tabID.uuidString, nativeWindowID: "drop-test-window"))
    client.onTabChanged?(
      tabID.uuidString, "https://upload.example", "Upload", false, false, false)
    #expect(engine.pages[tabID] != nil)

    let size = NSSize(width: 1024, height: 700)
    let host = NSHostingView(rootView: BrowserWindow(store: store))
    host.frame = NSRect(origin: .zero, size: size)
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.orderOut(nil)
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    host.layoutSubtreeIfNeeded()

    let pageContainer = try #require(findSubview(of: ChromiumPageContainerView.self, in: host))
    let pageRect = pageContainer.convert(pageContainer.bounds, to: host)
    #expect(pageRect.width > 100 && pageRect.height > 100)

    let inFront = externalFileDropReceiversInFront(
      of: pageContainer, in: host, intersecting: pageRect, relativeTo: host)
    #expect(
      inFront.isEmpty,
      "External file drop receivers sit in front of live page \(pageRect): \(inFront)")

    let allReceivers = externalFileDropReceivers(
      in: host, excluding: pageContainer, intersecting: pageRect, relativeTo: host)
    #expect(!allReceivers.isEmpty, "Expected background drop receiver behind page area")
  }

  @Test func sidebarDropReceiversFollowSpaceSwitchWithoutOverlappingLivePage() throws {
    var session = BrowserSession.fresh()
    #expect(session.spaces.count >= 2)
    let firstSpaceID = session.spaces[0].id
    let secondSpaceID = session.spaces[1].id
    let maybeFirstTabID = session.open(URL(string: "https://first.example")!)
    let firstTabID = try #require(maybeFirstTabID)
    session.selectSpace(secondSpaceID)
    let maybeSecondTabID = session.open(URL(string: "https://second.example")!)
    let secondTabID = try #require(maybeSecondTabID)
    session.selectSpace(firstSpaceID)

    let store = BrowserStore(session: session)
    let runtime = LiveDropTestRuntime(
      tabs: [
        firstTabID: session.spaces[0].profileID,
        secondTabID: session.spaces[1].profileID,
      ])
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime),
      windowID: "drop-test-window", store: store)
    defer { engine.suspensionTask?.cancel() }
    for (tabID, url) in [
      (firstTabID, "https://first.example"), (secondTabID, "https://second.example"),
    ] {
      engine.liveTabs.insert(tabID)
      #expect(engine.events.router.bindTab(tabID.uuidString, windowID: "drop-test-window"))
      let client = try #require(
        engine.events.router.client(
          forTab: tabID.uuidString, nativeWindowID: "drop-test-window"))
      client.onTabChanged?(tabID.uuidString, url, "Tab", false, false, false)
    }

    let size = NSSize(width: 1024, height: 700)
    let host = NSHostingView(rootView: BrowserWindow(store: store))
    host.frame = NSRect(origin: .zero, size: size)
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.orderOut(nil)
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    let sidebarRect = NSRect(x: 0, y: 0, width: 200, height: 700)

    func settle(expectedMinX: CGFloat? = nil) {
      let deadline = Date().addingTimeInterval(1.5)
      while true {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        host.layoutSubtreeIfNeeded()
        let containers = findSubviews(of: ChromiumPageContainerView.self, in: host)
        if let expectedMinX {
          if containers.count == 1,
            abs(containers[0].convert(containers[0].bounds, to: host).minX - expectedMinX) < 2
          {
            // Give SwiftUI one more tick to finish tearing down outgoing drop destinations.
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            host.layoutSubtreeIfNeeded()
            return
          }
        } else if containers.count == 1 {
          return
        }
        if Date() >= deadline { return }
      }
    }

    settle()
    let firstContainer = try #require(findSubview(of: ChromiumPageContainerView.self, in: host))
    let firstPageRect = firstContainer.convert(firstContainer.bounds, to: host)
    #expect(
      !externalFileDropReceivers(
        in: host, excluding: firstContainer, intersecting: sidebarRect, relativeTo: host
      ).isEmpty)
    #expect(
      externalFileDropReceiversInFront(
        of: firstContainer, in: host, intersecting: firstPageRect, relativeTo: host
      ).isEmpty)

    store.cycleSpace(by: 1)
    #expect(store.session.selectedSpaceID == secondSpaceID)
    settle(expectedMinX: firstPageRect.minX)
    let secondContainer = try #require(findSubview(of: ChromiumPageContainerView.self, in: host))
    let secondPageRect = secondContainer.convert(secondContainer.bounds, to: host)
    #expect(
      !externalFileDropReceivers(
        in: host, excluding: secondContainer, intersecting: sidebarRect, relativeTo: host
      ).isEmpty)
    #expect(
      externalFileDropReceiversInFront(
        of: secondContainer, in: host, intersecting: secondPageRect, relativeTo: host
      ).isEmpty)
  }

  @Test func emptySpaceStillExposesExternalFileDropReceiver() {
    let store = BrowserStore(session: BrowserSession.fresh())
    let size = NSSize(width: 1024, height: 700)
    let host = NSHostingView(rootView: BrowserWindow(store: store))
    host.frame = NSRect(origin: .zero, size: size)
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.orderOut(nil)
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    host.layoutSubtreeIfNeeded()

    let centerRect = NSRect(x: 600, y: 300, width: 80, height: 80)
    let receivers = externalFileDropReceivers(
      in: host, excluding: nil, intersecting: centerRect, relativeTo: host)
    #expect(!receivers.isEmpty)
  }

  private func findSubview<T: NSView>(of type: T.Type, in root: NSView) -> T? {
    findSubviews(of: type, in: root).first
  }

  private func findSubviews<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
    var result: [T] = []
    if let match = root as? T { result.append(match) }
    for child in root.subviews {
      result.append(contentsOf: findSubviews(of: type, in: child))
    }
    return result
  }

  private func externalFileDropReceiversInFront(
    of targetView: NSView, in root: NSView, intersecting target: NSRect,
    relativeTo reference: NSView
  ) -> [String] {
    var matches: [String] = []
    var reachedTarget = false
    func walkFrontToBack(_ view: NSView) {
      if reachedTarget { return }
      if view === targetView {
        reachedTarget = true
        return
      }
      if view.isHiddenOrHasHiddenAncestor { return }
      // In AppKit, later subviews render in front of earlier subviews.
      for child in view.subviews.reversed() {
        walkFrontToBack(child)
        if reachedTarget { return }
      }
      let frame = view.convert(view.bounds, to: reference)
      let types = view.registeredDraggedTypes
      let acceptsFileDrop = types.contains { pasteboardType in
        guard let utType = UTType(pasteboardType.rawValue) else { return false }
        return UTType.fileURL.conforms(to: utType)
      }
      if acceptsFileDrop && frame.intersects(target) {
        matches.append("\(Swift.type(of: view)) frame=\(frame) types=\(types.map(\.rawValue))")
      }
    }
    walkFrontToBack(root)
    return matches
  }

  private func externalFileDropReceivers(
    in root: NSView, excluding excluded: NSView?, intersecting target: NSRect,
    relativeTo reference: NSView
  ) -> [String] {
    if let excluded, root === excluded || root.isDescendant(of: excluded) {
      return []
    }
    var matches: [String] = []
    if !root.isHiddenOrHasHiddenAncestor {
      let frame = root.convert(root.bounds, to: reference)
      let types = root.registeredDraggedTypes
      let acceptsFileDrop = types.contains { pasteboardType in
        guard let utType = UTType(pasteboardType.rawValue) else { return false }
        return UTType.fileURL.conforms(to: utType)
      }
      if acceptsFileDrop && frame.intersects(target) {
        matches.append("\(Swift.type(of: root)) frame=\(frame) types=\(types.map(\.rawValue))")
      }
    }
    for child in root.subviews {
      matches.append(
        contentsOf: externalFileDropReceivers(
          in: child, excluding: excluded, intersecting: target, relativeTo: reference))
    }
    return matches
  }
}

@MainActor
private final class LiveDropTestRuntime: ARCChromiumRuntime {
  let tabs: [UUID: UUID]
  let pageViews: [UUID: NSView]

  convenience init(tabID: UUID, profileID: UUID) {
    self.init(tabs: [tabID: profileID])
  }

  init(tabs: [UUID: UUID]) {
    self.tabs = tabs
    var views: [UUID: NSView] = [:]
    for tabID in tabs.keys {
      let view = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
      view.registerForDraggedTypes([.fileURL])
      views[tabID] = view
    }
    self.pageViews = views
    super.init()
  }

  override func isWindowOpenID(_ windowID: String) -> Bool {
    windowID == "drop-test-window"
  }

  override func windowID(forTabID tabID: String) -> String? {
    guard let id = UUID(uuidString: tabID), tabs[id] != nil else { return nil }
    return "drop-test-window"
  }

  override func profileID(forTabID tabID: String) -> String? {
    guard let id = UUID(uuidString: tabID), let profileID = tabs[id] else { return nil }
    return profileID.uuidString
  }

  override func view(forTabID tabID: String) -> NSView? {
    guard let id = UUID(uuidString: tabID) else { return nil }
    return pageViews[id]
  }

  override func endDeveloperSession(forTabID tabID: String, profileID: String, windowID: String) {}

  override func favicon(
    forTabID tabID: String, profileID: String, windowID: String
  ) -> NSImage? {
    nil
  }

  @objc(manageExtensionsForProfileID:operation:extensionID:enabled:completion:)
  override func manageExtensions(
    forProfileID profileID: String, operation: ARCExtensionManagementOperation,
    extensionID: String?, enabled: Bool, completion: @escaping (String?) -> Void
  ) {
    completion(nil)
  }
}
