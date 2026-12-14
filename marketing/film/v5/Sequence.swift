// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

  // Included inside the archived verification harness, never in a shipping target.
  private static var rtl: Bool { BrowserLanguage.currentLaunchLanguage == .hebrew }

  static func seed() throws -> BrowserSession {
    let profile = BrowserProfile(name: rtl ? "בית" : "Personal", tint: .rose, symbol: "house")
    let client = BrowserProfile(name: "Client", tint: .forest, symbol: "leaf")
    let work = BrowserProfile(name: "Work", tint: .ocean, symbol: "briefcase")
    let base = ProcessInfo.processInfo.environment["PREVIEW_ORIGIN"]!
    func page(_ path: String, _ title: String, _ pinned: Bool = true) -> BrowserTab {
      BrowserTab(url: URL(string: base + "/" + path)!, title: title, isPinned: pinned)
    }
    let spaces = [
      BrowserSpace(profileID: profile.id, name: rtl ? "בית" : "Home", symbol: "house",
        tint: .rose, tabs: rtl ? [page("he", "לוח שבועי")] : [
          page("week", "This week"), page("mail", "Inbox"), page("week","Garden visit",false)]),
      BrowserSpace(profileID: client.id, name: "Alder", symbol: "leaf", tint: .forest,
        tabs: [page("brief","Brief"), page("garden","Alder"), page("call","Review",false)]),
      BrowserSpace(profileID: work.id, name: "Studio", symbol: "briefcase",
        tint: .ocean, tabs: [page("studio", "Studio mail"), page("call","Team call"), page("brief","Opening day",false)]),
    ]
    var session = try BrowserSession(profiles: [profile, client, work], spaces: spaces, selectedSpaceID: spaces[0].id)
    for (id, path, title) in [(profile.id,"week","Calendar"), (work.id,"studio","Mail"),
      (work.id,"call","Huddle"), (client.id,"garden","Alder"), (client.id,"brief","Brief"), (client.id,"call","Huddle")] {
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
      try await capture("he.png", "Hebrew calendar")
    } else {
      let spaces = context.store.session.spaces
      try await capture("home.png", "Personal calendar")
      try await select(space: "Studio")
      try await capture("studio.png", "Studio inbox")
      try await select(space: "Alder")
      try await capture("brief.png", "Launch brief")
      guard context.store.showLibraryDrawer(.spaces) else { throw Failure("Missing Library") }
      try await capture("library.png", "Spaces overview")
      context.store.closeLibraryDrawer()
      let tabs = spaces[1].tabs
      context.store.perform(.tab(space: spaces[1].id, tab: tabs[2].id))
      try await capture("call.png", "Review room")
      context.store.perform(.tab(space: spaces[1].id, tab: tabs[1].id))
      try await capture("garden.png", "Garden preview")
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
      try await capture("inspect.png", "Inspector locked on garden title")
    }
    try writeManifest()
    finish(nil)
  }
