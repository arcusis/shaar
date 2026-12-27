// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

extension SpaceTint {
  var color: Color {
    switch self {
    case .lavender: Color(red: 0.66, green: 0.60, blue: 0.83)
    case .ocean: Color(red: 0.42, green: 0.67, blue: 0.79)
    case .rose: Color(red: 0.81, green: 0.53, blue: 0.61)
    case .forest: Color(red: 0.44, green: 0.65, blue: 0.52)
    }
  }
}

struct BrowserWindow: View {
  @Bindable var store: BrowserStore
  @AppStorage(DevelopmentModePreference.key) private var developmentModeEnabled = true
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.browserChromeAccessibilityOverrides) private var accessibilityOverrides
  @Environment(\.colorScheme) private var colorScheme
  @FocusState private var pageIsFocused: Bool
  @State private var webContentFrame: CGRect = .zero
  @State private var sidebarVisibility: SidebarVisibility
  @State private var isFullScreen = false
  @State private var spacePagerState = SpacePagerState()
  @State private var pageEntryEdge: Edge = .trailing
  @State private var titlebarHeight: CGFloat = 0
  @State private var titlebarInsets = TitlebarInsets.zero
  @State private var titlebarRowIsCompact = false

  init(store: BrowserStore) {
    self.store = store
    // A popup opens with its sidebar hidden, so it must not slide out of view first.
    sidebarVisibility = store.sidebarIsVisible ? .pinned : .hidden
  }

  static func reduceMotionEnabled(systemSetting: Bool, override: Bool?) -> Bool {
    systemSetting || override == true
  }

  private var spaceReduceMotion: Bool {
    Self.reduceMotionEnabled(
      systemSetting: reduceMotion, override: accessibilityOverrides.reduceMotion)
  }

  private var chromePlacement: BrowserChromePlacement {
    BrowserChromeLayout.chromePlacement(
      isHTMLFullscreen: store.htmlFullscreenFillsWindow, isWindowFullScreen: isFullScreen)
  }

  /// Extra room the titlebar row needs below the window's titlebar safe area.
  private var titlebarRowOverflow: CGFloat {
    chromePlacement == .titlebar
      ? BrowserChromeLayout.titlebarRowOverflow(titlebarHeight: titlebarHeight) : 0
  }

  private var handoffURL: URL? {
    BrowserHandoff.publishedURL(store.session.selectedPage?.tab.url, isPrivate: store.isPrivate)
  }

  /// What lies over everything else in the window.
  @ViewBuilder private var topLayers: some View {
    ImportGateLayer(
      store: store, placement: chromePlacement, titlebarRowOverflow: titlebarRowOverflow)
    BrowserToastOverlay(message: store.toast, reduceMotion: spaceReduceMotion)
  }

  private var browser: some View {
    ZStack(alignment: .top) {
      SpaceChromeTint(space: store.session.selectedSpace).color(for: colorScheme)
      GeometryReader { geometry in
        let libraryIsOpen =
          !store.htmlFullscreenFillsWindow && store.libraryDrawerSection != nil
          && store.canUseLibraryDrawer
        let leadingWidth: CGFloat =
          store.htmlFullscreenFillsWindow
          ? 0
          : (libraryIsOpen
            ? BrowserChromeLayout.libraryWidth(
              windowWidth: geometry.size.width, spaces: store.libraryDrawerSection == .spaces)
            : (store.sidebarIsVisible ? BrowserChromeLayout.sidebarWidth : 0))
        let extensionPopup: ExtensionPopupContext? = {
          guard !store.htmlFullscreenFillsWindow, let engine = store.engine,
            engine.presentsNativePanels,
            case .popup(let context) = engine.extensionPanel
          else { return nil }
          return context
        }()
        let extensionDrawerWidth: CGFloat =
          extensionPopup != nil
          ? BrowserChromeLayout.extensionDrawerWidth(
            windowWidth: geometry.size.width, leadingWidth: leadingWidth,
            preferredWidth: store.engine?.extensionPopupSize.width ?? 380)
          : 0
        let pageWidth = max(
          0,
          BrowserChromeLayout.pageWidth(
            windowWidth: geometry.size.width, leadingWidth: leadingWidth) - extensionDrawerWidth)
        HStack(spacing: 0) {
          ZStack(alignment: .leading) {
            if libraryIsOpen {
              BrowserLibraryDrawer(store: store)
                .transition(.opacity)
            }
          }
          .animation(
            spaceReduceMotion ? nil : .easeOut(duration: 0.12), value: store.libraryDrawerSection
          )
          .transaction { transaction in
            if spaceReduceMotion {
              transaction.animation = nil
              transaction.disablesAnimations = true
            }
          }
          .frame(width: leadingWidth)
          page
            .padding(store.htmlFullscreenFillsWindow ? 0 : BrowserChromeLayout.pageCardInset)
            .frame(width: pageWidth)
            .offset(x: spaceReduceMotion ? 0 : spacePagerState.offset)
          if let extensionPopup, let engine = store.engine, extensionDrawerWidth > 0 {
            ExtensionSideDrawer(engine: engine, context: extensionPopup)
              .padding(.top, BrowserChromeLayout.pageCardInset)
              .padding(.bottom, BrowserChromeLayout.pageCardInset)
              .padding(.trailing, BrowserChromeLayout.pageCardInset)
              .frame(width: extensionDrawerWidth)
          }
        }
        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .leading)
        .clipped()
        .animation(
          spaceReduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.85),
          value: store.session.selectedSpaceID
        )
        .animation(
          spaceReduceMotion ? nil : .spring(duration: 0.3), value: store.libraryDrawerSection
        )
        .animation(
          spaceReduceMotion ? nil : .spring(duration: 0.25, bounce: 0.1),
          value: extensionPopup?.id)
      }
      .padding(.top, titlebarRowOverflow)
      if !store.htmlFullscreenFillsWindow {
        sidebarLayer
          .frame(
            minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity,
            alignment: .topLeading
          )
          .padding(.top, titlebarRowOverflow)
      }
      if chromePlacement == .titlebar {
        titlebarRow
      }
      if store.commandIsOpen {
        Color.black.opacity(0.16)
          .ignoresSafeArea()
          .allowsHitTesting(false)
          .transition(.opacity)
      }

    }
  }

  /// While the gate covers the window, nothing behind it is there for VoiceOver or the keyboard.
  private var windowLayers: some View {
    let isCovered = store.importGate?.coversWindow == true
    return
      browser
      .disabled(isCovered)
      .accessibilityHidden(isCovered)
      .onChange(of: developmentModeEnabled) { _, _ in
        store.engine?.updateLocalhostDiagnostics()
      }
      .overlay { commandPanelLayer }
      .overlay { TabSwitcherPanel(store: store) }
      .overlay { topLayers }
      .overlay(alignment: .top) {
        if store.htmlFullscreenFillsWindow, let tab = store.htmlFullscreenTabID {
          HTMLFullscreenHint(
            presented: store.htmlFullscreenPresented, exit: store.exitHTMLFullscreen
          )
          .id(tab)
        }
      }
      .transaction(value: store.htmlFullscreenFillsWindow) {
        $0.animation = nil
        $0.disablesAnimations = true
      }
      .background { WindowFullScreenObserver(isFullScreen: $isFullScreen) }
      .background { TitlebarInsetsObserver(insets: $titlebarInsets) }
      .onGeometryChange(for: CGFloat.self, of: { $0.safeAreaInsets.top }) { top in
        titlebarHeight = top
      }
      .onGeometryChange(
        for: Bool.self, of: { $0.size.width < BrowserChromeLayout.compactTitlebarRowWidth }
      ) { isCompact in
        titlebarRowIsCompact = isCompact
      }
      .background {
        PrintDocumentTitleWindowBridge(pageTitle: store.session.selectedPage?.tab.title)
          .frame(width: 0, height: 0)
      }
      .background { SavePromptAnchor(store: store) }
  }

  private var windowContent: some View {
    windowLayers
      .environment(\.browserWindowIsFullScreen, isFullScreen)
      .coordinateSpace(name: "browser-window")
      .onPreferenceChange(WebContentFramePreferenceKey.self) { frame in
        guard store.commandIsOpen else { return }
        if webContentFrame != frame {
          webContentFrame = frame
        }
      }
      .animation(
        spaceReduceMotion ? nil : .spring(duration: 0.18, bounce: 0.15), value: store.commandIsOpen
      )
      .animation(spaceReduceMotion ? nil : .easeOut(duration: 0.18), value: store.sidebarIsVisible)
      .animation(
        spaceReduceMotion ? nil : .easeOut(duration: 0.18),
        value: SpaceChromeTint(space: store.session.selectedSpace)
      )
      .animation(spaceReduceMotion ? nil : .easeOut(duration: 0.18), value: sidebarVisibility)
      .userActivity(BrowserHandoff.activityType, isActive: handoffURL != nil) { activity in
        BrowserHandoff.update(
          activity, for: handoffURL, title: store.session.selectedPage?.tab.title)
      }
      .onContinueUserActivity(BrowserHandoff.activityType) { activity in
        BrowserHandoff.continueBrowsing(activity) { store.perform(.open($0)) }
      }
      .onAppear { sidebarVisibility.setPinned(store.sidebarIsVisible) }
      .onChange(of: store.sidebarIsVisible) { _, pinned in
        sidebarVisibility.setPinned(pinned)
      }
      .onChange(of: store.session.selectedSpaceID) { oldID, newID in
        let spaces = store.session.spaces
        if let oldIndex = spaces.firstIndex(where: { $0.id == oldID }),
          let newIndex = spaces.firstIndex(where: { $0.id == newID }), oldIndex != newIndex
        {
          pageEntryEdge = newIndex > oldIndex ? .trailing : .leading
        }
      }
  }

  var body: some View {
    windowContent
      .modifier(SpaceMenuDialogs(store: store))
      .alert(
        ShellL10n.string("This connection would use HTTP"),
        isPresented: Binding(
          get: { store.privatePage?.pendingHTTP != nil },
          set: { if !$0 { store.privatePage?.cancelHTTP() } })
      ) {
        Button(ShellL10n.string("Try HTTPS")) {
          store.privatePage?.confirmHTTP(useHTTPS: true)
        }
        Button(ShellL10n.string("Continue with HTTP"), role: .destructive) {
          store.privatePage?.confirmHTTP(useHTTPS: false)
        }
        Button(ShellL10n.string("Cancel"), role: .cancel) {
          store.privatePage?.cancelHTTP()
        }
      }
      .modifier(BrowserWindowSheets(store: store))
      .onChange(of: store.commandIsOpen) { _, isOpen in
        if isOpen {
          store.engine?.extensionPanel = nil
          pageIsFocused = false
        } else if webContentFrame != .zero {
          webContentFrame = .zero
        }
        if !isOpen { focusPageAfterPanel() }
      }
      .onChange(of: store.importGate == nil) { _, isGone in
        if isGone && !store.commandIsOpen { focusPageAfterPanel() }
      }
      .onChange(of: store.commandFocusRequest) { _, _ in
        if store.commandIsOpen {
          store.engine?.extensionPanel = nil
          pageIsFocused = false
        }
      }
      .onChange(of: store.pageFind?.focusRequest) { _, newValue in
        if newValue != nil {
          store.engine?.extensionPanel = nil
          pageIsFocused = false
        }
      }
      .onExitCommand {
        if store.isHTMLFullscreen {
          store.exitHTMLFullscreen()
        } else if store.libraryDrawerSection != nil {
          dismissLibraryDrawerAndFocusPage()
        }
      }
      .shellLocalization()
  }

  private var page: some View {
    let radius: CGFloat = store.htmlFullscreenFillsWindow ? 0 : BrowserChromeLayout.pageCardRadius
    return VStack(spacing: 0) {
      if chromePlacement == .pageCard {
        BrowserChromeSurface(store: store, engine: store.engine)
        Divider().opacity(0.4)
      }
      if !store.htmlFullscreenFillsWindow, let find = store.pageFind {
        PageFindBar(store: store, state: find)
        Divider().opacity(0.4)
      }
      if !store.htmlFullscreenFillsWindow, !store.showsHistoryPage, let engine = store.engine,
        let id = store.session.selectedPage?.tab.id, let notice = engine.engineNotices[id]
      {
        PageEngineNoticeBar(
          kind: notice.kind,
          onAction: { engine.performEngineNotice(for: id) },
          onDismiss: { engine.dismissEngineNotice(for: id) }
        )
        .onAppear { engine.engineNoticeAppeared(for: id) }
        .onChange(of: notice) { engine.engineNoticeAppeared(for: id) }
      }
      ZStack {
        Color(nsColor: .textBackgroundColor)
        if store.showsHistoryPage, let history = store.historyPage {
          HistoryPageView(store: store, model: history)
        } else if let privatePage = store.privatePage, let id = store.session.selectedPage?.tab.id {
          if !store.htmlFullscreenFillsWindow, let split = store.selectedSplit {
            PrivateSplitPageView(store: store, session: privatePage, split: split)
          } else {
            PrivateInspectorPage(session: privatePage, tabID: id)
              .overlay { SplitDropZone(store: store, targetID: id) }
              .overlay {
                if store.showsStartPage { PrivateStartPage(store: store) }
              }
          }
          if let failure = privatePage.failure {
            Text(failure)
              .font(.callout)
              .foregroundStyle(.red)
              .padding(12)
              .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
          }
        } else if let engine = store.engine, let id = store.session.selectedPage?.tab.id {
          if !store.htmlFullscreenFillsWindow, let split = store.selectedSplit {
            BrowserSplitPageView(store: store, engine: engine, split: split)
          } else if let failure = store.rendererFailures[id] {
            FailedPageView(store: store, failure: failure)
          } else if engine.pages[id] != nil {
            InspectorPage(engine: engine, tabID: id)
              .overlay { SplitDropZone(store: store, targetID: id) }
          } else {
            ProgressView(ShellL10n.string("Loading profile…"))
          }
        } else {
          VStack(spacing: 18) {
            SymbolImage(symbol: store.session.selectedSpace.symbol)
              .font(.system(size: 32, weight: .light))
              .foregroundStyle(.secondary)
            Text(store.session.selectedSpace.name)
              .font(.system(size: 30, weight: .medium, design: .rounded))
            ShellL10n.text(
              store.session.selectedPage == nil
                ? "A little room for your next idea."
                : "Browsing is not available in this development preview."
            )
            .font(.system(size: 14))
            .foregroundStyle(.secondary)
            Button {
              store.showCommand()
            } label: {
              HStack {
                Image(systemName: "magnifyingglass")
                Text(CommandPanel.searchPrompt)
                Spacer(minLength: 40)
                ShellL10n.text("⌘T").foregroundStyle(.tertiary)
              }
              .font(.system(size: 14))
              .padding(16)
              .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
              .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))
            }
            .buttonStyle(.plain)
            .frame(maxWidth: 420)
            Text(ShellL10n.format("%@ profile", arguments: [.string(store.profileName)]))
              .font(.system(size: 11))
              .foregroundStyle(.tertiary)
          }
          .padding(32)
        }
      }
      .focusable()
      .focusEffectDisabled()
      .focused($pageIsFocused)
      .background {
        if store.commandIsOpen {
          GeometryReader { geometry in
            Color.clear.preference(
              key: WebContentFramePreferenceKey.self,
              value: geometry.frame(in: .named("browser-window"))
            )
          }
        }
      }
      if let backup = store.sessionRecoveryBackup {
        SessionRecoveryBanner(
          backup: backup,
          onRestore: { store.onRestoreSessionBackup?(backup) },
          onDismiss: { store.onDismissSessionRecovery?() })
      }
      if let notice = store.storageNotice {
        Text(notice)
          .font(.caption)
          .foregroundStyle(.orange)
          .padding(12)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      if let notice = store.engine?.notice {
        Text(notice).font(.caption).foregroundStyle(.orange).padding(12)
      }
    }
    .id(store.session.selectedSpaceID)
    .transition(
      .asymmetric(
        insertion: .move(edge: pageEntryEdge),
        removal: .move(edge: pageEntryEdge == .trailing ? .leading : .trailing)
      )
    )
    .background(Color(nsColor: .textBackgroundColor))
    .clipShape(RoundedRectangle(cornerRadius: radius))
    .background {
      RoundedRectangle(cornerRadius: radius)
        .fill(Color(nsColor: .textBackgroundColor))
        .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
    }
    .onDrop(
      of: BrowserExternalDrop.typeIdentifiers(allowFiles: !store.isPrivate), isTargeted: nil,
      perform: { providers in
        BrowserExternalDrop.receive(providers, allowFiles: !store.isPrivate) {
          store.perform(.open($0))
        }
      }
    )
    .overlay(
      RoundedRectangle(cornerRadius: radius)
        .strokeBorder(.black.opacity(store.htmlFullscreenFillsWindow ? 0 : 0.07))
        .allowsHitTesting(false)
    )
  }

  /// The page toolbar sharing the window titlebar row with the traffic lights. It ignores the
  /// titlebar safe area so it starts at the window's top edge.
  /// The row may be cut off in a very narrow popup, but it never makes the page wider.
  private var titlebarRow: some View {
    BrowserChromeSurface(
      store: store, engine: store.engine, titlebar: titlebarInsets,
      isCompact: titlebarRowIsCompact
    )
    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    .frame(height: BrowserChromeLayout.titlebarRowHeight(titlebarHeight: titlebarHeight))
    .frame(maxHeight: .infinity, alignment: .top)
    .ignoresSafeArea(.container, edges: .top)
  }

  /// An overlay, so it never affects window layout, that takes no clicks while the launcher is
  /// closed. The panel is inserted inside the reader so its scale transition anchors on the panel.
  private var sidebarLayer: AnyView {
    AnyView(
      Group {
        if store.libraryDrawerSection == nil {
          if !store.sidebarIsVisible {
            HStack(spacing: 0) {
              Color.clear
                .contentShape(Rectangle())
                .frame(width: 6)
                .onHover { inside in
                  if inside { sidebarVisibility.pointerEnteredEdge() }
                }
              Spacer(minLength: 0)
            }
          }
          HStack(spacing: 0) {
            BrowserSidebar(store: store, pagerState: spacePagerState)
              .frame(width: BrowserChromeLayout.sidebarWidth)
              .modifier(SidebarHiddenOffset(isHidden: sidebarVisibility == .hidden))
              .allowsHitTesting(sidebarVisibility != .hidden)
              .accessibilityHidden(sidebarVisibility == .hidden)
              .onHover { inside in
                if !inside { sidebarVisibility.pointerLeftSidebar() }
              }
            Spacer(minLength: 0)
          }
          if store.sidebarIsVisible && chromePlacement == .pageCard {
            TitlebarSidebarToggle(store: store)
          }
        }
      }
    )
  }

  @ViewBuilder
  private var commandPanelLayer: some View {
    if store.commandIsOpen {
      GeometryReader { geometry in
        commandPanel(in: geometry.size)
      }
    }
  }

  private func commandPanel(in size: CGSize) -> some View {
    let initialContentFrame = BrowserChromeLayout.initialWebContentFrame(
      size: size, sidebarVisible: store.sidebarIsVisible,
      isRightToLeft: BrowserLanguage.currentLaunchLanguage.isRightToLeft,
      findBarVisible: store.pageFind != nil, placement: chromePlacement,
      titlebarRowOverflow: titlebarRowOverflow)
    let sections = store.commandSections
    let frame = BrowserChromeLayout.commandPanelFrame(
      in: webContentFrame.isEmpty ? initialContentFrame : webContentFrame,
      resultCount: sections.results.count, headerCount: sections.headerCount
    )
    let resultsHeight = BrowserChromeLayout.commandResultsHeight(
      resultCount: sections.results.count, headerCount: sections.headerCount,
      availableHeight: frame.height
    )
    // SwiftUI positions from the leading edge; the measured page frame uses physical x.
    let centerX =
      BrowserLanguage.currentLaunchLanguage.isRightToLeft
      ? size.width - frame.midX : frame.midX
    let anchor = UnitPoint(
      x: centerX / max(size.width, 1), y: frame.midY / max(size.height, 1))
    return CommandPanel(store: store, resultsHeight: resultsHeight)
      .background { CommandPanelClickMonitor(store: store) }
      .frame(width: frame.width)
      .fixedSize(horizontal: false, vertical: true)
      .position(x: centerX, y: frame.midY)
      .animation(
        spaceReduceMotion ? nil : .spring(duration: 0.24, bounce: 0.1), value: resultsHeight
      )
      .transition(.scale(scale: 0.94, anchor: anchor).combined(with: .opacity))
  }

  /// The command panel or the import gate has closed.
  private func focusPageAfterPanel() {
    guard store.pageFind == nil else { return }
    if let privatePage = store.privatePage, let id = store.session.selectedPage?.tab.id {
      focusPageAfterCommand(id) { privatePage.focusPage(id) }
    } else if let engine = store.engine, let id = store.session.selectedPage?.tab.id {
      focusPageAfterCommand(id) { engine.focusPage(id) }
    } else {
      pageIsFocused = true
    }
  }

  /// Gives the page the keyboard, unless the click that closed the panel went to the developer
  /// tools docked beside it.
  private func focusPageAfterCommand(_ id: UUID, focus: @escaping @MainActor () -> Void) {
    DispatchQueue.main.async {
      guard !ChromiumPageContainerView.dockedToolsHaveKeyboard(for: id) else { return }
      focus()
    }
  }

  private func dismissLibraryDrawerAndFocusPage() {
    store.closeLibraryDrawer()
    if let privatePage = store.privatePage, let id = store.session.selectedPage?.tab.id {
      privatePage.focusPage(id)
    } else if let engine = store.engine, let id = store.session.selectedPage?.tab.id {
      engine.focusPage(id)
    } else {
      pageIsFocused = true
    }
  }

}

