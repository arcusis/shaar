// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import BrowserCore
  import BrowserTestSupport
  import ChromiumBridge
  import Foundation
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  /// A hidden host with one window and two tabs. Only the first one was shown.
  /// All fixtures share `AgentTabUse.shared`, so every test with one belongs into `AgentTabsTests`,
  /// which runs one test after the other.
  @MainActor
  final class AgentTabsFixture {
    let runtime = AgentTabsRuntime()
    let engine = RecordingAgentEngine()
    let host: NativeBrowserHost
    let tabs: AgentTabs
    let store: BrowserStore
    let front: UUID
    let behind: UUID
    var inUse: AgentTabUse { tabs.inUse }
    private let root = FileManager.default.temporaryDirectory.appending(path: "agent-\(UUID())")

    var profile: BrowserProfile { host.workspace.workspace.catalog.profiles[0] }
    var space: BrowserSpace { store.session.selectedSpace }
    var selected: UUID? { store.session.selectedPage?.tab.id }

    init() throws {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      var session = BrowserSession.fresh()
      let shown = session.open(URL(string: "https://front.example")!)
      let hidden = session.open(URL(string: "https://behind.example")!, foreground: false)
      front = try #require(shown)
      behind = try #require(hidden)
      let workspace = try BrowserWorkspaceStore(
        file: WorkspaceFile(
          url: root.appending(path: "workspace.json"),
          legacySessionURL: root.appending(path: "session.json")),
        initialSession: session)
      host = NativeBrowserHost(
        events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
        presentation: .hiddenProbe, usesPrimaryWindow: false,
        keyWindow: { [runtime] in runtime.keyWindow })
      host.webKitStores = { WebKitStores { _ in .nonPersistent() } }
      try host.restore()
      store = try #require(host.contexts.values.first).store
      tabs = AgentTabs(browser: host, engine: engine, inUse: .shared)
    }

    func ask(_ method: AgentMethod, _ params: [String: JSONValue] = [:]) async throws -> JSONValue {
      try await tabs.answer(AgentRequest(method, params))
    }

    func use(
      _ tab: UUID, by agent: String? = nil,
      _ work: @escaping @MainActor (AgentEngineTarget) async throws -> JSONValue = { _ in .null }
    ) async throws -> JSONValue {
      try await tabs.use(tab.uuidString, by: agent, work)
    }

    func id(_ tab: UUID) -> JSONValue { .string(tab.uuidString) }

    /// Whether the page in front of each window has its title. The engine tells it a moment after the
    /// page opened. A test that compares a whole session or list waits for it, so that only what the
    /// test does can change something.
    func titlesArrived() async -> Bool {
      await eventually {
        host.contexts.values.allSatisfy {
          $0.store.session.selectedPage?.tab.title == AgentTabsRuntime.title
        }
      }
    }

    func showDialog(_ kind: String, _ message: String, in tab: UUID) {
      let address = tab == front ? "https://front.example" : "https://behind.example"
      runtime.showDialog([
        "id": "d1", "profileID": profile.id.uuidString, "tabID": tab.uuidString,
        "windowID": runtime.windowID(forTabID: tab.uuidString) ?? "",
        "pageURL": address, "origin": address,
        "dialogType": kind, "message": message, "defaultPrompt": "",
      ])
    }

    func cleanUp() {
      inUse.endAll()
      host.detach()
      for window in runtime.windows.values { window.close() }
      try? FileManager.default.removeItem(at: root)
    }
  }

  @MainActor
  final class RecordingAgentEngine: AgentEngine {
    var fails = false
    private(set) var commands: [AgentEngineCommand] = []

    func call(
      _ command: AgentEngineCommand, _ params: [String: Any], in target: AgentEngineTarget
    ) async throws -> [String: Any] {
      commands.append(command)
      if fails { throw AgentError.tabIsGone }
      return [:]
    }
  }

  /// Never comes on the screen, and notes where the app would have put it.
  final class PlacedWindow: NSWindow {
    var places: [NSWindow.OrderingMode] = []
    var isFullscreen = false
    var isElsewhere = false
    override var isOnActiveSpace: Bool { !isElsewhere }
    override var styleMask: NSWindow.StyleMask {
      get { isFullscreen ? super.styleMask.union(.fullScreen) : super.styleMask }
      set { super.styleMask = newValue }
    }
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
      places.append(place)
    }
    override func orderBack(_ sender: Any?) { places.append(.below) }
    override func orderFront(_ sender: Any?) { places.append(.above) }
    override func makeKeyAndOrderFront(_ sender: Any?) { places.append(.above) }

    func report(_ name: Notification.Name) {
      NotificationCenter.default.post(name: name, object: self)
    }
  }

  /// Loads every page at once and shows no window.
  final class AgentTabsRuntime: ARCShaarRuntime, @unchecked Sendable {
    static let title = "Page"

    struct Answer: Equatable {
      let id: String
      let isAccepted: Bool
      let input: String?
    }

    private var cookiesBlocked: [String: Bool] = [:]
    override func thirdPartyCookiesBlocked(forProfileID profileID: String) -> NSNumber? {
      NSNumber(value: cookiesBlocked[profileID] ?? false)
    }
    @MainActor override func setThirdPartyCookiesBlocked(
      _ blocked: Bool, profileID: String, completion: @escaping @MainActor (Error?) -> Void
    ) {
      cookiesBlocked[profileID] = blocked
      completion(nil)
    }
    @MainActor override func configureDownloadDirectory(
      _ directory: URL?, profileID: String,
      completion: @escaping @MainActor @Sendable (URL?, (any Error)?) -> Void
    ) {
      completion(directory ?? FileManager.default.temporaryDirectory, nil)
    }

    var deleted: [String] = []
    override func profileDataDirectory(forProfileID profileID: String) -> URL? {
      FileManager.default.temporaryDirectory.appending(path: "agent-test-profile-\(profileID)")
    }

    @MainActor override func deleteEngineProfileID(
      _ profileID: String, completion: @escaping @MainActor (Error?) -> Void
    ) {
      deleted.append(profileID)
      completion(nil)
    }

    var windows: [String: NSWindow] = [:]
    var keyWindow: NSWindow?
    var views: [String: NSView] = [:]
    var opened: [String] = []
    enum Navigation: Equatable {
      case open(String)
      case refuse(Bool)
      case allow(String)
      case navigate(String)
    }
    var navigation: [String: [Navigation]] = [:]
    var supportsRefusal = true
    var supportsAllowance = true
    var activated: [String] = []
    var woken: [String] = []
    var answers: [Answer] = []
    var closing: [String] = []
    private var dialogWindows: [String: String] = [:]
    typealias ScriptCompletion = @MainActor ([String: Any]?, (any Error)?) -> Void
    var capturesScripts = false
    var scripts: [(String, ScriptCompletion)] = []

    override func developerCall(
      _ method: String, params: [AnyHashable: Any], tabID: String, profileID: String,
      windowID: String, completion: @escaping ScriptCompletion
    ) {
      guard capturesScripts else {
        return super.developerCall(
          method, params: params, tabID: tabID, profileID: profileID, windowID: windowID,
          completion: completion)
      }
      scripts.append((params["expression"] as? String ?? "", completion))
    }

    var finishesLoading = true
    var answersWake = true
    var acceptsWake = true
    /// Pages that ask whether to leave them stay for now.
    var closesTabs = true
    var asking: Set<UUID> = []
    var quits = false
    override var isQuitting: Bool { quits }
    private var owners: [String: (window: String, profile: String)] = [:]

    override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
      completion(nil)
    }

    override func submitExtensionsOperation(
      _ operation: UInt32, profileID: String, argumentsJSON: Data,
      completion: @escaping (Data?, Int) -> Void
    ) {
      completion(Data(#"{"schemaVersion":1,"extensions":[]}"#.utf8), 0)
    }

    override func openTabID(
      _ tabID: String, profileID: String, windowID: String, url: String
    ) throws {
      opened.append(tabID)
      navigation[tabID, default: []].append(.open(url))
      owners[tabID] = (windowID, profileID)
      MainActor.assumeIsolated { views[tabID] = NSView() }
      load(url, in: tabID)
    }

    override func setLocalNetworkRefused(
      _ refused: Bool, tabID: String, windowID: String, profileID: String
    ) -> Bool {
      navigation[tabID, default: []].append(.refuse(refused))
      return supportsRefusal && owners[tabID]?.window == windowID
        && owners[tabID]?.profile == profileID
    }

    override func loadAllowedLocalURL(
      _ url: URL, tabID: String, windowID: String, profileID: String
    ) -> Bool {
      navigation[tabID, default: []].append(.allow(url.absoluteString))
      guard supportsAllowance, owners[tabID]?.window == windowID,
        owners[tabID]?.profile == profileID
      else { return false }
      load(url.absoluteString, in: tabID)
      return true
    }

    override func navigateTabID(
      _ tabID: String, profileID: String, windowID: String, url: String
    ) -> Bool {
      navigation[tabID, default: []].append(.navigate(url))
      load(url, in: tabID)
      return true
    }

    /// A page opens a tab, and the engine puts it in front.
    @MainActor func openFromPage(_ opener: UUID, url: String = "https://opened.example") throws
      -> UUID
    {
      let tab = UUID()
      let owner = try #require(owners[opener.uuidString])
      owners[tab.uuidString] = owner
      views[tab.uuidString] = NSView()
      onNewTab?(
        tab.uuidString, owner.profile, url, opener.uuidString, true)
      onTabActivated?(tab.uuidString, owner.profile)
      return tab
    }

    private func load(_ url: String, in tab: String) {
      let isLoaded = finishesLoading
      DispatchQueue.main.async { [self] in
        onTabChanged?(tab, url, Self.title, true, false, false)
        if isLoaded { onTabChanged?(tab, url, Self.title, false, false, false) }
      }
    }

    override func closeTabID(_ tabID: String) {
      guard closesTabs, !asking.contains(where: { $0.uuidString == tabID }),
        let window = owners.removeValue(forKey: tabID)?.window
      else { return }
      onTabClosed?(tabID, window)
    }

    override func activateTabID(_ tabID: String) { activated.append(tabID) }
    override func view(forTabID tabID: String) -> NSView? { views[tabID] }
    override func windowID(forTabID tabID: String) -> String? { owners[tabID]?.window }
    override func profileID(forTabID tabID: String) -> String? { owners[tabID]?.profile }

    override func wakeTabID(
      _ tabID: String, completion: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
      woken.append(tabID)
      if answersWake { completion(acceptsWake) }
    }

    /// The engine does not find the pages of a window that closes. They never get to ask, and an
    /// answer that comes too late counts as a no.
    @MainActor func showDialog(_ dialog: [String: String]) {
      let (id, window) = (dialog["id"] ?? "", dialog["windowID"] ?? "")
      dialogWindows[id] = window
      guard !closing.contains(window) else {
        return resolveJavaScriptDialogRequestID(id, accepted: false, input: nil)
      }
      onJavaScriptDialogRequest?(dialog)
    }

    override func resolveJavaScriptDialogRequestID(
      _ requestID: String, accepted: Bool, input: String?
    ) {
      let isFound = dialogWindows.removeValue(forKey: requestID).map(closing.contains) == false
      answers.append(Answer(id: requestID, isAccepted: accepted && isFound, input: input))
    }

    /// Only notes what is asked. The window stays, as with a page that asks whether to leave it.
    override func closeWindowID(_ windowID: String) -> Bool {
      closing.append(windowID)
      return true
    }

    override func isWindowOpenID(_ windowID: String) -> Bool { windows[windowID] != nil }

    override func createWindowID(_ windowID: String) throws {
      MainActor.assumeIsolated {
        let window = PlacedWindow(
          contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720),
          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        windows[windowID] = window
      }
    }

    override func createPrivateContextID(
      _ contextID: String, sourceProfileID: String,
      completion: @escaping @MainActor @Sendable (Bool, Error?) -> Void
    ) {
      MainActor.assumeIsolated { completion(true, nil) }
    }

    override func createPrivateWindowID(
      _ windowID: String, contextID: String, tabID: String, url: String
    ) throws {
      try createWindowID(windowID)
    }

    override func window(forPrivateWindowID windowID: String, contextID: String) -> NSWindow? {
      windows[windowID]
    }

    override func hostView(forPrivateWindowID windowID: String, contextID: String) -> NSView? {
      hostView(forWindowID: windowID)
    }

    override func window(forID windowID: String) -> NSWindow? { windows[windowID] }

    override func hostView(forWindowID windowID: String) -> NSView? {
      MainActor.assumeIsolated { windows[windowID]?.contentView }
    }
  }
#endif
