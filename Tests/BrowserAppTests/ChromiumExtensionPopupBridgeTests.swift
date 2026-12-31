// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ChromiumBridge
import Foundation
import ObjectiveC
import ShaarEngineC
import Testing

@Suite @MainActor
struct ChromiumExtensionPopupBridgeTests {
  private let profileA = "9B2C6F57-6E0E-4D5B-9C36-2E7A1C0B4F11"
  private let profileB = "1A2B3C4D-5E6F-4789-8ABC-DEF012345678"
  private let extensionA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  private let extensionB = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  private let windowA = "window-a"
  private let windowB = "window-b"

  @Test func presentRebindAndOwnerTracking() throws {
    let runtime = try configuredRuntime(
      tabs: [
        ("tab-a", windowA, profileA),
        ("tab-b", windowA, profileA),
      ],
      selectedTabs: [windowA: "tab-a"]
    )
    let popupView = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 480))
    runtime.popupViews["popup-1"] = popupView

    var opened: [[String: Any]] = []
    var sizes: [(String, NSSize)] = []
    var closed: [String] = []
    runtime.onExtensionPopup = { opened.append($0) }
    runtime.onExtensionPopupSize = { sizes.append(($0, $1)) }
    runtime.onExtensionPopupClosed = { closed.append($0) }

    try presentPopup(
      runtime, popupID: "popup-1", extensionID: extensionA, tabID: "tab-a", profileID: profileA)

    #expect(opened.count == 1)
    #expect(sizes.count == 1)
    #expect(sizes.first?.0 == "popup-1")
    #expect(sizes.first?.1 == NSSize(width: 320, height: 480))
    #expect(try popupOwner(runtime, popupID: "popup-1")?["tabID"] as? String == "tab-a")

    // Empty window ID or window without a popup are safe no-ops.
    try reconcilePopup(runtime, windowID: "", selectedTabID: "tab-b", profileID: profileA)
    try reconcilePopup(runtime, windowID: windowB, selectedTabID: "tab-b", profileID: profileA)
    #expect(closed.isEmpty)

    // Same profile (case-insensitive) and same tab keeps popup bound to tab-a.
    try reconcilePopup(
      runtime, windowID: windowA, selectedTabID: "tab-a", profileID: profileA.lowercased())
    #expect(closed.isEmpty)
    #expect(try popupOwner(runtime, popupID: "popup-1")?["tabID"] as? String == "tab-a")

    // Same profile and new tab atomically rebinds popup owner to tab-b.
    try setIvar(runtime, "_shaarSelectedTabs", NSMutableDictionary(dictionary: [windowA: "tab-b"]))
    try reconcilePopup(
      runtime, windowID: windowA, selectedTabID: "tab-b", profileID: profileA.lowercased())
    #expect(closed.isEmpty)
    #expect(try popupOwner(runtime, popupID: "popup-1")?["tabID"] as? String == "tab-b")

    // Same profile with nil selectedTabID keeps popup open.
    try reconcilePopup(runtime, windowID: windowA, selectedTabID: nil, profileID: profileA)
    #expect(closed.isEmpty)

    // Different profile closes popup and notifies engine with tab-scoped close.
    try reconcilePopup(runtime, windowID: windowA, selectedTabID: "tab-b", profileID: profileB)
    #expect(closed == ["popup-1"])
    #expect(try popupOwner(runtime, popupID: "popup-1") == nil)
    let closeOp = try #require(runtime.submitted.last)
    #expect(closeOp.operation == SHAAR_OP_EXTENSION_POPUP_CLOSE)
    #expect(closeOp.tabID == "tab-b")
    #expect(!closeOp.allowsProfileOnly)
  }

  @Test func presentPopupRejectsUnselectedTabOrMissingView() throws {
    let runtime = try configuredRuntime(
      tabs: [
        ("tab-a", windowA, profileA),
        ("tab-b", windowA, profileA),
      ],
      selectedTabs: [windowA: "tab-a"]
    )
    var openedCount = 0
    runtime.onExtensionPopup = { _ in openedCount += 1 }

    // Unselected tab closes the native popup immediately.
    try presentPopup(
      runtime, popupID: "popup-unselected", extensionID: extensionA, tabID: "tab-b",
      profileID: profileA)
    #expect(openedCount == 0)
    #expect(runtime.submitted.last?.operation == SHAAR_OP_EXTENSION_POPUP_CLOSE)

    // Selected tab with missing NSView closes the native popup immediately.
    try presentPopup(
      runtime, popupID: "popup-noview", extensionID: extensionA, tabID: "tab-a", profileID: profileA
    )
    #expect(openedCount == 0)
    #expect(runtime.submitted.count == 2)
    #expect(runtime.submitted.last?.operation == SHAAR_OP_EXTENSION_POPUP_CLOSE)
  }

  @Test func activateProfileReconcilesPopup() throws {
    let runtime = try configuredRuntime(
      tabs: [("tab-a", windowA, profileA)],
      selectedTabs: [windowA: "tab-a"]
    )
    runtime.popupViews["popup-1"] = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
    var closed: [String] = []
    runtime.onExtensionPopupClosed = { closed.append($0) }

    try presentPopup(
      runtime, popupID: "popup-1", extensionID: extensionA, tabID: "tab-a", profileID: profileA)

    // Non-UUID profile ID is ignored.
    runtime.activateProfileID("not-a-uuid", windowID: windowA)
    #expect(closed.isEmpty)

    // Same profile (case-insensitive) keeps popup open.
    runtime.activateProfileID(profileA.lowercased(), windowID: windowA)
    #expect(closed.isEmpty)

    // Switching to another profile closes the popup.
    runtime.activateProfileID(profileB, windowID: windowA)
    #expect(closed == ["popup-1"])
  }

  @Test func tabCloseRebindsToSelectedSameProfileTab() throws {
    let runtime = try configuredRuntime(
      tabs: [
        ("tab-a", windowA, profileA),
        ("tab-b", windowA, profileA),
        ("tab-c", windowA, profileA),
      ],
      selectedTabs: [windowA: "tab-a"]
    )
    runtime.popupViews["popup-1"] = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 320))
    var closed: [String] = []
    runtime.onExtensionPopupClosed = { closed.append($0) }

    try presentPopup(
      runtime, popupID: "popup-1", extensionID: extensionA, tabID: "tab-a", profileID: profileA)

    // Closing an unrelated tab leaves popup bound to tab-a.
    try sendTabClosed(runtime, tabID: "tab-c", windowID: windowA, profileID: profileA)
    #expect(closed.isEmpty)
    #expect(try popupOwner(runtime, popupID: "popup-1")?["tabID"] as? String == "tab-a")

    // When tab-b is already selected in the window, closing tab-a rebinds the popup to tab-b.
    try setIvar(runtime, "_shaarSelectedTabs", NSMutableDictionary(dictionary: [windowA: "tab-b"]))
    try sendTabClosed(runtime, tabID: "tab-a", windowID: windowA, profileID: profileA)
    #expect(closed.isEmpty)
    #expect(try popupOwner(runtime, popupID: "popup-1")?["tabID"] as? String == "tab-b")
  }

  @Test func tabCloseLeavesPopupUnboundWhenRemainingTabNotSelectedThenClosesProfileOnly() throws {
    let runtime = try configuredRuntime(
      tabs: [
        ("tab-a", windowA, profileA),
        ("tab-b", windowA, profileA.lowercased()),
      ],
      selectedTabs: [windowA: "tab-a"]
    )
    runtime.popupViews["popup-1"] = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 320))
    var closed: [String] = []
    runtime.onExtensionPopupClosed = { closed.append($0) }

    try presentPopup(
      runtime, popupID: "popup-1", extensionID: extensionA, tabID: "tab-a", profileID: profileA)

    // tab-a is still the selected tab while closing, and tab-b remains in the window for profileA.
    try sendTabClosed(runtime, tabID: "tab-a", windowID: windowA, profileID: profileA)
    #expect(closed.isEmpty)
    // Popup is unbound (tabID removed), so owner lookup returns nil until a tab is selected.
    #expect(try popupOwner(runtime, popupID: "popup-1") == nil)

    // Closing the unbound popup submits a profile-only close operation.
    runtime.closeExtensionPopup(forWindowID: windowA)
    #expect(closed == ["popup-1"])
    let closeOp = try #require(runtime.submitted.last)
    #expect(closeOp.operation == SHAAR_OP_EXTENSION_POPUP_CLOSE)
    #expect(closeOp.tabID == nil)
    #expect(closeOp.allowsProfileOnly)
  }

  @Test func tabCloseClosesPopupWhenNoRemainingTabOrMissingView() throws {
    let runtime = try configuredRuntime(
      tabs: [
        ("tab-a", windowA, profileA),
        ("tab-other-profile", windowA, profileB),
        ("tab-other-window", windowB, profileA),
      ],
      selectedTabs: [windowA: "tab-a", windowB: "tab-other-window"]
    )
    runtime.popupViews["popup-1"] = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
    runtime.popupViews["popup-2"] = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
    var closed: [String] = []
    runtime.onExtensionPopupClosed = { closed.append($0) }

    try presentPopup(
      runtime, popupID: "popup-1", extensionID: extensionA, tabID: "tab-a", profileID: profileA)
    try sendTabClosed(runtime, tabID: "tab-a", windowID: windowA, profileID: profileA)
    #expect(closed == ["popup-1"])

    // Missing popup view on tab close also closes the popup.
    try presentPopup(
      runtime, popupID: "popup-2", extensionID: extensionA, tabID: "tab-other-window",
      profileID: profileA)
    runtime.popupViews.removeValue(forKey: "popup-2")
    try sendTabClosed(runtime, tabID: "tab-other-window", windowID: windowB, profileID: profileA)
    #expect(closed == ["popup-1", "popup-2"])
  }

  @Test func navigationStartedKeepsPopupOpen() throws {
    let runtime = try configuredRuntime(
      tabs: [("tab-a", windowA, profileA)],
      selectedTabs: [windowA: "tab-a"]
    )
    runtime.popupViews["popup-1"] = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
    var closed: [String] = []
    runtime.onExtensionPopupClosed = { closed.append($0) }

    try presentPopup(
      runtime, popupID: "popup-1", extensionID: extensionA, tabID: "tab-a", profileID: profileA)
    try sendEvent(
      runtime, kind: SHAAR_EVENT_NAVIGATION, tabID: "tab-a", windowID: windowA, profileID: profileA,
      payload: ["schemaVersion": 1, "phase": "started"]
    )
    #expect(closed.isEmpty)
  }

  @Test func manageExtensionsDisableAndUninstallCloseOnlyMatchingPopups() throws {
    let runtime = try configuredRuntime(
      tabs: [
        ("tab-a", windowA, profileA),
        ("tab-b", windowB, profileA),
      ],
      selectedTabs: [windowA: "tab-a", windowB: "tab-b"]
    )
    runtime.popupViews["popup-a"] = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
    runtime.popupViews["popup-b"] = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
    var closed: [String] = []
    runtime.onExtensionPopupClosed = { closed.append($0) }

    try presentPopup(
      runtime, popupID: "popup-a", extensionID: extensionA, tabID: "tab-a", profileID: profileA)
    try presentPopup(
      runtime, popupID: "popup-b", extensionID: extensionB, tabID: "tab-b", profileID: profileA)

    // Enabling does not close the popup.
    nonisolated(unsafe) var enableResult: String?
    runtime.manageExtensions(
      forProfileID: profileA, operation: .setEnabled, extensionID: extensionA, enabled: true
    ) { enableResult = $0 }
    #expect(enableResult == "true")
    #expect(closed.isEmpty)

    // Disabling closes extensionA popup only.
    nonisolated(unsafe) var disableResult: String?
    runtime.manageExtensions(
      forProfileID: profileA.lowercased(), operation: .setEnabled, extensionID: extensionA,
      enabled: false
    ) { disableResult = $0 }
    #expect(disableResult == "true")
    #expect(closed == ["popup-a"])

    // Uninstalling closes extensionB popup.
    nonisolated(unsafe) var uninstallResult: String?
    runtime.manageExtensions(
      forProfileID: profileA, operation: .uninstall, extensionID: extensionB, enabled: false
    ) { uninstallResult = $0 }
    #expect(uninstallResult == "true")
    #expect(closed == ["popup-a", "popup-b"])
  }

  @Test func submitExtensionManageClosesPopupOnDisableOrUninstall() throws {
    let runtime = try configuredRuntime(
      tabs: [("tab-a", windowA, profileA)],
      selectedTabs: [windowA: "tab-a"]
    )
    runtime.popupViews["popup-a"] = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
    var closed: [String] = []
    runtime.onExtensionPopupClosed = { closed.append($0) }

    try presentPopup(
      runtime, popupID: "popup-a", extensionID: extensionA, tabID: "tab-a", profileID: profileA)

    // Enabling leaves popup open.
    nonisolated(unsafe) var enableCode: Int = -1
    runtime.submitExtensionManage(
      forProfileID: profileA, tabID: "tab-a",
      payload: [
        "schemaVersion": 1, "action": "setEnabled", "extensionId": extensionA, "enabled": true,
      ]
    ) { _, code in enableCode = code }
    #expect(enableCode == Int(SHAAR_OK.rawValue))
    #expect(closed.isEmpty)

    // Failed engine reply leaves popup open.
    runtime.submitHandler = { _ in (true, nil, SHAAR_CHROMIUM_ERROR) }
    nonisolated(unsafe) var failedCode: Int = -1
    runtime.submitExtensionManage(
      forProfileID: profileA, tabID: "tab-a",
      payload: ["schemaVersion": 1, "action": "uninstall", "extensionId": extensionA]
    ) { _, code in failedCode = code }
    #expect(failedCode == Int(SHAAR_CHROMIUM_ERROR.rawValue))
    #expect(closed.isEmpty)

    // Disabling closes popup.
    runtime.submitHandler = nil
    runtime.submitExtensionManage(
      forProfileID: profileA, tabID: "tab-a",
      payload: [
        "schemaVersion": 1, "action": "setEnabled", "extensionId": extensionA, "enabled": false,
      ]
    ) { _, _ in }
    #expect(closed == ["popup-a"])

    // Uninstalling closes reopened popup.
    try presentPopup(
      runtime, popupID: "popup-a", extensionID: extensionA, tabID: "tab-a", profileID: profileA)
    runtime.submitExtensionManage(
      forProfileID: profileA.lowercased(), tabID: "tab-a",
      payload: ["schemaVersion": 1, "action": "uninstall", "extensionId": extensionA]
    ) { _, _ in }
    #expect(closed == ["popup-a", "popup-a"])
  }

  @Test func selectedAndRemainingTabHelpersHandleEdgeCases() throws {
    let runtime = try configuredRuntime(
      tabs: [
        ("tab-a", windowA, profileA),
        ("tab-b", windowA, profileB),
      ],
      selectedTabs: [windowA: "tab-a"]
    )

    #expect(
      try selectedTabID(runtime, windowID: "", profileID: profileA, excluding: "tab-x") == nil)
    #expect(try selectedTabID(runtime, windowID: windowA, profileID: "", excluding: "tab-x") == nil)
    #expect(
      try selectedTabID(runtime, windowID: windowA, profileID: profileA, excluding: "tab-a") == nil)
    #expect(
      try selectedTabID(runtime, windowID: windowA, profileID: profileB, excluding: "tab-x") == nil)
    #expect(
      try selectedTabID(
        runtime, windowID: windowA, profileID: profileA.lowercased(), excluding: "tab-x")
        == "tab-a")

    #expect(
      try hasRemainingTab(runtime, windowID: "", profileID: profileA, excluding: "tab-x") == false)
    #expect(
      try hasRemainingTab(runtime, windowID: windowA, profileID: "", excluding: "tab-x") == false)
    #expect(
      try hasRemainingTab(runtime, windowID: windowA, profileID: profileA, excluding: "tab-a")
        == false)
    #expect(
      try hasRemainingTab(
        runtime, windowID: windowA, profileID: profileB.lowercased(), excluding: "tab-a")
        == true)

    // Empty arguments to shaarClosePopupsForExtensionID:profileID: are safe no-ops.
    try closePopupsForExtension(runtime, extensionID: "", profileID: profileA)
    try closePopupsForExtension(runtime, extensionID: extensionA, profileID: "")
  }

  // MARK: - Helpers

  private func configuredRuntime(
    tabs: [(id: String, windowID: String, profileID: String)],
    selectedTabs: [String: String]
  ) throws -> ExtensionPopupBridgeRuntime {
    let runtime = ExtensionPopupBridgeRuntime()
    let tabHandles = NSMutableDictionary()
    let tabWindows = NSMutableDictionary()
    let tabProfiles = NSMutableDictionary()
    for (index, tab) in tabs.enumerated() {
      let ptr = UnsafeMutableRawPointer(bitPattern: 0x200 + index + 1)!
      tabHandles[tab.id] = NSValue(pointer: ptr)
      tabWindows[tab.id] = tab.windowID
      tabProfiles[tab.id] = tab.profileID
    }
    let windows = NSMutableDictionary()
    let profiles = NSMutableDictionary()
    for (index, tab) in tabs.enumerated() {
      if windows[tab.windowID] == nil {
        windows[tab.windowID] = NSValue(
          pointer: UnsafeMutableRawPointer(bitPattern: 0x300 + index + 1)!)
      }
      if profiles[tab.profileID] == nil {
        profiles[tab.profileID] = NSValue(
          pointer: UnsafeMutableRawPointer(bitPattern: 0x400 + index + 1)!)
      }
    }
    try setIvar(runtime, "_shaarTabs", tabHandles)
    try setIvar(runtime, "_shaarTabWindows", tabWindows)
    try setIvar(runtime, "_shaarTabProfiles", tabProfiles)
    try setIvar(runtime, "_shaarWindows", windows)
    try setIvar(runtime, "_shaarProfiles", profiles)
    try setIvar(runtime, "_shaarSelectedTabs", NSMutableDictionary(dictionary: selectedTabs))
    return runtime
  }

  private func setIvar(_ object: AnyObject, _ name: String, _ value: AnyObject) throws {
    let ivar = try #require(
      name.withCString { class_getInstanceVariable(ARCShaarRuntime.self, $0) })
    object_setIvar(object, ivar, value)
  }

  private func presentPopup(
    _ runtime: ARCShaarRuntime, popupID: String, extensionID: String, tabID: String,
    profileID: String
  ) throws {
    let selector = NSSelectorFromString("shaarPresentExtensionPopup:extensionID:tabID:profileID:")
    let method = try #require(class_getInstanceMethod(ARCShaarRuntime.self, selector))
    typealias Fn =
      @convention(c) (AnyObject, Selector, NSDictionary, NSString, NSString, NSString) -> Void
    let fn = unsafeBitCast(method_getImplementation(method), to: Fn.self)
    fn(
      runtime, selector, ["popupId": popupID] as NSDictionary, extensionID as NSString,
      tabID as NSString, profileID as NSString)
  }

  private func reconcilePopup(
    _ runtime: ARCShaarRuntime, windowID: String, selectedTabID: String?, profileID: String?
  ) throws {
    let selector = NSSelectorFromString(
      "shaarReconcileExtensionPopupForWindowID:selectedTabID:profileID:")
    let method = try #require(class_getInstanceMethod(ARCShaarRuntime.self, selector))
    typealias Fn = @convention(c) (AnyObject, Selector, NSString, NSString?, NSString?) -> Void
    let fn = unsafeBitCast(method_getImplementation(method), to: Fn.self)
    fn(runtime, selector, windowID as NSString, selectedTabID as NSString?, profileID as NSString?)
  }

  private func popupOwner(_ runtime: ARCShaarRuntime, popupID: String) throws -> [String: Any]? {
    let selector = NSSelectorFromString("shaarExtensionPopupOwnerForID:")
    guard runtime.responds(to: selector) else { return nil }
    return runtime.perform(selector, with: popupID)?.takeUnretainedValue() as? [String: Any]
  }

  private func selectedTabID(
    _ runtime: ARCShaarRuntime, windowID: String, profileID: String, excluding: String
  ) throws -> String? {
    let selector = NSSelectorFromString("shaarSelectedTabIDForWindowID:profileID:excludingTabID:")
    let method = try #require(class_getInstanceMethod(ARCShaarRuntime.self, selector))
    typealias Fn = @convention(c) (AnyObject, Selector, NSString, NSString, NSString) -> NSString?
    let fn = unsafeBitCast(method_getImplementation(method), to: Fn.self)
    return fn(runtime, selector, windowID as NSString, profileID as NSString, excluding as NSString)
      as String?
  }

  private func hasRemainingTab(
    _ runtime: ARCShaarRuntime, windowID: String, profileID: String, excluding: String
  ) throws -> Bool {
    let selector = NSSelectorFromString("shaarHasRemainingTabInWindowID:profileID:excludingTabID:")
    let method = try #require(class_getInstanceMethod(ARCShaarRuntime.self, selector))
    typealias Fn = @convention(c) (AnyObject, Selector, NSString, NSString, NSString) -> ObjCBool
    let fn = unsafeBitCast(method_getImplementation(method), to: Fn.self)
    return fn(runtime, selector, windowID as NSString, profileID as NSString, excluding as NSString)
      .boolValue
  }

  private func closePopupsForExtension(
    _ runtime: ARCShaarRuntime, extensionID: String, profileID: String
  ) throws {
    let selector = NSSelectorFromString("shaarClosePopupsForExtensionID:profileID:")
    let method = try #require(class_getInstanceMethod(ARCShaarRuntime.self, selector))
    typealias Fn = @convention(c) (AnyObject, Selector, NSString, NSString) -> Void
    let fn = unsafeBitCast(method_getImplementation(method), to: Fn.self)
    fn(runtime, selector, extensionID as NSString, profileID as NSString)
  }

  @Test func engineTabActivationRebindsPopupOnSameProfile() throws {
    let runtime = try configuredRuntime(
      tabs: [
        ("tab-a", "win-1", "alpha"),
        ("tab-b", "win-1", "alpha"),
      ],
      selectedTabs: ["win-1": "tab-a"]
    )
    runtime.popupViews["popup-1"] = NSView()
    try presentPopup(
      runtime, popupID: "popup-1", extensionID: "ext-1", tabID: "tab-a", profileID: "alpha")

    try sendTabActivated(runtime, tabID: "tab-b", windowID: "win-1", profileID: "alpha")

    let owner = try popupOwner(runtime, popupID: "popup-1")
    #expect(owner?["tabID"] as? String == "tab-b")
    #expect(owner?["windowID"] as? String == "win-1")
    #expect(owner?["profileID"] as? String == "alpha")
    let closes = runtime.submitted.filter { $0.operation == SHAAR_OP_EXTENSION_POPUP_CLOSE }
    #expect(closes.isEmpty)
  }

  @Test func engineTabActivationClosesPopupOnDifferentProfile() throws {
    let runtime = try configuredRuntime(
      tabs: [
        ("tab-a", "win-1", "alpha"),
        ("tab-beta", "win-1", "beta"),
      ],
      selectedTabs: ["win-1": "tab-a"]
    )
    runtime.popupViews["popup-1"] = NSView()
    try presentPopup(
      runtime, popupID: "popup-1", extensionID: "ext-1", tabID: "tab-a", profileID: "alpha")

    try sendTabActivated(runtime, tabID: "tab-beta", windowID: "win-1", profileID: "beta")

    #expect(try popupOwner(runtime, popupID: "popup-1") == nil)
    let closes = runtime.submitted.filter { $0.operation == SHAAR_OP_EXTENSION_POPUP_CLOSE }
    #expect(closes.count == 1)
    #expect(closes.first?.payload["popupId"] as? String == "popup-1")
  }

  private func sendTabActivated(
    _ runtime: ARCShaarRuntime, tabID: String, windowID: String, profileID: String
  ) throws {
    let payloadObject: [String: Any] = [
      "schemaVersion": 1, "kind": "activated", "source": "engine",
    ]
    let payload = try JSONSerialization.data(withJSONObject: payloadObject)
    let selector = NSSelectorFromString("handleWindowAndTabEvent:kind:payload:tabID:profileID:")
    let method = try #require(class_getInstanceMethod(ARCShaarRuntime.self, selector))
    typealias Fn =
      @convention(c) (
        AnyObject, Selector, UnsafePointer<shaar_event>, NSString, NSDictionary, NSString, NSString
      ) -> Void
    let fn = unsafeBitCast(method_getImplementation(method), to: Fn.self)
    let profile = Array(profileID.utf8)
    let window = Array(windowID.utf8)
    let tab = Array(tabID.utf8)
    payload.withUnsafeBytes { rawBuffer in
      let bytes = rawBuffer.bindMemory(to: CChar.self)
      profile.withUnsafeBufferPointer { profileBytes in
        window.withUnsafeBufferPointer { windowBytes in
          tab.withUnsafeBufferPointer { tabBytes in
            var event = shaar_event()
            event.size = UInt32(MemoryLayout<shaar_event>.size)
            event.kind = SHAAR_EVENT_TAB
            event.profile_id = shaar_bytes(
              data: profileBytes.baseAddress.map {
                UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self)
              }, size: profileBytes.count)
            event.window_id = shaar_bytes(
              data: windowBytes.baseAddress.map {
                UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self)
              }, size: windowBytes.count)
            event.tab_id = shaar_bytes(
              data: tabBytes.baseAddress.map {
                UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self)
              }, size: tabBytes.count)
            event.payload_json = shaar_bytes(data: bytes.baseAddress, size: bytes.count)
            fn(
              runtime, selector, &event, "activated" as NSString, payloadObject as NSDictionary,
              tabID as NSString, profileID as NSString)
          }
        }
      }
    }
  }

  private func sendTabClosed(
    _ runtime: ARCShaarRuntime, tabID: String, windowID: String, profileID: String
  ) throws {
    try sendEvent(
      runtime, kind: SHAAR_EVENT_TAB, tabID: tabID, windowID: windowID, profileID: profileID,
      payload: ["schemaVersion": 1, "kind": "closed"]
    )
  }

  private func sendEvent(
    _ runtime: ARCShaarRuntime, kind: shaar_event_kind, tabID: String, windowID: String,
    profileID: String, payload payloadObject: [String: Any]
  ) throws {
    let payload = try JSONSerialization.data(withJSONObject: payloadObject)
    let selector = NSSelectorFromString("shaarExtensionEvent:payload:")
    let method = try #require(class_getInstanceMethod(ARCShaarRuntime.self, selector))
    typealias Fn =
      @convention(c) (AnyObject, Selector, UnsafePointer<shaar_event>, NSDictionary) -> Void
    let fn = unsafeBitCast(method_getImplementation(method), to: Fn.self)
    let profile = Array(profileID.utf8)
    let window = Array(windowID.utf8)
    let tab = Array(tabID.utf8)
    payload.withUnsafeBytes { rawBuffer in
      let bytes = rawBuffer.bindMemory(to: CChar.self)
      profile.withUnsafeBufferPointer { profileBytes in
        window.withUnsafeBufferPointer { windowBytes in
          tab.withUnsafeBufferPointer { tabBytes in
            var event = shaar_event()
            event.size = UInt32(MemoryLayout<shaar_event>.size)
            event.kind = kind
            event.profile_id = shaar_bytes(
              data: profileBytes.baseAddress.map {
                UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self)
              }, size: profileBytes.count)
            event.window_id = shaar_bytes(
              data: windowBytes.baseAddress.map {
                UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self)
              }, size: windowBytes.count)
            event.tab_id = shaar_bytes(
              data: tabBytes.baseAddress.map {
                UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self)
              }, size: tabBytes.count)
            event.payload_json = shaar_bytes(data: bytes.baseAddress, size: bytes.count)
            fn(runtime, selector, &event, payloadObject as NSDictionary)
          }
        }
      }
    }
  }
}