private struct SidebarHiddenOffset: ViewModifier {
  let isHidden: Bool

  func body(content: Content) -> some View {
    content.offset(
      x: isHidden
        ? BrowserChromeLayout.hiddenSidebarOffset : 0)
  }
}

private struct WebContentFramePreferenceKey: PreferenceKey {
  static let defaultValue: CGRect = .zero

  static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
    value = nextValue()
  }
}

/// Keep the same consent views and dismissal callbacks in every page host.
struct BrowserWindowSheets: ViewModifier {
  @Bindable var store: BrowserStore
  var consentOnly = false

  var selection: Binding<BrowserSheet?> {
    guard store.engine?.presentsNativePanels != false,
      !consentOnly || store.sheet?.isConsent == true
    else { return .constant(nil) }
    return $store.sheet
  }

  func body(content: Content) -> some View {
    content.sheet(item: selection, onDismiss: store.sheetDidDismiss) { sheet in
      presented(sheet)
    }
  }

  /// A sheet has a window of its own, which does not take over the direction of this one.
  func presented(_ sheet: BrowserSheet) -> some View {
    VStack(spacing: 0) {
      if store.installWaitsBehindSheet { WaitingInstallNotice() }
      sheetContent(sheet)
    }
    .onAppear(perform: store.consentDidAppear)
    .shellLocalization()
  }

