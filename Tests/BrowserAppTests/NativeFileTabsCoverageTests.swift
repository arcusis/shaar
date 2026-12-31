// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import Foundation
import Observation
import Quartz
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite(.serialized) @MainActor
struct NativeFileTabsCoverageTests {
  // MARK: - Fixtures

  private func makeTempDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(
      path: "shaar-native-file-tabs-cov-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.resolvingSymlinksInPath().standardizedFileURL
  }

  private func makeFile(
    in dir: URL, name: String, data: Data = Data("fixture content\n".utf8)
  ) throws -> URL {
    let file = dir.appending(path: name)
    try data.write(to: file)
    return file.resolvingSymlinksInPath().standardizedFileURL
  }

  private func makeFixture(
    session: BrowserSession = .fresh(),
    windowID: String = "native-file-tabs-cov-window",
    runtime: NativeFileCoverageSpyRuntime = NativeFileCoverageSpyRuntime()
  ) throws -> (store: BrowserStore, engine: BrowserEngine, runtime: NativeFileCoverageSpyRuntime) {
    runtime.openWindowIDs.insert(windowID)
    let store = BrowserStore(session: session)
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: windowID, store: store,
      presentsNativePanels: false)
    return (store, engine, runtime)
  }

  private func buttons(in page: UnseenPage, labeled label: String) -> [UnseenPage.Element] {
    page.elements.filter { $0.role == .button && $0.text == label }
  }

  // MARK: - 1. FileViewerStrings Across All Reasons & Surfaces

  @Test func fileViewerStringsCoversAllReasonsAndSurfaces() {
    let url = URL(fileURLWithPath: "/tmp/sample.bin")
    let withApp = FileViewerResolution(
      url: url, engine: .message(.unsupported), byteCount: 128,
      isCSVTruncatedPreview: false, isOfficeOrIWork: false, defaultAppName: "Preview")
    let withoutApp = FileViewerResolution(
      url: url, engine: .message(.unsupported), byteCount: 128,
      isCSVTruncatedPreview: false, isOfficeOrIWork: false, defaultAppName: nil)
    let emptyApp = FileViewerResolution(
      url: url, engine: .message(.unsupported), byteCount: 128,
      isCSVTruncatedPreview: false, isOfficeOrIWork: false, defaultAppName: "")

    #expect(FileViewerStrings.openInAppTitle(for: withApp).contains("Preview"))
    #expect(
      FileViewerStrings.openInAppTitle(for: withoutApp) == PanelsL10n.string("Open in default app"))
    #expect(
      FileViewerStrings.openInAppTitle(for: emptyApp) == PanelsL10n.string("Open in default app"))

    let engines: [FileViewerEngine] = [
      .message(.activeWebDocument),
      .message(.missing),
      .message(.unreadable),
      .message(.tooLarge(byteCount: 15_000_000, limitBytes: 10_000_000)),
      .message(.unsupported),
      .chromium,
      .quickLook,
      .plainText,
    ]

    for engine in engines {
      let resolution = FileViewerResolution(
        url: url, engine: engine, byteCount: 128,
        isCSVTruncatedPreview: false, isOfficeOrIWork: false, defaultAppName: "Pages")
      let title = FileViewerStrings.messageTitle(for: resolution)
      let paneDesc = FileViewerStrings.messageDescription(for: resolution, surface: .pane)
      let tabDesc = FileViewerStrings.messageDescription(for: resolution, surface: .tab)
      #expect(!title.isEmpty)
      #expect(!paneDesc.isEmpty)
      #expect(!tabDesc.isEmpty)
    }

    let unsupportedPane = FileViewerStrings.messageDescription(for: withApp, surface: .pane)
    let unsupportedTab = FileViewerStrings.messageDescription(for: withApp, surface: .tab)
    #expect(unsupportedPane != unsupportedTab)
  }

  // MARK: - 2. FileViewerBannerRow & FileViewerBanners (Light, Dark, Hebrew RTL)

  @Test func sharedBannersRenderAndInvokeActionsAcrossThemesAndRTL() throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let csvURL = try makeFile(in: dir, name: "large.csv", data: Data("a,b\n1,2\n".utf8))

    let truncatedCSV = FileViewerResolution(
      url: csvURL, engine: .quickLook, byteCount: 1_200_000,
      isCSVTruncatedPreview: true, isOfficeOrIWork: true, defaultAppName: "Numbers")
    let plainResolution = FileViewerResolution(
      url: csvURL, engine: .plainText, byteCount: 256,
      isCSVTruncatedPreview: false, isOfficeOrIWork: false, defaultAppName: "TextEdit")

    var openInAppCount = 0
    var openAsTabCount = 0
    var dismissCount = 0

    let state = SharedBannerTestBox(
      resolution: truncatedCSV,
      showQuickLookFindNotice: true,
      isQuickLook: true,
      canOpenAsTab: false,
      includeOpenAsTabAction: false,
      colorScheme: .light,
      layoutDirection: .leftToRight,
      locale: Locale(identifier: "en_US")
    )

    let page = UnseenPage(
      SharedBannersHost(
        box: state,
        onOpenInDefaultApp: { openInAppCount += 1 },
        onOpenAsTab: { openAsTabCount += 1 },
        onDismissFindNotice: { dismissCount += 1 }
      ),
      size: NSSize(width: 520, height: 180),
      appearance: .aqua
    )
    defer { page.close() }

    // 1. Light LTR: CSV truncation banner + Quick Look find notice banner.
    let openButtons = buttons(
      in: page, labeled: FileViewerStrings.openInAppTitle(for: truncatedCSV))
    #expect(openButtons.count >= 2)
    for button in openButtons {
      page.press(button)
    }
    let dismissButtons = buttons(in: page, labeled: PanelsL10n.string("Dismiss"))
    #expect(!dismissButtons.isEmpty)
    for button in dismissButtons {
      page.press(button)
    }
    #expect(openInAppCount >= 2)
    #expect(dismissCount >= 1)

    // 2. Dark mode: canOpenAsTab branch (non-QuickLook with Open as tab).
    state.resolution = plainResolution
    state.isQuickLook = false
    state.canOpenAsTab = true
    state.includeOpenAsTabAction = true
    state.colorScheme = .dark
    page.settle()

    let openAsTabButtons = buttons(in: page, labeled: PanelsL10n.string("Open as tab"))
    #expect(!openAsTabButtons.isEmpty)
    for button in openAsTabButtons {
      page.press(button)
    }
    #expect(openAsTabCount >= 1)

    // 3. Hebrew RTL: non-QuickLook, cannot open as tab fallback branch.
    state.canOpenAsTab = false
    state.includeOpenAsTabAction = false
    state.layoutDirection = .rightToLeft
    state.locale = Locale(identifier: "he")
    page.settle()

    let fallbackButtons = buttons(
      in: page, labeled: FileViewerStrings.openInAppTitle(for: plainResolution))
    #expect(!fallbackButtons.isEmpty)
    for button in fallbackButtons {
      page.press(button)
    }
    #expect(openInAppCount >= 3)

    // 4. Hidden notices branch.
    state.showQuickLookFindNotice = false
    state.resolution = nil
    page.settle()
  }

  // MARK: - 3. FileViewerMessageView Across All States, Themes, and RTL

  @Test func sharedMessageViewRendersAllMessageStatesAndActions() throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let htmlURL = try makeFile(in: dir, name: "page.html", data: Data("<h1>Hi</h1>".utf8))
    let zipURL = try makeFile(in: dir, name: "archive.zip", data: Data([0x50, 0x4B, 0x05, 0x06]))
    let missingURL = dir.appending(path: "missing.docx")

    var openInAppCount = 0
    var showInFinderCount = 0
    var openAsTabCount = 0

    let state = SharedMessageTestBox(
      resolution: FileViewerResolution(
        url: missingURL, engine: .message(.missing), byteCount: nil,
        isCSVTruncatedPreview: false, isOfficeOrIWork: true, defaultAppName: "Pages"),
      surface: .tab,
      iconURL: nil,
      includeOpenAsTab: false,
      colorScheme: .light,
      layoutDirection: .leftToRight,
      locale: Locale(identifier: "en_US")
    )

    let page = UnseenPage(
      SharedMessageHost(
        box: state,
        onOpenInDefaultApp: { openInAppCount += 1 },
        onShowInFinder: { showInFinderCount += 1 },
        onOpenAsTab: { openAsTabCount += 1 }
      ),
      size: NSSize(width: 520, height: 360),
      appearance: .aqua
    )
    defer { page.close() }

    // 1. Missing file: only Show in Finder button.
    let finderButtons = buttons(in: page, labeled: PanelsL10n.string("Show in Finder"))
    #expect(!finderButtons.isEmpty)
    for button in finderButtons {
      page.press(button)
    }
    #expect(showInFinderCount >= 1)

    // 2. Active web document in pane with onOpenAsTab: Open as tab + Open in app.
    let htmlResolution = FileViewerResolution(
      url: htmlURL, engine: .message(.activeWebDocument), byteCount: 32,
      isCSVTruncatedPreview: false, isOfficeOrIWork: false, defaultAppName: "Safari")
    state.resolution = htmlResolution
    state.surface = .pane
    state.iconURL = htmlURL
    state.includeOpenAsTab = true
    state.colorScheme = .dark
    page.settle()

    for button in buttons(in: page, labeled: PanelsL10n.string("Open as tab")) {
      page.press(button)
    }
    for button in buttons(in: page, labeled: FileViewerStrings.openInAppTitle(for: htmlResolution))
    {
      page.press(button)
    }
    #expect(openAsTabCount >= 1)
    #expect(openInAppCount >= 1)

    // 3. Unsupported file in tab in Hebrew RTL: Open in app + Show in Finder.
    let zipResolution = FileViewerResolution(
      url: zipURL, engine: .message(.unsupported), byteCount: 4,
      isCSVTruncatedPreview: false, isOfficeOrIWork: false, defaultAppName: "Archive Utility")
    state.resolution = zipResolution
    state.surface = .tab
    state.includeOpenAsTab = false
    state.layoutDirection = .rightToLeft
    state.locale = Locale(identifier: "he")
    page.settle()

    for button in buttons(in: page, labeled: FileViewerStrings.openInAppTitle(for: zipResolution)) {
      page.press(button)
    }
    for button in buttons(in: page, labeled: PanelsL10n.string("Show in Finder")) {
      page.press(button)
    }
    #expect(openInAppCount >= 2)
    #expect(showInFinderCount >= 2)

    // 4. Too large + unreadable message views render cleanly.
    state.resolution = FileViewerResolution(
      url: zipURL, engine: .message(.tooLarge(byteCount: 20_000_000, limitBytes: 10_000_000)),
      byteCount: 20_000_000, isCSVTruncatedPreview: false, isOfficeOrIWork: false,
      defaultAppName: nil)
    page.settle()

    state.resolution = FileViewerResolution(
      url: zipURL, engine: .message(.unreadable), byteCount: nil,
      isCSVTruncatedPreview: false, isOfficeOrIWork: false, defaultAppName: nil)
    page.settle()
  }

  // MARK: - 4. NativeFileTabView Across Loading, QuickLook, Reload, Message, Closed, Themes & RTL

  @Test func nativeFileTabViewRendersAllStatesAndActions() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let csvURL = try makeFile(in: dir, name: "sheet.csv", data: Data("a,b\n1,2\n".utf8))
    let otherCSV = try makeFile(in: dir, name: "sheet2.csv", data: Data("x,y\n3,4\n".utf8))
    let zipURL = try makeFile(in: dir, name: "bundle.zip", data: Data([0x50, 0x4B, 0x05, 0x06]))

    let qlResolution = FileViewerResolution(
      url: csvURL, engine: .quickLook, byteCount: 1_100_000,
      isCSVTruncatedPreview: true, isOfficeOrIWork: true, defaultAppName: "Numbers")
    let qlResolution2 = FileViewerResolution(
      url: otherCSV, engine: .quickLook, byteCount: 64,
      isCSVTruncatedPreview: false, isOfficeOrIWork: true, defaultAppName: "Numbers")
    let msgResolution = FileViewerResolution(
      url: zipURL, engine: .message(.unsupported), byteCount: 4,
      isCSVTruncatedPreview: false, isOfficeOrIWork: false, defaultAppName: "Archive Utility")

    var openInAppURLs: [URL] = []
    var showInFinderURLs: [URL] = []

    let nativePage = NativeFilePage(
      tabID: UUID(),
      profileID: UUID(),
      url: csvURL,
      preResolved: nil,
      resolver: { target in
        if target == csvURL { return qlResolution }
        if target == otherCSV { return qlResolution2 }
        return msgResolution
      }
    )
    nativePage.onOpenInDefaultApp = { openInAppURLs.append($0) }
    nativePage.onShowInFinder = { showInFinderURLs.append($0) }

    let env = NativeTabEnvBox(
      colorScheme: .light, layoutDirection: .leftToRight, locale: Locale(identifier: "en_US"))
    let unseen = UnseenPage(
      NativeFileTabHost(page: nativePage, env: env),
      size: NSSize(width: 640, height: 480),
      appearance: .aqua
    )
    defer { unseen.close() }

    // Wait for Quick Look state to resolve from loading.
    #expect(
      await eventually {
        if case .quickLook = nativePage.state { return true }
        return false
      })
    unseen.settle()

    // Show find notice and exercise banner buttons + dismiss.
    #expect(nativePage.handleFindShortcut())
    unseen.settle()
    for button in buttons(in: unseen, labeled: FileViewerStrings.openInAppTitle(for: qlResolution))
    {
      unseen.press(button)
    }
    for button in buttons(in: unseen, labeled: PanelsL10n.string("Dismiss")) {
      unseen.press(button)
    }
    #expect(!openInAppURLs.isEmpty)
    #expect(!nativePage.showQuickLookFindNotice)

    // Reload same URL (exercises FileViewerQuickLookView reloadToken refresh path).
    nativePage.reload()
    #expect(
      await eventually {
        if case .quickLook = nativePage.state { return true }
        return false
      })
    unseen.settle()

    // Switch URL in Dark mode (exercises FileViewerQuickLookView URL update path).
    env.colorScheme = .dark
    nativePage.load(otherCSV)
    #expect(
      await eventually {
        if case .quickLook(let r) = nativePage.state { return r.url == otherCSV }
        return false
      })
    unseen.settle()

    // Transition to .message state in Hebrew RTL and exercise message buttons.
    env.layoutDirection = .rightToLeft
    env.locale = Locale(identifier: "he")
    nativePage.load(zipURL)
    #expect(
      await eventually {
        if case .message = nativePage.state { return true }
        return false
      })
    unseen.settle()

    #expect(!nativePage.handleFindShortcut())
    for button in buttons(in: unseen, labeled: FileViewerStrings.openInAppTitle(for: msgResolution))
    {
      unseen.press(button)
    }
    for button in buttons(in: unseen, labeled: PanelsL10n.string("Show in Finder")) {
      unseen.press(button)
    }
    #expect(openInAppURLs.contains(zipURL))
    #expect(showInFinderURLs.contains(zipURL))

    // Transition to .closed state.
    nativePage.close()
    unseen.settle()
    #expect(nativePage.state == .closed)

    // Unmount to exercise dismantleNSView.
    env.isMounted = false
    unseen.settle()
  }

  // MARK: - 5. BrowserEngineNativeFile Edge Paths

  @Test func browserEngineNativeFileEdgePaths() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    // 1. Regular .docx file opens via openInNativeFileTabsIfNeeded and hits already-open fast path.
    let docxURL = try makeFile(in: dir, name: "brief.docx", data: Data("docx".utf8))
    let pagesDir = dir.appending(path: "notes.pages")
    try FileManager.default.createDirectory(at: pagesDir, withIntermediateDirectories: true)
    try Data("package".utf8).write(to: pagesDir.appending(path: "index.xml"))

    let (store, engine, runtime) = try makeFixture()
    let profileID = store.session.selectedSpace.profileID
    let pkgTabID = try #require(
      store.openTab(docxURL, in: store.session.selectedSpace.id, isSelected: true))
    let pkgTab = try #require(store.session.page(forTabID: pkgTabID)?.tab)
    #expect(engine.openInNativeFileTabsIfNeeded(pkgTab, profileID: profileID))
    // Second call hits the already-open fast path.
    #expect(engine.openInNativeFileTabsIfNeeded(pkgTab, profileID: profileID))

    // Exercise isReadableOfficeOrIWorkPackage lookup for a .pages directory without a bookmark.
    let pagesTabID = try #require(
      store.openTab(pagesDir, in: store.session.selectedSpace.id, isSelected: false))
    let pagesTab = try #require(store.session.page(forTabID: pagesTabID)?.tab)
    _ = engine.openInNativeFileTabsIfNeeded(pagesTab, profileID: profileID)

    // Handle find shortcut on non-existent tab returns false.
    #expect(!engine.handleNativeFileFindShortcut(UUID()))

    // Missing local file returns false so openAndBindTab records inaccessibleFiles.
    let missingURL = dir.appending(path: "gone.docx")
    let missingTabID = try #require(
      store.openTab(missingURL, in: store.session.selectedSpace.id, isSelected: true))
    let missingTab = try #require(store.session.page(forTabID: missingTabID)?.tab)
    #expect(!engine.openInNativeFileTabsIfNeeded(missingTab, profileID: profileID))

    // Non-file URL returns false.
    let webTabID = try #require(
      store.openTab(
        URL(string: "https://example.com")!, in: store.session.selectedSpace.id, isSelected: true))
    let webTab = try #require(store.session.page(forTabID: webTabID)?.tab)
    #expect(!engine.openInNativeFileTabsIfNeeded(webTab, profileID: profileID))

    // 2. Binary .ts replaced with valid UTF-8 on disk and reloaded hands back to Chromium.
    let tsURL = try makeFile(
      in: dir, name: "clip.ts", data: Data([0x47, 0x40, 0x00, 0x10, 0x00, 0xFF, 0xFE]))
    let tsTabID = try #require(
      store.openTab(tsURL, in: store.session.selectedSpace.id, isSelected: true))
    let tsTab = try #require(store.session.page(forTabID: tsTabID)?.tab)
    #expect(engine.openInNativeFileTabsIfNeeded(tsTab, profileID: profileID))
    // Calling again while TS check is in flight returns true.
    #expect(engine.openInNativeFileTabsIfNeeded(tsTab, profileID: profileID))
    #expect(await eventually { engine.nativeFileTabs.page(tsTabID) != nil })

    // Replace binary MPEG-TS with valid UTF-8 TypeScript and reload.
    try Data("export const ready = true;\n".utf8).write(to: tsURL)
    engine.nativeFileTabs.page(tsTabID)?.reload()
    #expect(
      await eventually {
        engine.nativeFileTabs.page(tsTabID) == nil
          && runtime.openedFileCalls.contains { $0.tabID == tsTabID.uuidString }
      })

    // 3. openPreResolvedNativeFileTab rejects mismatched URL.
    let dummyResolution = FileViewerResolution(
      url: missingURL, engine: .message(.unsupported), byteCount: nil,
      isCSVTruncatedPreview: false, isOfficeOrIWork: false, defaultAppName: nil)
    engine.openPreResolvedNativeFileTab(
      missingTabID, profileID: profileID, url: missingURL,
      expectedURL: dir.appending(path: "other.docx"), resolution: dummyResolution)
    #expect(engine.nativeFileTabs.page(missingTabID) == nil)

    // 4. navigateFromNativeFileForAgent returns false for non-native tab, succeeds for native tab.
    #expect(
      !engine.navigateFromNativeFileForAgent(webTabID, to: URL(string: "https://example.org")!))
    _ = engine.navigateFromNativeFileForAgent(
      pkgTabID, to: URL(string: "https://example.org/after-pkg")!, preservingEarlier: true)
    #expect(engine.nativeFileTabs.page(pkgTabID) == nil)

    // 5. Private window refuses openInNativeFileTabsIfNeeded.
    let privateSession = BrowserSession.fresh()
    let privateStore = BrowserStore(privateSession: privateSession)
    let privateEngine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "private-native-file-win",
      store: privateStore, presentsNativePanels: false)
    let privateProfile = privateStore.session.selectedSpace.profileID
    let privateDocx = try makeFile(in: dir, name: "priv.docx", data: Data("doc".utf8))
    let privTabID = try #require(
      privateStore.openTab(privateDocx, in: privateStore.session.selectedSpace.id, isSelected: true)
    )
    let privTab = try #require(privateStore.session.page(forTabID: privTabID)?.tab)
    #expect(!privateEngine.openInNativeFileTabsIfNeeded(privTab, profileID: privateProfile))

    engine.nativeFileTabs.closeWindow()
    engine.suspensionTask?.cancel()
    privateEngine.nativeFileTabs.closeWindow()
    privateEngine.suspensionTask?.cancel()
  }
}

