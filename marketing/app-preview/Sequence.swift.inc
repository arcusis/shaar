// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

  // Included inside the archived verification harness, never in a shipping target.
  private static var rtl: Bool { BrowserLanguage.currentLaunchLanguage == .hebrew }

  static func seed() throws -> BrowserSession {
    let profile = BrowserProfile(name: rtl ? "אישי" : "Personal", tint: .forest, symbol: "person")
    let base = ProcessInfo.processInfo.environment["PREVIEW_ORIGIN"]!
    func page(_ path: String, _ title: String) -> BrowserTab {
      BrowserTab(url: URL(string: base + "/" + path)!, title: title, isPinned: true)
    }
    let spaces = [
      BrowserSpace(profileID: profile.id, name: rtl ? "בית" : "Home", symbol: "house",
        tint: .forest, tabs: rtl ? [page("he", "ליקוי חמה"), page("night", "שמי הלילה")] : [
          page("gateway", "Shaar"),
          page("eclipse", "Solar eclipse")]),
      BrowserSpace(profileID: profile.id, name: rtl ? "מחקר" : "Research", symbol: "moon.stars",
        tint: .ocean, tabs: [page("night", "Night sky"), page("film", "In orbit")]),
    ]
    return try BrowserSession(profiles: [profile], spaces: spaces, selectedSpaceID: spaces[0].id)
  }

  private func captureAll() async throws {
    NSApp.appearance = NSAppearance(named: .aqua)
    let workspace = try BrowserWorkspaceStore(initialSession: Self.seed())
    let host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
      presentation: .hiddenProbe, usesPrimaryWindow: false, keyWindow: { [weak self] in self?.context?.window },
      screens: { [NSRect(x: 0, y: 0, width: 1920, height: 1200)] })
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
      try await select(space: "Research")
      try await capture("sky.png", "Night sky")
      context.store.showCommand()
      for (index, query) in ["s", "so", "sol", "sola", "solar"].enumerated() {
        context.store.commandQuery = query
        try await capture("query\(index).png", query)
      }
      guard let result = context.store.commandSections.flatMap(\.results).first(where: {
        if case .tab = $0.action { return true }
        return false
      }) else { throw Failure("Missing Solar eclipse tab") }
      for _ in 0..<context.store.results.count {
        if case .tab = context.store.selectedCommandResult?.action { break }
        context.store.moveCommandSelection(by: 1)
      }
      try await capture("selected.png", "Selected Solar eclipse tab")
      context.store.perform(result.action)
      try await capture("found.png", "Nativ result")
      guard context.store.session.selectedPage?.tab.id == spaces[0].tabs[1].id else {
        throw Failure("Wrong search result")
      }
      host.perform(.newPrivateWindow)
      try await wait("private owner") { !host.privateWindowOwners.isEmpty }
      let owner = host.privateWindowOwners.first!
      owner.window.setFrame(NSRect(origin: .zero, size: size), display: false)
      try await settle()
      guard owner.store.isPrivate else { throw Failure("Private session missing") }
      try save(owner.window.contentView!.superview!, file: "private.png", description: "Private window")
      let film = spaces[1].tabs[1].id
      context.store.perform(.tab(space: spaces[1].id, tab: film))
      try await capture("film.png", "In orbit")
      try await recordPlayer(film)
    }
    try writeManifest()
    finish(nil)
  }

  private func recordPlayer(_ tab: UUID) async throws {
    // Never order a floating window. Cache the production controls separately from
    // the remote Chromium video surface, as for the main window.
    let controls = context.engine.pictureInPictureControls
    let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 270),
      styleMask: .borderless, backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.contentView = controls.view
    controls.view.setControlsShown(true, animated: false)
    try await settle()
    try save(controls.view, file: "controls.png", description: "Native PiP controls")
    for index in 0..<210 {
      _ = try await evaluate(tab, "v.pause(); v.currentTime=\((Double(index)+0.25)/30); true")
      try await wait("seek") { (try? await self.evaluate(tab, "!v.seeking && v.readyState>=2 && Math.abs(v.currentTime-\((Double(index)+0.25)/30))<0.003")) as? Bool == true }
      guard let url = try await evaluate(tab, "frame()") as? String,
        let data = Data(base64Encoded: String(url.split(separator: ",").last!))
      else { throw Failure("No decoded video") }
      try data.write(to: root.appending(path: "pip-\(index).jpg"))
    }
    panel.contentView = nil
  }
