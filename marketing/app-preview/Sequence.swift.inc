// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

  static func seed() throws -> BrowserSession {
    let base = ProcessInfo.processInfo.environment["PREVIEW_ORIGIN"]!
    let profiles = [
      BrowserProfile(name: "Work", tint: .forest, symbol: "briefcase"),
      BrowserProfile(name: "Study", tint: .ocean, symbol: "book"),
      BrowserProfile(name: "Personal", tint: .rose, symbol: "house"),
    ]
    let names = ["Studio", "Research", "Home"]
    let symbols = ["square.grid.2x2", "moon.stars", "house"]
    let colors: [SpaceTint] = [.forest, .ocean, .rose]
    let pages = [
      [("studio", "Orbit Studio"), ("notes", "Design notes"), ("gateway", "Shaar")],
      [("night", "Night sky"), ("eclipse", "Solar eclipse"), ("lunar", "Moon phases")],
      [("valley", "Valley walks"), ("garden", "Field journal"), ("dawn", "Sunrise")],
    ]
    let shortcuts = [
      ["drafts", "calendar", "palette"], ["atlas", "stars", "library"], ["trails", "photos"],
    ]
    var favorites: [BrowserFavorite] = []
    var spaces: [BrowserSpace] = []
    for i in profiles.indices {
      let profile = profiles[i]
      let tabs = pages[i].enumerated().map { index, item in
        BrowserTab(url: URL(string: base + "/" + item.0)!, title: item.1, isPinned: index == 0)
      }
      spaces.append(
        BrowserSpace(
          profileID: profile.id, name: names[i], symbol: symbols[i],
          tint: colors[i], tabs: tabs))
      for slug in shortcuts[i] {
        favorites.append(
          BrowserFavorite(
            profileID: profile.id,
            originalURL: URL(string: base + "/" + slug)!, title: slug.capitalized))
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
    let study = spaces[1]
    let ids = study.tabs.map(\.id)
    store.perform(.space(study.id))
    try await settle()
    store.perform(.tab(space: study.id, tab: ids[1]))
    try await capture("before.png", "Unpinned article")
    store.togglePin(ids[1])
    try await capture("pinned.png", "Article pinned in Research")
    store.splitTabs(ids[0], ids[1])
    try await panes(Array(ids.prefix(2)), file: "pair.png")
    store.addToSplit(ids[2], beside: ids[1], edge: .bottom)
    try await panes(ids, file: "trio.png")
    store.perform(.space(spaces[0].id))
    try await settle()
    let studio = spaces[0]
    store.perform(.tab(space: studio.id, tab: studio.tabs[2].id))
    try await capture("gateway.png", "Shaar lockup")
    try await select(space: "Studio")
    guard let target = context.engine.siteControlTarget else { throw Failure("Missing Studio") }
    let model = SiteControlsModel(target: target, backend: context.engine)
    await model.load()
    guard model.failure == nil, !model.permissions.isEmpty else { throw Failure("No permissions") }
    try await panel(SitePermissionsSection(model: model).frame(width: 320), "permissions.png")
    await model.setPermission(.sound, allowed: false)
    guard model.permissionValues[.sound] == .block else { throw Failure("Sound did not block") }
    try await panel(SitePermissionsSection(model: model).frame(width: 320), "blocked.png")
    context.engine.toggleInspector(for: target)
    guard let inspector = context.engine.inspectors[target.tabID] else {
      throw Failure("Inspector missing")
    }
    try await wait("Inspector script") {
      (try? await inspector.evaluate("!!globalThis.__shaarInspectorV2")) as? Bool == true
    }
    let locked = try await inspector.evaluate(
      "__shaarInspectorV2.select(document.querySelector('#explore'))")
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
      text.contains("explore"),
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