// MARK: - Observable Test Wrappers

@MainActor @Observable
private final class SharedBannerTestBox {
  var resolution: FileViewerResolution?
  var showQuickLookFindNotice: Bool
  var isQuickLook: Bool
  var canOpenAsTab: Bool
  var includeOpenAsTabAction: Bool
  var colorScheme: ColorScheme
  var layoutDirection: LayoutDirection
  var locale: Locale

  init(
    resolution: FileViewerResolution?,
    showQuickLookFindNotice: Bool,
    isQuickLook: Bool,
    canOpenAsTab: Bool,
    includeOpenAsTabAction: Bool,
    colorScheme: ColorScheme,
    layoutDirection: LayoutDirection,
    locale: Locale
  ) {
    self.resolution = resolution
    self.showQuickLookFindNotice = showQuickLookFindNotice
    self.isQuickLook = isQuickLook
    self.canOpenAsTab = canOpenAsTab
    self.includeOpenAsTabAction = includeOpenAsTabAction
    self.colorScheme = colorScheme
    self.layoutDirection = layoutDirection
    self.locale = locale
  }
}

private struct SharedBannersHost: View {
  let box: SharedBannerTestBox
  let onOpenInDefaultApp: () -> Void
  let onOpenAsTab: () -> Void
  let onDismissFindNotice: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      FileViewerBanners(
        resolution: box.resolution,
        showQuickLookFindNotice: box.showQuickLookFindNotice,
        isQuickLook: box.isQuickLook,
        canOpenAsTab: box.canOpenAsTab,
        onOpenInDefaultApp: onOpenInDefaultApp,
        onOpenAsTab: box.includeOpenAsTabAction ? onOpenAsTab : nil,
        onDismissFindNotice: onDismissFindNotice
      )
      Spacer(minLength: 0)
    }
    .frame(width: 520, height: 180)
    .environment(\.colorScheme, box.colorScheme)
    .environment(\.layoutDirection, box.layoutDirection)
    .environment(\.locale, box.locale)
  }
}