private final class ExtensionPopupBridgeRuntime: ARCShaarRuntime {
  struct SubmittedOperation {
    let operation: shaar_operation
    let profileID: String
    let tabID: String?
    let allowsProfileOnly: Bool
    let payload: [String: Any]
  }

  var popupViews: [String: NSView] = [:]
  var submitted: [SubmittedOperation] = []
  var submitHandler:
    ((SubmittedOperation) -> (accepted: Bool, json: String?, code: shaar_error_code))?

  @objc(shaarDevToolsOwnsTabID:profileID:windowID:)
  func testDevToolsOwns(tabID: String, profileID: String, windowID: String) -> Bool {
    self.windowID(forTabID: tabID) == windowID && self.profileID(forTabID: tabID) == profileID
  }

  @objc(shaarExtensionPopupViewForID:windowID:)
  func testPopupView(forID popupID: String, windowID: String) -> NSView? {
    popupViews[popupID]
  }

  @objc(
    shaarSubmitExtensionOperation:profileID:tabID:allowsProfileOnly:payload:completion:syncCode:
  )
  func testSubmitExtensionOperation(
    _ operation: shaar_operation,
    profileID: String,
    tabID: String?,
    allowsProfileOnly: Bool,
    payload: NSDictionary,
    completion: ((String?, shaar_error_code) -> Void)?,
    syncCode: UnsafeMutablePointer<shaar_error_code>?
  ) -> Bool {
    let dict = payload as? [String: Any] ?? [:]
    let record = SubmittedOperation(
      operation: operation,
      profileID: profileID,
      tabID: tabID,
      allowsProfileOnly: allowsProfileOnly,
      payload: dict)
    submitted.append(record)
    let outcome = submitHandler?(record) ?? (true, "{}", SHAAR_OK)
    if !outcome.accepted {
      syncCode?.pointee = outcome.code
      return false
    }
    completion?(outcome.json, outcome.code)
    return true
  }
}