  @ViewBuilder private func sheetContent(_ sheet: BrowserSheet) -> some View {
    switch sheet {
    case .space(let route): SpaceEditor(store: store, route: route)
    case .folder(let route): FolderEditor(store: store, route: route)
    case .recentlyClosed(let space): RecentlyClosedPanel(store: store, spaceID: space)
    case .library(let profile, let section):
      LibraryPanel(store: store, profileID: profile, section: section)
    case .bookmarkEditor(let route): BookmarkEditor(store: store, route: route)
    case .extensionInstall(let request): ExtensionConsent(store: store, request: request)
    case .websitePermission(let request): WebsitePermissionConsent(store: store, request: request)
    case .desktopCapture(let request): DesktopCapturePicker(request: request, store: store)
    case .webShare(let request): WebShareSheet(request: request, store: store)
    case .print(let request): PrintConsentSheet(request: request, store: store)
    case .javascriptDialog(let request): JavaScriptDialogSheet(request: request, store: store)
    case .externalApp(let request): ExternalAppConsent(store: store, request: request)
    case .deviceChooser(let request): DeviceChooserConsent(store: store, request: request)
    case .httpAuth(let request): HTTPAuthSheet(store: store, request: request)
    case .downloads(let profile):
      if let engine = store.engine {
        DownloadsPanel(store: store, engine: engine, profileID: profile)
      }
    }
  }
}

