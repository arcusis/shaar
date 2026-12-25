// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The staged session that the App Store screenshots show; capture.py puts it into the probe.

  static func seed() throws -> BrowserSession {
    let base = "https://orbit.shaar.arcusis.com/"
    func tab(_ slug: String, _ title: String, _ pinned: Bool = true) -> BrowserTab {
      BrowserTab(url: URL(string: base + slug)!, title: title, isPinned: pinned)
    }
    let rtl = BrowserLanguage.currentLaunchLanguage.isRightToLeft
    let hebrew = ProcessInfo.processInfo.environment["SHAAR_MARKETING_LOCALE"] == "he"
    let profiles = [
      BrowserProfile(name: hebrew ? "עבודה" : "Work", tint: .forest, symbol: "briefcase"),
      BrowserProfile(name: hebrew ? "אישי" : "Personal", tint: .ocean, symbol: "person"),
      BrowserProfile(name: hebrew ? "סטודיו" : "Studio", customRGB: SpaceRGBColor(hex: "#DCA34B"), symbol: "paintbrush")
    ]
    let spaces = [
      BrowserSpace(profileID: profiles[0].id, name: rtl ? "מחקר" : "Research",
        symbol: "book", tint: .forest, tabs: hebrew ? [
          tab("night", "זריחת הירח"), tab("dawn", "אור ראשון"),
          tab("eclipse", "ליקוי ירח"), tab("stars", "מפות כוכבים"),
          tab("moon", "אטלס הירח", false), tab("guide", "מדריך לשמיים", false)
        ] : rtl ? [
          tab("he", "זריחת הירח"), tab("solar", "מערכת השמש", false),
          tab("eclipse", "ליקוי ירח", false), tab("galaxy", "שביל החלב", false),
          tab("stars", "קבוצות כוכבים", false)
        ] : [
          tab("en", "Field Notes"), tab("dawn", "First Light"),
          tab("eclipse", "Lunar Eclipse"), tab("stars", "Star Maps"),
          tab("moon", "Moon Atlas", false), tab("guide", "Sky Guide", false)
        ]),
      BrowserSpace(profileID: profiles[1].id, name: hebrew ? "טיולים" : "Travel", symbol: "airplane", tint: .ocean,
        tabs: [tab("dawn", hebrew ? "אור ראשון" : "First Light"), tab("trails", hebrew ? "שביל החוף" : "Coastal Trails"), tab("map", hebrew ? "מפות" : "Maps", false)]),
      BrowserSpace(profileID: profiles[2].id, name: hebrew ? "עיצוב" : "Design", symbol: "paintbrush", tint: .rose,
        tabs: [tab("studio", hebrew ? "סטודיו אורביט" : "Orbit Studio"), tab("palette", hebrew ? "צבעים" : "Colors"), tab("type", hebrew ? "טיפוגרפיה" : "Typography", false)])
    ]
    var session = try BrowserSession(profiles: profiles, spaces: spaces, selectedSpaceID: spaces[0].id)
    if !rtl || hebrew {
      let research = spaces[0]
      if let folder = session.addFolder(name: hebrew ? "תצפיות" : "Observations", in: research.id) {
        for page in research.tabs[2...3] {
          _ = session.moveTab(page.id, from: research.id, to: research.id, pinned: true, folderID: folder)
        }
      }
      let labels = [["אטלס","רשימות","לוח שנה","שמיים"],["מפות","מסלולים","כרטיסים"],["עיצוב","צבע","טיפוגרפיה","גלריה"]]
      for (index, titles) in [["Atlas","Notes","Calendar","Sky"],["Maps","Routes","Tickets"],["Design","Color","Type","Gallery"]].enumerated() {
        for (item, title) in titles.enumerated() {
          _ = session.addFavorite(profileID: profiles[index].id,
            originalURL: URL(string: base + "favorite/" + title.lowercased())!, title: hebrew ? labels[index][item] : title)
        }
      }
    }
    return session
  }

  private func captureAll() async throws {
    NSApp.appearance = NSAppearance(named: .aqua)
    let workspace = try BrowserWorkspaceStore(initialSession: Self.seed())
    let host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
      presentation: .hiddenProbe, usesPrimaryWindow: false,
      keyWindow: { [weak self] in self?.context?.window },
      screens: { [NSRect(x: 0, y: 0, width: 1920, height: 1200)] })
    self.host = host
    try host.restore()
    guard let context = host.contexts.values.first else { throw Failure("Hidden host missing.") }
    self.context = context
    context.window.appearance = NSAppearance(named: .aqua)
    context.window.setFrame(NSRect(origin: .zero, size: size), display: false)
    try await settle()
    let hebrew = ProcessInfo.processInfo.environment["SHAAR_MARKETING_LOCALE"] == "he"
    if BrowserLanguage.currentLaunchLanguage.isRightToLeft && !hebrew {
      try await capture("rtl.png", "Hebrew field notes")
      finish(nil)
      return
    }

    let store = context.store
    let spaces = store.session.spaces
    for (index, space) in spaces.enumerated() {
      try await select(space: space.name)
      for favorite in store.session.favorites(for: space.profileID) {
        guard store.selectFavorite(favorite.id), let tab = store.session.selectedPage?.tab else {
          throw Failure("Missing Favorite")
        }
        _ = try await loaded(tab.id, expected: tab.url)
      }
      try await select(space: space.name)
      try await capture("profile-\(index).png", space.name)
    }
    try await select(space: spaces[0].name)
    let pages = spaces[0].tabs
    for tab in pages.filter({ $0.isPinned }).reversed() {
      store.perform(.tab(space: spaces[0].id, tab: tab.id))
      _ = try await loaded(tab.id, expected: tab.url)
    }
    try await select(space: spaces[0].name)
    if hebrew {
      let night = pages.first { $0.url.path == "/night" }!
      store.perform(.tab(space: spaces[0].id, tab: night.id))
      _ = try await loaded(night.id, expected: night.url)
    }
    try await capture("pins.png", "Research pins and folder")
    guard store.showLibraryDrawer(.spaces) else { throw Failure("Missing Spaces") }
    try await settle()
    try save(context.window.contentView!.superview!, file: "drawer.png", description: "Spaces drawer")
    store.closeLibraryDrawer()
    try await settle()
    let overview = LibrarySpacesOverview(
      store: store, query: "", onSelectSpace: { _ in },
      onSelectTab: { _, _ in }, onEditSpace: { _ in }, onCreateSpace: {})
    let cards = NSHostingView(rootView: overview.environment(\.colorScheme, .light))
    let library = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 936, height: 365),
                           styleMask: [], backing: .buffered, defer: false)
    library.contentView = cards
    try await settle()
    try save(cards, file: "overview.png", description: "Three profiles")
    store.showCommand()
    store.commandQuery = hebrew ? "ירח" : "moon"
    try await capture("search.png", "Moon search")
    store.dismissCommand()
    try await settle()
    let first = pages.first { $0.url.path == (hebrew ? "/night" : "/en") }!.id
    let other = pages.first { $0.url.path == "/dawn" }!.id
    store.splitTabs(first, other)
    try await settle()
    guard store.selectedSplit != nil else { throw Failure("Missing split") }
    try await capture("split.png", "Two live pages")
    store.unsplitTab(first)
    try await settle()
    store.perform(.tab(space: spaces[0].id, tab: first))
    try await settle()
    if hebrew { try await capture("rtl.png", "Hebrew field notes") }
    try await captureInspector()
    try await settle()
    let profile = store.session.selectedSpace.profileID
    if hebrew {
      host.perform(.newPrivateWindow)
      try await wait("Hidden private start page") {
        guard let owner = host.privateWindowOwners.first else { return false }
        return !owner.window.isVisible && owner.store.showsStartPage
      }
      let owner = host.privateWindowOwners[0]
      owner.window.setFrame(NSRect(x: 0, y: 0, width: 1100, height: 720), display: false)
      try await settle()
      try save(owner.window.contentView!.superview!, file: "private.png", description: "Private browsing")
    }
    finish(nil)
  }

  private func captureInspector() async throws {
    guard let target = context.engine.siteControlTarget else { throw Failure("Missing page") }
    context.engine.toggleInspector(for: target)
    guard let inspector = context.engine.inspectors[target.tabID] else { throw Failure("Missing Inspector") }
    defer { inspector.close() }
    try await wait("Inspector bootstrap") {
      try await inspector.evaluate("!!globalThis.__shaarInspectorV2") as? Bool == true
    }
    try await settle()
    _ = try await inspector.evaluate("__shaarInspectorV2.select(document.querySelector('h1'))")
    try await wait("Heading selection") {
      _ = await inspector.refresh()
      return inspector.selection?.locked == true && inspector.mode == .locked
    }
    try await capture("inspector.png", "Locked heading")
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let ai = inspector.aiCopy
    ai.screenshotCache = .init(directory: root.appending(path: "inspector-cache"))
    await ai.copyElement(to: board)
    guard ai.failure == nil,
      let text = board.pasteboardItems?.first?.string(forType: .string),
      text.hasPrefix("Attached browser context from https://orbit.shaar.arcusis.com/")
    else { throw Failure(ai.failure ?? "Missing inspector text") }
    let safe = text.components(separatedBy: .newlines).filter {
      !$0.contains("/Users/") && !$0.contains("/var/") && !$0.contains("file://")
    }.joined(separator: "\n")
    try safe.write(to: root.appending(path: "prompt.txt"), atomically: true, encoding: .utf8)
  }

  // Cache both native split panes with the engine's own viewport images.
  private func capture(_ file: String, _ description: String) async throws {
    try await settle()
    let store = context.store
    let selected = store.session.selectedPage!.tab
    let ids = store.selectedSplit?.tabIDs ?? [selected.id]
    var restore: [(NSView, NSImageView)] = []
    defer {
      for (page, replacement) in restore {
        page.isHidden = false
        replacement.removeFromSuperview()
      }
    }
    var frames: [(NSView, NSImage)] = []
    // The engine captures only the active pane. Finish on the original selection.
    for id in ids.filter({ $0 != selected.id }) + [selected.id] {
      if ids.count > 1 {
        store.focusSplitTab(id)
        try await settle()
      }
      guard let tab = store.session.page(forTabID: id)?.tab,
        tab.url.host() == "orbit.shaar.arcusis.com", tab.url.scheme == "https"
      else { throw Failure("Unexpected document") }
      _ = try await loaded(id, expected: tab.url)
      let data: Data? = await withCheckedContinuation { continuation in
        runtime.captureProbeTabID(id.uuidString) { continuation.resume(returning: $0) }
      }
      guard let data, let image = NSImage(data: data), let bitmap = NSBitmapImageRep(data: data),
        let page = runtime.view(forTabID: id.uuidString), page.superview != nil
      else { throw Failure("Missing viewport") }
      let density = CGFloat(bitmap.pixelsWide) / page.bounds.width
      guard density >= 1, abs(CGFloat(bitmap.pixelsHigh) - page.bounds.height * density) < 2 else {
        throw Failure("Viewport mismatch")
      }
      frames.append((page, image))
    }
    for (page, image) in frames {
      guard let parent = page.superview else { throw Failure("Detached viewport") }
      let replacement = NSImageView(frame: page.frame)
      replacement.image = image
      replacement.imageScaling = .scaleAxesIndependently
      parent.addSubview(replacement, positioned: .above, relativeTo: page)
      page.isHidden = true
      restore.append((page, replacement))
    }
    try save(context.window.contentView!.superview!, file: file, description: description)
  }