@MainActor @Observable
private final class SharedMessageTestBox {
  var resolution: FileViewerResolution
  var surface: FileViewerSurface
  var iconURL: URL?
  var includeOpenAsTab: Bool
  var colorScheme: ColorScheme
  var layoutDirection: LayoutDirection
  var locale: Locale

  init(
    resolution: FileViewerResolution,
    surface: FileViewerSurface,
    iconURL: URL?,
    includeOpenAsTab: Bool,
    colorScheme: ColorScheme,
    layoutDirection: LayoutDirection,
    locale: Locale
  ) {
    self.resolution = resolution
    self.surface = surface
    self.iconURL = iconURL
    self.includeOpenAsTab = includeOpenAsTab
    self.colorScheme = colorScheme
    self.layoutDirection = layoutDirection
    self.locale = locale
  }
}

private struct SharedMessageHost: View {
  let box: SharedMessageTestBox
  let onOpenInDefaultApp: () -> Void
  let onShowInFinder: () -> Void
  let onOpenAsTab: () -> Void

  var body: some View {
    FileViewerMessageView(
      resolution: box.resolution,
      surface: box.surface,
      iconURL: box.iconURL,
      maxDescriptionWidth: 360,
      onOpenInDefaultApp: onOpenInDefaultApp,
      onShowInFinder: onShowInFinder,
      onOpenAsTab: box.includeOpenAsTab ? onOpenAsTab : nil
    )
    .frame(width: 520, height: 360)
    .environment(\.colorScheme, box.colorScheme)
    .environment(\.layoutDirection, box.layoutDirection)
    .environment(\.locale, box.locale)
  }
}