/// The consent sheet follows on its own once the covering sheet closes.
struct WaitingInstallNotice: View {
  var body: some View {
    Text(
      ShellL10n.string(
        "An extension is waiting for your approval. It appears when you finish here.")
    )
    .font(.caption)
    .foregroundStyle(.orange)
    .padding(12)
  }
}

/// The event identifies a tab, not the requesting frame. An embedded player
/// may have a different origin than its containing page.
struct HTMLFullscreenHint: View {
  let presented: Bool
  let exit: () -> Void
  var pressAgain = false
  @Environment(\.appearsActive) private var active
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var visible = true

  private var message: String {
    pressAgain
      ? ShellL10n.string("Press Esc again to exit full screen")
      : ShellL10n.string("Press Esc to exit full screen")
  }

  var body: some View {
    ZStack {
      if visible {
        Button(action: exit) {
          Label(message, systemImage: "escape")
            .font(.callout.weight(.medium))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(message)
        .padding(.top, 14)
      }
    }
    .task(id: presented && active ? message : nil) {
      visible = true
      guard presented && active else { return }
      do { try await Task.sleep(for: .seconds(4)) } catch { return }
      visible = false
    }
    .transaction { if reduceMotion { $0.disablesAnimations = true } }
    .onChange(of: pressAgain, initial: true) { _, again in
      if again { AccessibilityNotification.Announcement(message).post() }
    }
  }
}

/// The hint for a page in its own window. The page leaves fullscreen before that window closes.
struct PageWindowFullscreenHint: View {
  let store: BrowserStore

