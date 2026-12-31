// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct BrowserSettingsControllerTests {
  @Test func siteAccessUsesFocusedWindowOnlyForItsSelectedProfile() throws {
    let workspace = try BrowserWorkspaceStore(initialSession: .fresh())
    let firstWindowID = try #require(workspace.workspace.windows.first?.id)
    let secondWindowID = try workspace.newWindow(from: firstWindowID)
    let firstStore = try #require(workspace.stores[firstWindowID])
    let secondStore = try #require(workspace.stores[secondWindowID])
    let firstProfile = firstStore.session.profiles[0].id
    let secondProfile = try #require(firstStore.session.profiles.dropFirst().first?.id)
    let secondSpace = try #require(
      secondStore.session.spaces.first { $0.profileID == secondProfile }?.id)
    secondStore.perform(.space(secondSpace))
    try workspace.focusWindow(firstWindowID)

    let state = BrowserSettingsState(
      workspace: workspace, preferences: BrowserPreferencesStore())

    #expect(
      state.browserStoreForSiteAccess(profileID: firstProfile, keyWindow: nil) === firstStore)
    #expect(
      state.browserStoreForSiteAccess(profileID: secondProfile, keyWindow: nil) == nil)
  }

  @Test func extensionInstallSheetNotifiesPresentedAndDismissedWhenNoSheetRemains() throws {
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://example.test")!))
    let tabID = try #require(store.session.selectedPage?.tab.id)
    let profileID = store.session.selectedSpace.profileID
    let ext = try #require(
      BrowserExtension(
        id: String(repeating: "a", count: 32), name: "Local Dev", version: "1.0.0"))
    let request = try #require(
      ExtensionInstallRequest(
        id: "req-1", profileID: profileID, tabID: tabID,
        sourceURL: URL(string: "https://example.test")!,
        browserExtension: ext, kind: .install, permissions: []))

    var presented = 0
    var dismissed = 0
    store.onExtensionInstallSheetPresented = { presented += 1 }
    store.onExtensionInstallSheetDismissed = { dismissed += 1 }

    #expect(store.requestInstallation(request))
    #expect(presented == 1)
    #expect(dismissed == 0)

    store.resolveInstallation(request.id, accepted: true)
    store.sheetDidDismiss()
    #expect(dismissed == 1)

    // Dismissing again without another install sheet does not fire a duplicate callback.
    store.sheetDidDismiss()
    #expect(dismissed == 1)
  }

  @Test func extensionInstallSheetDoesNotRestoreFocusWhileAnotherSheetIsQueued() throws {
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://example.test")!))
    let tabID = try #require(store.session.selectedPage?.tab.id)
    let profileID = store.session.selectedSpace.profileID
    let ext1 = try #require(
      BrowserExtension(
        id: String(repeating: "a", count: 32), name: "First", version: "1.0.0"))
    let ext2 = try #require(
      BrowserExtension(
        id: String(repeating: "b", count: 32), name: "Second", version: "1.0.0"))
    let first = try #require(
      ExtensionInstallRequest(
        id: "req-1", profileID: profileID, tabID: tabID,
        sourceURL: URL(string: "https://example.test")!,
        browserExtension: ext1, kind: .install, permissions: []))
    let second = try #require(
      ExtensionInstallRequest(
        id: "req-2", profileID: profileID, tabID: tabID,
        sourceURL: URL(string: "https://example.test")!,
        browserExtension: ext2, kind: .install, permissions: []))

    var dismissed = 0
    store.onExtensionInstallSheetDismissed = { dismissed += 1 }

    #expect(store.requestInstallation(first))
    #expect(store.requestInstallation(second))
    store.resolveInstallation(first.id, accepted: true)
    store.sheetDidDismiss()
    #expect(dismissed == 0)

    store.resolveInstallation(second.id, accepted: false)
    store.sheetDidDismiss()
    #expect(dismissed == 1)
  }

  @Test func settingsFocusRestorationMatchesOnlyVisibleKeySettingsWindow() throws {
    let settingsWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
      styleMask: [.titled], backing: .buffered, defer: false)
    let browserWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
      styleMask: [.titled], backing: .buffered, defer: false)

    #expect(
      NativeBrowserHost.shouldRestoreSettingsFocusAfterExtensionInstall(
        settingsWindow: settingsWindow, isSettingsVisible: true, keyWindow: settingsWindow,
        isAppActive: true))
    #expect(
      !NativeBrowserHost.shouldRestoreSettingsFocusAfterExtensionInstall(
        settingsWindow: settingsWindow, isSettingsVisible: true, keyWindow: settingsWindow,
        isAppActive: false))
    #expect(
      !NativeBrowserHost.shouldRestoreSettingsFocusAfterExtensionInstall(
        settingsWindow: settingsWindow, isSettingsVisible: false, keyWindow: settingsWindow,
        isAppActive: true))
    #expect(
      !NativeBrowserHost.shouldRestoreSettingsFocusAfterExtensionInstall(
        settingsWindow: settingsWindow, isSettingsVisible: true, keyWindow: browserWindow,
        isAppActive: true))
    #expect(
      !NativeBrowserHost.shouldRestoreSettingsFocusAfterExtensionInstall(
        settingsWindow: nil, isSettingsVisible: true, keyWindow: browserWindow, isAppActive: true))
  }

  @Test func settingsControllerFocusIfVisibleFocusesOnlyVisibleWindow() throws {
    let workspace = try BrowserWorkspaceStore(initialSession: .fresh())
    let controller = BrowserSettingsController(
      workspace: workspace, preferences: BrowserPreferencesStore(), presentation: .hiddenProbe)
    controller.show()
    defer { controller.close() }
    let window = try #require(controller.window)

    var focused: NSWindow?
    controller.focusIfVisible(
      isAppActive: true, isWindowVisible: { _ in true }, makeKeyAndOrderFront: { focused = $0 })
    #expect(focused === window)

    focused = nil
    controller.focusIfVisible(
      isAppActive: true, isWindowVisible: { _ in false }, makeKeyAndOrderFront: { focused = $0 })
    #expect(focused == nil)
  }

  @Test func reloadingUnpackedExtensionDoesNotStealFocusWhenAnotherWindowIsKey() throws {
    let workspace = try BrowserWorkspaceStore(initialSession: .fresh())
    let profileID = try #require(workspace.workspace.catalog.profiles.first?.id)
    let controller = BrowserSettingsController(
      workspace: workspace, preferences: BrowserPreferencesStore(), presentation: .hiddenProbe)
    controller.show()
    defer { controller.close() }
    let settingsWindow = try #require(controller.window)
    let otherWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
      styleMask: [.titled], backing: .buffered, defer: false)

    var focused: NSWindow?
    controller.focusIfVisible(
      wasKeyWindow: false, isAppActive: true, isWindowVisible: { _ in true },
      makeKeyAndOrderFront: { focused = $0 })
    #expect(focused == nil)

    controller.focusIfVisible(
      wasKeyWindow: true, isAppActive: false, isWindowVisible: { _ in true },
      makeKeyAndOrderFront: { focused = $0 })
    #expect(focused == nil)

    controller.focusIfVisible(
      wasKeyWindow: true, isAppActive: true, isWindowVisible: { _ in true },
      makeKeyAndOrderFront: { focused = $0 })
    #expect(focused === settingsWindow)

    // Reloading while another window is key must leave focus untouched.
    var focusAttempts = 0
    controller.state.onUnpackedExtensionLoad = { hadFocus in
      if hadFocus { focusAttempts += 1 }
    }
    controller.state.reloadUnpackedExtension(
      String(repeating: "a", count: 32), for: profileID,
      keyWindow: { otherWindow }, isAppActive: { true })
    #expect(focusAttempts == 0)

    // Reloading while Settings is key and app is active allows focus restoration.
    controller.state.reloadUnpackedExtension(
      String(repeating: "a", count: 32), for: profileID,
      keyWindow: { settingsWindow }, isAppActive: { true })
    #expect(focusAttempts == 1)

    // Reloading while app is inactive must not steal focus.
    controller.state.reloadUnpackedExtension(
      String(repeating: "a", count: 32), for: profileID,
      keyWindow: { settingsWindow }, isAppActive: { false })
    #expect(focusAttempts == 1)
  }
}
