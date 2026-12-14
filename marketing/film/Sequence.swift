// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

  // Included inside the archived verification harness, never in a shipping target.
  private static var rtl: Bool { BrowserLanguage.currentLaunchLanguage == .hebrew }

  static func seed() throws -> BrowserSession {
    let profile = BrowserProfile(name: rtl ? "אישי" : "Personal", tint: .forest, symbol: "person")
    let work = BrowserProfile(name: "Work", tint: .ocean, symbol: "briefcase")
    let base = ProcessInfo.processInfo.environment["PREVIEW_ORIGIN"]!
    func page(_ path: String, _ title: String) -> BrowserTab {
      BrowserTab(url: URL(string: base + "/" + path)!, title: title, isPinned: true)
    }
    let spaces = [
      BrowserSpace(profileID: profile.id, name: rtl ? "בית" : "Home", symbol: "house",
        tint: .forest, tabs: rtl ? [page("he", "ליקוי חמה"), page("night", "שמי הלילה")] : [
          page("gateway", "Shaar"),
          page("eclipse", "Solar eclipse")]),
      BrowserSpace(profileID: work.id, name: rtl ? "מחקר" : "Research", symbol: "moon.stars",
        tint: .ocean, tabs: [page("night", "Night sky"), page("eclipse", "Solar eclipse")]),
    ]
    var session = try BrowserSession(profiles: [profile, work], spaces: spaces, selectedSpaceID: spaces[0].id)
    for (id, path, title) in [(profile.id, "night", "Night sky"), (work.id, "gateway", "Shaar"), (work.id, "film", "In orbit")] {
      _ = session.addFavorite(profileID: id, originalURL: URL(string: base + "/" + path)!, title: title)
    }
    return session
  }

  private func captureAll() async throws {
    NSApp.appearance = NSAppearance(named: .aqua)
    let workspace = try BrowserWorkspaceStore(initialSession: Self.seed())
    let host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
      presentation: .hiddenProbe, usesPrimaryWindow: false, keyWindow: { [weak self] in self?.context?.window },
      screens: { [NSRect(x: 0, y: 0, width: 2880, height: 1800)] })
    self.host = host
    try host.restore()
    guard let context = host.contexts.values.first else { throw Failure("Hidden host missing.") }
    self.context = context
    context.window.appearance = NSAppearance(named: .aqua)
    context.window.setFrame(NSRect(origin: .zero, size: size), display: false)
    try await settle()
    if Self.rtl {
      try await capture("he.png", "Hebrew shell and article")
    } else {
      let spaces = context.store.session.spaces
      try await capture("home.png", "Shaar gateway demo page")
      context.store.perform(.tab(space: spaces[0].id, tab: spaces[0].tabs[1].id))
      try await capture("article.png", "Solar eclipse")
      let profile = context.store.session.selectedSpace.profileID
      // INSERT_CONTROLS
      try await select(space: "Research")
      try await capture("sky.png", "Night sky")
      let tabs = spaces[1].tabs
      context.store.perform(.tab(space: spaces[1].id, tab: tabs[1].id))
      try await capture("research.png", "Research profile")
      context.store.splitTabs(tabs[0].id, tabs[1].id)
      try await settle()
      guard context.store.selectedSplit != nil else { throw Failure("Missing split") }
      try await capture("split.png", "Two live panes")
      context.store.unsplitTab(tabs[0].id)
      context.store.perform(.tab(space: spaces[1].id, tab: tabs[1].id))
      try await settle()
      guard let page = context.engine.siteControlTarget else { throw Failure("Missing target") }
      context.engine.toggleInspector(for: page)
      guard let inspector = context.engine.inspectors[page.tabID] else { throw Failure("Missing inspector") }
      try await wait("Picker") {
        try await inspector.evaluate("!!globalThis.__shaarInspectorV2") as? Bool == true
      }
      let picked: Bool = await withCheckedContinuation { continuation in
        runtime.inspectorProbePointer(inTabID: page.tabID.uuidString, selector: "h1",
          frames: [], click: true, modifiers: 0) { continuation.resume(returning: $0) }
      }
      guard picked else { throw Failure("Heading pick failed") }
      try await wait("Locked heading") { inspector.selection?.locked == true }
      try await capture("inspect.png", "Inspector locked on Solar eclipse")
      for global in [false, true] {
        let control = NSHostingView(rootView: ExtensionScopeControl(name: "Orbit",
          scope: ExtensionRowScope(isGlobal: global, toggle: {})).padding(12).background(Color.white))
        control.frame.size = control.fittingSize
        try save(control, file: global ? "global.png" : "local.png", description: "Scope control")
      }
    }
    try writeManifest()
    finish(nil)
  }
