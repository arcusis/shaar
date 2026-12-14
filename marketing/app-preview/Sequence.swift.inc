// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

  static func seed() throws -> BrowserSession {
    let base = ProcessInfo.processInfo.environment["PREVIEW_ORIGIN"]!
    let translations = try JSONDecoder().decode(
      [String: String].self, from: Data(ProcessInfo.processInfo.environment["PREVIEW_STRINGS"]!.utf8))
    func local(_ title: String) -> String { translations[title] ?? title }
    let profiles = [
      BrowserProfile(name: local("Team"), tint: .forest, symbol: "person.2"),
      BrowserProfile(name: local("Studio"), tint: .ocean, symbol: "paintbrush"),
      BrowserProfile(name: local("Home"), tint: .rose, symbol: "person"),
    ]
    let names = ["Work", "Client", "Personal"]
    let symbols = ["briefcase", "shippingbox", "house"]
    let colors: [SpaceTint] = [.forest, .ocean, .rose]
    let pages = [
      [
        ("studio", "Weekly report"), ("notes", "Design notes"), ("gateway", "Shaar"),
        ("meet", "Design review"),
      ],
      [("portal", "Client portal"), ("brief", "Launch brief"), ("tasks", "Checklist")],
      [("agenda", "My week"), ("garden", "Garden plan"), ("travel", "Itinerary")],
    ]
    let shortcuts = [
      ["inbox", "calendar", "files"], ["reviews", "plans", "assets"], ["letters", "photos"],
    ]
    var favorites: [BrowserFavorite] = []
    var spaces: [BrowserSpace] = []
    for i in profiles.indices {
      let profile = profiles[i]
      let tabs = pages[i].enumerated().map { index, item in
        BrowserTab(url: URL(string: base + "/" + item.0)!, title: local(item.1), isPinned: index == 0)
      }
      spaces.append(
        BrowserSpace(
          profileID: profile.id, name: local(names[i]), symbol: symbols[i],
          tint: colors[i], tabs: tabs))
      for slug in shortcuts[i] {
        favorites.append(
          BrowserFavorite(
            profileID: profile.id,
            originalURL: URL(string: base + "/" + slug)!, title: local(slug.capitalized)))
      }
    }
    return try BrowserSession(
      profiles: profiles, spaces: spaces, selectedSpaceID: spaces[0].id,
      favorites: favorites)
  }

  private func captureAll() async throws {
    NSApp.appearance = NSAppearance(named: .aqua)
    let workspace = try BrowserWorkspaceStore(initialSession: Self.seed())
    let host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
      presentation: .hiddenProbe, usesPrimaryWindow: false,
      keyWindow: { [weak self] in self?.context?.window },
      screens: { [NSRect(x: 0, y: 0, width: 2880, height: 1800)] })
    self.host = host
    try host.restore()
    guard let context = host.contexts.values.first else { throw Failure("Hidden host missing.") }
    self.context = context
    context.window.appearance = NSAppearance(named: .aqua)
    context.window.setFrame(NSRect(origin: .zero, size: size), display: false)
    try await settle()
    let store = context.store
    let spaces = store.session.spaces
    for (i, space) in spaces.enumerated() {
      store.perform(.space(space.id))
      try await settle()
      for favorite in store.session.favorites where favorite.profileID == space.profileID {
        guard store.selectFavorite(favorite.id), let tab = store.session.selectedPage?.tab
        else { throw Failure("Favorite did not open") }
        _ = try await loaded(tab.id, expected: favorite.originalURL)
      }
      for tab in space.tabs.reversed() {
        store.perform(.tab(space: space.id, tab: tab.id))
        _ = try await loaded(tab.id, expected: tab.url)
      }
      try await capture("profile\(i).png", space.name)
    }
    for index in 0...1 {
      store.perform(.space(spaces[index].id))
      try await settle()
      let overview = LibrarySpacesOverview(
        store: store, query: "",
        onSelectSpace: { store.perform(.space($0)) }, onSelectTab: { _, _ in },
        onEditSpace: { _ in }, onCreateSpace: {})
      try await panel(overview.frame(width: 936, height: 520), "spaces\(index).png")
    }
    store.perform(.space(spaces[2].id))
    try await settle()
    store.showCommand()
    let term = BrowserLanguage.currentLaunchLanguage.isRightToLeft ? "השקה" : "brief"
    for index in 0...5 {
      let query = String(term.prefix(index))
      store.commandQuery = query
      try await capture("query\(index).png", "Command-T " + query)
    }
    let client = spaces[1]
    let ids = client.tabs.map(\.id)
    guard
      let result = store.commandSections.flatMap(\.results).first(where: {
        if case .tab(_, let id) = $0.action { return id == ids[1] }
        return false
      })
    else { throw Failure("Client brief missing") }
    for _ in 0..<store.results.count {
      if case .tab(_, let id) = store.selectedCommandResult?.action, id == ids[1] { break }
      store.moveCommandSelection(by: 1)
    }
    try await capture("selected.png", "Brief in Client")
    store.perform(result.action)
    guard store.session.selectedPage?.tab.id == ids[1] else {
      throw Failure("Cross-Space search failed")
    }
    try await capture("before.png", "Client brief")
    store.togglePin(ids[1])
    guard store.session.selectedPage?.tab.isPinned == true else {
      throw Failure("Brief not pinned")
    }
    try await capture("pinned.png", "Pinned brief")
    store.togglePin(ids[1])
    store.splitTabs(ids[0], ids[1])
    try await panes(Array(ids.prefix(2)), file: "pair.png")
    store.addToSplit(ids[2], beside: ids[1], edge: .bottom)
    try await panes(ids, file: "trio.png")
    let studio = spaces[0]
    store.perform(.space(spaces[2].id))
    try await settle()
    try await routeLink(studio)
    let meeting = studio.tabs[3]
    store.perform(.tab(space: studio.id, tab: meeting.id))
    _ = try await loaded(meeting.id, expected: meeting.url)
    try await wait("Presentation") {
      (try? await self.evaluate(meeting.id, "v.readyState>=2")) as? Bool == true
    }
    try await capture("lobby.png", "Project review")
    guard
      let consent = WebsitePermissionRequest(
        id: UUID().uuidString, profileID: studio.profileID,
        tabID: meeting.id, pageURL: meeting.url,
        requestingOrigin: URL(string: ProcessInfo.processInfo.environment["PREVIEW_ORIGIN"]!)!,
        kinds: [.camera, .microphone]), store.websitePermissionIsCurrent(consent)
    else { throw Failure("Stale meeting consent") }
    try await panel(WebsitePermissionConsent(store: store, request: consent), "consent.png")
    _ = try await evaluate(meeting.id, "document.body.classList.add('joined');true")
    try await capture("meeting.png", "Design review in progress")
    try await recordPlayer(meeting.id)
    store.perform(.tab(space: studio.id, tab: studio.tabs[1].id))
    try await capture("notes.png", "Meeting notes")
    store.perform(.tab(space: studio.id, tab: studio.tabs[2].id))
    try await capture("gateway.png", "Shaar lockup")
    try await select(space: studio.name)
    guard let target = context.engine.siteControlTarget else { throw Failure("Missing dashboard") }
    context.engine.toggleInspector(for: target)
    guard let inspector = context.engine.inspectors[target.tabID] else {
      throw Failure("Inspector missing")
    }
    try await wait("Inspector script") {
      (try? await inspector.evaluate("!!globalThis.__shaarInspectorV2")) as? Bool == true
    }
    let locked = try await inspector.evaluate(
      "__shaarInspectorV2.select(document.querySelector('#publish'))")
    guard locked as? Bool == true else { throw Failure("Selection failed") }
    try await wait("Inspector lock") {
      _ = await inspector.refresh()
      return inspector.selection?.locked == true && inspector.mode == .locked
    }
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let ai = inspector.aiCopy
    ai.screenshotCache = .init(directory: root.appending(path: "inspector-cache"))
    for _ in 0..<3 {
      await ai.copyElement(to: board)
      if board.pasteboardItems?.first?.string(forType: .string) != nil { break }
      try await settle()
    }
    guard let text = board.pasteboardItems?.first?.string(forType: .string),
      text.contains("publish"),
      let start = text.range(of: "Selected element:"),
      let end = text.range(of: "\n\n", range: start.upperBound..<text.endIndex)
    else { throw Failure("No copied element: \(ai.failure ?? "empty")") }
    let fields = String(text[start.lowerBound..<end.lowerBound])
    try fields.write(to: root.appending(path: "prompt.txt"), atomically: true, encoding: .utf8)
    try await panes([target.tabID], file: "inspect.png")
    inspector.close()
    let notes = studio.tabs[1]
    store.perform(.tab(space: studio.id, tab: notes.id))
    _ = try await loaded(notes.id, expected: notes.url)
    let literal = String(decoding: try JSONEncoder().encode(fields), as: UTF8.self)
    _ = try await evaluate(notes.id, "document.querySelector('pre').textContent=\(literal);true")
    try await capture("prompt.png", "Actual Copy for AI excerpt in Orbit notes")
    try writeManifest()
    finish(nil)
  }

  private func panel<V: View>(_ view: V, _ file: String) async throws {
    let host = NSHostingView(
      rootView: view.background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, .light))
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: host.fittingSize),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    try await settle()
    try save(host, file: file, description: "Native panel")
    window.contentView = nil
  }

  // AppKit cannot cache remote Chromium layers. Place every live viewport at its own
  // native bounds before caching the entire hidden window, including pane dividers.
  private func panes(_ ids: [UUID], file: String) async throws {
    try await settle()
    if ids.count > 1 && context.store.selectedSplit?.tabIDs.count != ids.count {
      throw Failure("Split did not form")
    }
    var replacements: [(NSView, NSImageView)] = []
    defer {
      for (view, image) in replacements {
        view.isHidden = false
        image.removeFromSuperview()
      }
    }
    var snapshots: [(UUID, NSImage)] = []
    for id in ids {
      if ids.count > 1 {
        context.store.perform(.tab(space: context.store.session.selectedSpaceID, tab: id))
        try await settle()
      }
      let data: Data? = await withCheckedContinuation { continuation in
        runtime.captureProbeTabID(id.uuidString) { continuation.resume(returning: $0) }
      }
      guard let data, let image = NSImage(data: data) else { throw Failure("Pane capture failed") }
      snapshots.append((id, image))
    }
    for (id, image) in snapshots {
      guard let view = runtime.view(forTabID: id.uuidString), let parent = view.superview
      else { throw Failure("Missing viewport in \(file)") }
      let layer = NSImageView(frame: view.frame)
      layer.image = image
      layer.imageScaling = .scaleAxesIndependently
      parent.addSubview(layer, positioned: .above, relativeTo: view)
      view.isHidden = true
      replacements.append((view, layer))
    }
    try save(context.window.contentView!.superview!, file: file, description: "Native \(file)")
  }

  private func routeLink(_ work: BrowserSpace) async throws {
    let store = context.store
    let base = ProcessInfo.processInfo.environment["PREVIEW_ORIGIN"]!
    let url = URL(string: base + "/authorize?login_hint=team@orbit.shaar.arcusis.com")!
    let emails = ["team", "studio", "home"]
    let accounts = Dictionary(
      uniqueKeysWithValues: store.session.spaces.enumerated().map { i, space in
        (
          space.profileID,
          [ConnectedAccount(provider: .google, email: emails[i] + "@orbit.shaar.arcusis.com")]
        )
      })
    guard case .mini(let link) = MiniLinkRoute.route(url, inMainWindow: false),
      let destination = MiniLinkRouter.resolveDestination(
        for: link, session: store.session, accountsByProfile: accounts),
      destination == work.id, store.session.selectedSpaceID != destination
    else { throw Failure("Unexpected link destination") }
    let mini = try MiniBrowserController(
      events: context.engine.events, target: store, targetWindow: context.window, url: link,
      destination: destination, presentsWindow: false)
    guard let tab = mini.store.session.selectedSpace.selectedTab else {
      throw Failure("No Mini tab")
    }
    try await wait("Mini sign-in") {
      (try? await self.evaluate(
        tab.id, "location.pathname==='/authorize' && document.fonts.status==='loaded'")) as? Bool
        == true
    }
    try await settle()
    let bytes: Data? = await withCheckedContinuation { continuation in
      runtime.captureProbeTabID(tab.id.uuidString) { continuation.resume(returning: $0) }
    }
    guard let bytes, let image = NSImage(data: bytes),
      let view = runtime.view(forTabID: tab.id.uuidString),
      let parent = view.superview
    else { throw Failure("Mini view unavailable") }
    let layer = NSImageView(frame: view.frame)
    layer.image = image
    layer.imageScaling = .scaleAxesIndependently
    parent.addSubview(layer, positioned: .above, relativeTo: view)
    view.isHidden = true
    try save(
      mini.window.contentView!.superview!, file: "mini.png", description: "CLI login routed to Work"
    )
    view.isHidden = false
    layer.removeFromSuperview()
    // openInSpace also orders the target window. Only invoke its model action here.
    guard store.receiveMiniTab(tab, in: destination, profileID: mini.profileID, archive: false),
      store.session.selectedSpaceID == work.id
    else { throw Failure("Mini handoff failed") }
    try await capture("routed.png", "Sign-in in Work")
  }

  private func recordPlayer(_ tab: UUID) async throws {
    // Never order a floating window. Cache the production controls separately from
    // the remote Chromium video surface, as for the main window.
    let controls = context.engine.pictureInPictureControls
    let panel = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 480, height: 270),
      styleMask: .borderless, backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.contentView = controls.view
    controls.view.setControlsShown(true, animated: false)
    try await settle()
    try save(controls.view, file: "controls.png", description: "Native PiP controls")
    for index in 0..<75 {
      _ = try await evaluate(tab, "v.pause(); v.currentTime=\((Double(index)+0.25)/30); true")
      try await wait("seek") {
        (try? await self.evaluate(
          tab,
          "!v.seeking && v.readyState>=2 && Math.abs(v.currentTime-\((Double(index)+0.25)/30))<0.003"
        )) as? Bool == true
      }
      guard let url = try await evaluate(tab, "frame()") as? String,
        let data = Data(base64Encoded: String(url.split(separator: ",").last!))
      else { throw Failure("No decoded video") }
      try data.write(to: root.appending(path: "pip-\(index).jpg"))
    }
    panel.contentView = nil
  }