@MainActor @Observable
private final class NativeTabEnvBox {
  var colorScheme: ColorScheme
  var layoutDirection: LayoutDirection
  var locale: Locale
  var isMounted: Bool = true

  init(colorScheme: ColorScheme, layoutDirection: LayoutDirection, locale: Locale) {
    self.colorScheme = colorScheme
    self.layoutDirection = layoutDirection
    self.locale = locale
  }
}

private struct NativeFileTabHost: View {
  let page: NativeFilePage
  let env: NativeTabEnvBox

  var body: some View {
    Group {
      if env.isMounted {
        NativeFileTabView(page: page)
          .frame(width: 640, height: 480)
          .environment(\.colorScheme, env.colorScheme)
          .environment(\.layoutDirection, env.layoutDirection)
          .environment(\.locale, env.locale)
      } else {
        Color.clear.frame(width: 640, height: 480)
      }
    }
  }
}

// MARK: - Spy Runtime

private final class NativeFileCoverageSpyRuntime: PageRuntimeStandIn {
  struct OpenCall: Equatable {
    let tabID: String
    let profileID: String
    let windowID: String
    let url: String
  }

  var openWindowIDs: Set<String> = []
  var trackedTabOwners: [String: (windowID: String, profileID: String)] = [:]
  var openedTabCalls: [OpenCall] = []
  var openedFileCalls: [OpenCall] = []