  var body: some View {
    if let tab = store.htmlFullscreenTabID {
      HTMLFullscreenHint(
        presented: store.htmlFullscreenPresented, exit: store.exitHTMLFullscreen,
        pressAgain: store.showsSecondEscapeHint
      )
      .id(tab)
      .shellLocalization()
    }
  }
}

/// Where the page of this window was before it went to its own fullscreen window.
struct PageInFullscreenPlaceholder: View {
  let exit: () -> Void

  var body: some View {
    VStack(spacing: 14) {
      Image(systemName: "arrow.up.left.and.arrow.down.right")
        .font(.system(size: 28, weight: .light))
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      ShellL10n.text("This page is in full screen")
        .font(.title3)
      Button(ShellL10n.string("Exit Full Screen"), action: exit)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color(nsColor: .textBackgroundColor))
  }
}

struct BrowserToastOverlay: View {
  let message: String?
  let reduceMotion: Bool

  var body: some View {
    ZStack(alignment: .top) {
      if let message {
        Label(message, systemImage: "checkmark.circle.fill")
          .font(.system(size: 12, weight: .medium))
          .padding(.horizontal, 12)
          .padding(.vertical, 7)
          .background(.regularMaterial, in: Capsule())
          .overlay(Capsule().strokeBorder(.primary.opacity(0.12)))
          .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
          .padding(.top, 14)
          .transition(
            reduceMotion
              ? .identity
              : .opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: message)
    .allowsHitTesting(false)
  }
}
