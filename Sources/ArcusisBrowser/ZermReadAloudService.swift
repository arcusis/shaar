// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import Foundation

  /// Discovers and invokes Zerm's macOS "Read Aloud with Zerm" service without touching the user's
  /// general clipboard (`NSPasteboard.general`). Direct edition only (`#if !SHAAR_APPSTORE`).
  struct ZermReadAloudService: Sendable {
    static let bundleIdentifier = "com.arcusis.zerm"
    static let serviceName = "Read Aloud with Zerm"

    static let live = ZermReadAloudService()

    private let locateApp: @Sendable (String) -> URL?
    private let isAppRunning: @Sendable (String) -> Bool
    private let launchInBackground: @Sendable (URL) async -> Bool
    private let performService: @MainActor @Sendable (String, NSPasteboard) -> Bool

    init(
      locateApp: @escaping @Sendable (String) -> URL? = {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
      },
      isAppRunning: @escaping @Sendable (String) -> Bool = { bundleID in
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
      },
      launchInBackground: @escaping @Sendable (URL) async -> Bool = { appURL in
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        do {
          _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
          return true
        } catch {
          return false
        }
      },
      performService: @escaping @MainActor @Sendable (String, NSPasteboard) -> Bool = {
        NSPerformService($0, $1)
      }
    ) {
      self.locateApp = locateApp
      self.isAppRunning = isAppRunning
      self.launchInBackground = launchInBackground
      self.performService = performService
    }

    /// True only when `com.arcusis.zerm` is installed AND its `Info.plist` `NSServices` declares
    /// `"Read Aloud with Zerm"`.
    var isAvailable: Bool {
      guard let appURL = locateApp(Self.bundleIdentifier) else { return false }
      return Self.bundleDeclaresService(at: appURL, named: Self.serviceName)
    }

    static func bundleDeclaresService(at appURL: URL, named serviceName: String) -> Bool {
      let infoPlistURL = appURL.appending(path: "Contents/Info.plist")
      guard let data = try? Data(contentsOf: infoPlistURL),
        let plist = try? PropertyListSerialization.propertyList(
          from: data, options: [], format: nil) as? [String: Any],
        let services = plist["NSServices"] as? [[String: Any]]
      else { return false }
      return services.contains { entry in
        guard let menuItem = entry["NSMenuItem"] as? [String: Any] else { return false }
        return menuItem["default"] as? String == serviceName
      }
    }

    /// Launches Zerm in the background if not yet running, then invokes `NSPerformService` using a
    /// temporary unique pasteboard that is released immediately afterwards (including on failure),
    /// never touching `NSPasteboard.general`.
    @MainActor @discardableResult
    func readAloud(_ text: String) async -> Bool {
      guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
      guard let appURL = locateApp(Self.bundleIdentifier),
        Self.bundleDeclaresService(at: appURL, named: Self.serviceName)
      else { return false }

      if !isAppRunning(Self.bundleIdentifier) {
        guard await launchInBackground(appURL) else { return false }
      }

      let pasteboard = NSPasteboard.withUniqueName()
      defer { pasteboard.releaseGlobally() }
      pasteboard.clearContents()
      guard pasteboard.setString(text, forType: .string) else { return false }
      return performService(Self.serviceName, pasteboard)
    }
  }
#endif