  override func isWindowOpenID(_ windowID: String) -> Bool {
    openWindowIDs.contains(windowID)
  }

  override func downloadsDirectory(forProfileID profileID: String) -> URL? { nil }

  override func extensionsDirectory(forProfileID profileID: String) -> URL? { nil }

  override func manageExtensions(
    forProfileID profileID: String, operation: ARCExtensionManagementOperation,
    extensionID: String?, enabled: Bool, completion: @escaping (String?) -> Void
  ) {
    completion("[]")
  }

  override func openTabID(
    _ tabID: String, profileID: String, windowID: String, url: String
  ) throws {
    openedTabCalls.append(
      OpenCall(tabID: tabID, profileID: profileID, windowID: windowID, url: url))
    trackedTabOwners[tabID] = (windowID, profileID)
  }

  override func openFileTabID(
    _ tabID: String, profileID: String, windowID: String, url: String
  ) throws {
    openedFileCalls.append(
      OpenCall(tabID: tabID, profileID: profileID, windowID: windowID, url: url))
    trackedTabOwners[tabID] = (windowID, profileID)
  }

  override func closeTabID(_ tabID: String) {
    let owner = trackedTabOwners.removeValue(forKey: tabID)
    if let windowID = owner?.windowID {
      onTabClosed?(tabID, windowID)
    }
  }

  override func discardTabID(_ tabID: String) {
    let owner = trackedTabOwners.removeValue(forKey: tabID)
    if let windowID = owner?.windowID {
      onTabClosed?(tabID, windowID)
    }
  }

  override func stopFinding(inTabID tabID: String) {}
}
