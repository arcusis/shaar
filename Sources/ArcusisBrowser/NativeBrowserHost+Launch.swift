// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppIntents
import AppKit
import BrowserCore
import ChromiumBridge
import CoreServices

extension NativeBrowserHost {
  enum LaunchResult {
    case exited(Int32)
    case restart
  }

  /// Chromium launches the alert service by executable path. A fresh install
  /// may not have registered its nested app when the first alert arrives.
  static func registerAlertHelper(
    in framework: URL, using register: (URL, Bool) -> OSStatus = { LSRegisterURL($0 as CFURL, $1) }
  ) {
    let framework = framework.resolvingSymlinksInPath()
    let helper = framework.appending(
      path: "Versions/Current/Helpers/Shaar Helper (Aperitif Alerts).app",
      directoryHint: .isDirectory
    ).resolvingSymlinksInPath()
    guard helper.pathComponents.starts(with: framework.pathComponents),
      Bundle(url: helper)?.bundleIdentifier == "com.arcusis.shaar.helper.aperitif.alerts"
    else { return }
    let status = register(helper, true)
    if status != noErr {
      NSLog("Could not register the alert helper with Launch Services (%d)", status)
    }
  }

  static func makeRuntime(frameworkURL: URL) throws -> ARCChromiumRuntime {
    try ARCShaarRuntime(frameworkURL: frameworkURL)
  }

  /// Before the first profile opens, so that each one hears the time when it does.
  private static func keepHistoryAsChosen(
    runtime: ARCChromiumRuntime, preferences: BrowserPreferencesStore,
    workspace: BrowserWorkspaceStore
  ) {
    Task {
      await HistoryKeepTime.apply(
        from: preferences, runtime: runtime, workspace: workspace,
        everyDay: NotificationCenter.default.notifications(named: .NSCalendarDayChanged)
          .map { _ in })
    }
  }

  static func run(frameworkURL: URL) -> LaunchResult {
    BrowserLanguage.applyToCurrentProcess()
    let launchLanguage = BrowserLanguage.currentLaunchLanguage
    ARCConfigureLocalization(BrowserLocalization.resourceBundleURL, launchLanguage.localeIdentifier)
    do {
      let directory = URL.applicationSupportDirectory.appending(
        path: ProductIdentity.dataFolderName, directoryHint: .isDirectory)
      let firstRunMarker = try FirstRunState.pendingMarker(in: directory)
      let lock = try WorkspaceProcessLock(directory: directory)
      let workspace = try BrowserWorkspaceStore(
        file: WorkspaceFile(
          url: directory.appending(path: "workspace.json"),
          legacySessionURL: directory.appending(path: "session.json")),
        initialSession: .newUser(),
        faviconCache: FaviconCache(
          directory: directory.appending(path: "favicons", directoryHint: .isDirectory)),
        closedTabArchive: ClosedTabArchive(url: directory.appending(path: "closed-tabs.sqlite")))
      let preferences = BrowserPreferencesStore(
        fileURL: directory.appending(path: "preferences.json"))
      let runtime = try makeRuntime(frameworkURL: frameworkURL)
      #if !SHAAR_APPSTORE
        registerAlertHelper(in: frameworkURL)
      #endif
      runtime.languageIdentifier = launchLanguage.localeIdentifier
      BrowserSettingsAppearance.apply(
        UserDefaults.standard.string(forKey: "settingsAppearance") ?? "system")
      let sharedExtensions = SharedExtensionSettingsModel.make(
        runtime: runtime, dataDirectory: directory, workspace: workspace,
        preferences: preferences)
      let host = NativeBrowserHost(
        events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
        preferences: preferences, sharedExtensions: sharedExtensions,
        firstRunMarker: firstRunMarker)
      NSAppleEventManager.shared().setEventHandler(
        host, andSelector: #selector(handleURL(_:reply:)),
        forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
      host.handle(
        AEEventID(kAEOpenDocuments), with: #selector(handleOpenDocuments(_:reply:)))
      runtime.onReady = { [weak host] in
        BrowserSettingsAppearance.apply(
          UserDefaults.standard.string(forKey: "settingsAppearance") ?? "system")
        // The user started Shaar, so its windows come in front of the other programs.
        if !BackgroundStart.isThisOne { NSApp.activate() }
        #if !SHAAR_APPSTORE
          host?.installMainBundleUpdater()
        #endif
        do {
          host?.installApplicationDelegate()
          keepHistoryAsChosen(runtime: runtime, preferences: preferences, workspace: workspace)
          // Let AppKit commit the restored windows before touching the legacy cache.
          CATransaction.begin()
          CATransaction.setCompletionBlock {
            DispatchQueue.global(qos: .utility).async {
              InspectorScreenshotCache().purgeLegacyScreenshotsOnce()
            }
          }
          defer { CATransaction.commit() }
          try host?.restore()
          if let host {
            ShaarIntentRouter.start(in: host)
            ShaarAppShortcuts.updateAppShortcutParameters()
            #if !SHAAR_APPSTORE
              ZermLinkControl.shared.start(host: host)
            #endif
          }
          workspace.startSpotlight(ShaarSpotlightIndexer(index: SystemSpotlightIndex()))
          host?.installReopenHandler()
        } catch {
          host?.startupFailed = true
          host?.report(error)
          host?.events.quit()
        }
      }
      return withExtendedLifetime((host, lock)) {
        let code = runtime.run(
          withDataDirectory: directory.appending(path: "Chromium"), testing: false)
        ShaarIntentRouter.stop()
        host.detach()
        // Saves run on a background queue; the process must not exit before the last one lands.
        let flushed: Bool
        do {
          try workspace.flushSaves()
          flushed = true
        } catch {
          flushed = false
        }
        preferences.flush()
        // Only a healthy run whose saves landed is clean. A failed startup, non-zero exit,
        // or failed flush keeps the marker so the next launch can offer session recovery.
        if !host.startupFailed && code == 0 && flushed {
          workspace.markCleanShutdown()
        }
        return host.restartRequested ? .restart : .exited(host.startupFailed ? 1 : code)
      }
    } catch {
      FileHandle.standardError.write(Data("\(StartupFailureMessage.text(for: error))\n".utf8))
      return .exited(1)
    }
  }
}
