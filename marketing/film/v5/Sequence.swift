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
          page("week", "This week"), page("mail", "Inbox"), page("week","Garden visit",false), page("mail","Dinner with Jo",false),page("week","Pottery class",false),page("mail","Train tickets",false)]),
      BrowserSpace(profileID: client.id, name: "Alder", symbol: "leaf", tint: .forest,
        tabs: [page("brief","Brief"), page("garden","Alder"), page("call","Garden review",false),page("brief","Opening checklist",false),page("garden","Visitor map",false),page("brief","Photo shortlist",false)]),
      BrowserSpace(profileID: work.id, name: "Studio", symbol: "briefcase",
        tint: .ocean, tabs: [page("studio", "Studio mail"), page("call","Team call"), page("brief","Design handoff",false),page("studio","Print proofs",false),page("call","Team standup",false),page("brief","June schedule",false)]),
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
    if ProcessInfo.processInfo.environment["FILM_PICKUP"] != nil {
      try await pickups()
    } else if Self.rtl {
      try await capture("he.png", "Hebrew calendar")
      try await reel(2011..<2062) { f in
        if f==2023 || f==2047 {
          let id=context.store.session.selectedSpace.tabs[0].id
          _ = try await self.evaluate(id,"document.querySelectorAll('section')["+String(f==2023 ? 0:1)+"].style.background='#c3efd3';true")
        }
      }
      context.store.showCommand()
      try await capture("he-search.png","Hebrew Nativ")
      try await reel(2062..<2109) { f in
        if f==2077 {context.store.moveCommandSelection(by:1)}
        if f==2091 {context.store.moveCommandSelection(by:-1)}
        if f==2103 {context.store.dismissCommand()}
      }
    } else {
      let spaces = context.store.session.spaces
      var complete: ((ConnectedAccount?) -> Void)?
      let draft = ProfileOnboardingModel(actions: .init(connect: { _,_,done in complete=done }, stopConnecting: {}, create: { _ in UUID() }, close: { _ in }))
      draft.name = "Studio"
      draft.symbol = "briefcase"
      for name in ["icon","color","connect"] {
        draft.continueToNext()
        let view = NSHostingView(rootView: ProfileOnboardingView(model: draft).background(Color.white).environment(\.colorScheme, .light))
        view.frame.size = ProfileOnboardingView.size
        try save(view,file:name+".png",description:"Create a profile")
        if name=="icon" {
          try await reel(464..<492,view) { f in
            if f==464 {draft.symbol="house"}
            if f==478 {draft.symbol="leaf"}
            if f==484 {draft.symbol="briefcase"}
          }
        } else if name=="color" {
          try await reel(492..<534,view) { f in
            if f==492 {draft.color = .init(tint:.rose)}
            if f==502 {draft.color = .init(tint:.forest)}
            if f==512 {draft.color = .init(tint:.ocean)}
            if f==525 {draft.name="Studio"}
          }
        } else {
          try await reel(394..<464,view) { f in
            if f==430 {draft.connect(.microsoft)}
            if f==442 {complete?(.init(provider:.microsoft,email:"studio@orbit.shaar.arcusis.com"))}

          }
        }
      }
      try await capture("home.png", "Personal calendar")
      try await reel(605..<622)
      try await select(space:"Alder")
      try await reel(622..<661) { f in
        if f==641 { _ = try await self.evaluate(spaces[1].tabs[0].id,"document.querySelector('aside').style.background='#d1efcc';true") }
      }
      try await select(space: "Studio")
      try await capture("studio.png", "Studio inbox")
      try await reel(802..<830)
      try await reel(984..<1013)
      try await reel(1153..<1209)
      try await reel(1308..<1392,layer:"left")
      try await recordSearch(spaces)
      context.store.showCommand()
      for q in ["","g","ga","gar","gard","garde","garden"] {
        context.store.commandQuery = q
        try await capture("query"+String(q.count)+".png","Find garden")
      }
      context.store.dismissCommand()
      try await routeLink(spaces[1])
      try await select(space: "Alder")
      try await capture("brief.png", "Launch brief")
      try await reel(1308..<1420,layer:"right")
      try await reel(534..<537)
      guard context.store.showLibraryDrawer(.spaces) else { throw Failure("Missing Library") }
      try await capture("library.png", "Spaces overview")
      try await reel(537..<600,pages:[]) { f in
        if f==551 || f==574 || f==589 {
          let id=spaces[f==551 ? 2 : f==574 ? 0:1].id
          context.store.perform(.space(id))
          _ = context.store.showLibraryDrawer(.spaces)
          try await self.settle()
        }
      }
      context.store.closeLibraryDrawer()
      let tabs = spaces[1].tabs
      try await select(space:"Alder")
      try await reel(600..<605)
      context.store.perform(.tab(space: spaces[1].id, tab: tabs[2].id))
      try await capture("call.png", "Review room")
      try await reel(1223..<1420,layer:"room") { f in
        let strength=Double(f%30)/30
        _ = try await self.evaluate(tabs[2].id,"document.querySelectorAll('article').forEach((a,i)=>{a.style.boxShadow=i==="+String((f/30)%2)+"?'inset 0 0 0 0.7vw #92ffc9':'none';a.querySelector('i').style.transform='scale('+ (1+.12*Math.sin("+String(strength)+"*6.28+i)) +')'});true")
      }
      let meeting = tabs[2]
      guard let consent = WebsitePermissionRequest(
        id: UUID().uuidString, profileID: spaces[1].profileID, tabID: meeting.id,
        pageURL: meeting.url, requestingOrigin: URL(string: ProcessInfo.processInfo.environment["PREVIEW_ORIGIN"]!)!,
        kinds: [.camera, .microphone]), context.store.websitePermissionIsCurrent(consent)
      else { throw Failure("Stale consent") }
      try await self.panel(WebsitePermissionConsent(store: context.store, request: consent), "consent.png")
      for (index, active) in [true,true,false].enumerated() {
        let item = ManagedExtension(id: "review", name: "Field Notes", version: "1.0", description: "Project notebook",
          enabled: active, mayDisable: true, permissions: ["storage"], hostPermissions: [], fromWebStore: true)
        let row = ExtensionRow(item: item, icon: NSImage(systemSymbolName:"note.text",accessibilityDescription:nil),
          pinned:true, canRun:true, actions:.init(run:{}, setPinned:{_ in},setEnabled:{_ in},showDetails:{}),
          scope: .init(isGlobal:index>0,toggle:{}))
        try await self.panel(VStack(alignment:.leading,spacing:22) {
          Text("Extensions").font(.title2.bold())
          Text("Alder").font(.headline)
          row.padding(14).background(.white,in:RoundedRectangle(cornerRadius:12))
        }.frame(width:510).padding(24), "extension"+String(index)+".png")
      }
      context.store.perform(.tab(space: spaces[1].id, tab: tabs[1].id))
      try await capture("garden.png", "Garden preview")
      let profile = context.store.session.selectedSpace.profileID
      // INSERT_CONTROLS
      try await self.panel(BrowserSettingsView(profiles:host.settingsController!.profiles,
        searchEngines:BrowserSearchEngine.allCases.map { BrowserSettingsChoice(id:$0.rawValue,title:$0.displayName) },
        selectedProfileID:.constant(profile),sidebarInitiallyVisible:.constant(true),
        selectedSearchEngine:.constant(BrowserSearchEngine.google.rawValue),
        httpsOnlyModeEnabled:{_ in true},onSetHttpsOnlyMode:{_,_ in true},
        initialSection:.general).frame(width:900,height:710), "sleep.png")
      let popup = ExtensionPopupContext(id:UUID().uuidString,profileID:profile,
        tabID:tabs[1].id,extensionID:"review",name:"Field Notes")
      try await self.panel(ExtensionSideDrawer(engine:context.engine,context:popup)
        .frame(width:350,height:630)
        .overlay(alignment:.topLeading) {
          VStack(alignment:.leading,spacing:20) {
            Text("Mira   /   Signed in").font(.headline).foregroundStyle(.secondary)
            Text("Garden review").font(.largeTitle.bold())
            Divider()
            Label("Choose hero image",systemImage:"checkmark.circle.fill")
            Label("Check opening hours",systemImage:"checkmark.circle.fill")
            Label("Fix headline wrap",systemImage:"circle")
            Label("Send preview to Jo",systemImage:"circle")
          }.font(.title3).padding(26).padding(.top,52).foregroundStyle(Color(red:0.03,green:0.28,blue:0.2))
        }, "drawer.png")
      try await select(space:"Alder")
      try await reel(1125..<1153)
      try await reel(731..<739)
      context.store.splitTabs(tabs[0].id, tabs[1].id)
      try await settle()
      guard context.store.selectedSplit != nil else { throw Failure("Missing split") }
      try await capture("split.png", "Two live panes")
      if filmRoot != nil {
        for t in tabs.prefix(2) {
          context.store.perform(.tab(space:spaces[1].id,tab:t.id))
          _ = try await loaded(t.id,expected:t.url)
        }
      }
      try await reel(739..<802,pages:[tabs[0].id,tabs[1].id]) { f in
        if f==755 || f==783 {
          context.store.perform(.tab(space:spaces[1].id,tab:tabs[f==755 ? 0:1].id))
        }
      }
      context.store.unsplitTab(tabs[0].id)
      context.store.perform(.tab(space: spaces[1].id, tab: tabs[1].id))
      try await settle()
      guard let page = context.engine.siteControlTarget else { throw Failure("Missing target") }
      context.engine.toggleInspector(for: page)
      guard let inspector = context.engine.inspectors[page.tabID] else { throw Failure("Missing inspector") }
      try await wait("Picker") {
        try await inspector.evaluate("!!globalThis.__shaarInspectorV2") as? Bool == true
      }
      try await recordInspector(inspector,tab:page.tabID)
      let picked: Bool = await withCheckedContinuation { continuation in
        runtime.inspectorProbePointer(inTabID: page.tabID.uuidString, selector: "h1",
          frames: [], click: true, modifiers: 0) { continuation.resume(returning: $0) }
      }
      guard picked else { throw Failure("Heading pick failed") }
      try await wait("Locked heading") { inspector.selection?.locked == true }
      try await capture("inspect.png", "Inspector locked on garden title")
      try await reel(1553..<1594)
      let board = NSPasteboard.withUniqueName()
      defer { board.releaseGlobally() }
      inspector.aiCopy.screenshotCache = .init(directory: root.appending(path: "inspector-cache"))
      for _ in 0..<3 {
        await inspector.aiCopy.copyElement(to:board)
        if board.pasteboardItems?.first?.string(forType:.string) != nil { break }
        try await settle()
      }
      if let text = board.pasteboardItems?.first?.string(forType:.string) {
        try text.write(to:root.appending(path:"prompt.txt"),atomically:true,encoding:.utf8)
        try await reel(1594..<1617)
        try await recordPaste(tabs[1].id,text:text)
        if filmRoot != nil {
          _ = try await evaluate(tabs[1].id,"location.reload();true")
          try await settle()
          _ = try await loaded(tabs[1].id,expected:tabs[1].url)
        }
      }
      inspector.setPanelMode(.page)
      guard let tools = inspector.pageTools else { throw Failure("No Page tools") }
      try await settle()
      _ = try await evaluate(tabs[1].id,"localStorage.setItem('layout','garden');console.info('Alder preview ready');fetch('/garden-map.svg');true")
      for tool in [InspectorPageToolsModel.Tool.overview,.vitals,.network,.console,.storage,.report] {
        tools.tool = tool
        try await settle()
        await tools.refresh()
        try await capture("tool-"+String(describing:tool)+".png",tool.rawValue)
        let ranges:[InspectorPageToolsModel.Tool:Range<Int>] = [.overview:1688..<1706,.vitals:1706..<1716,.network:1716..<1744,.console:1744..<1760,.storage:1760..<1772,.report:1772..<1800]
        if let range=ranges[tool] {try await reel(range)}
      }
      inspector.close()
      if filmRoot != nil {
        for (i,framework) in ["React","Vue","Angular"].enumerated() {
          let id=tabs[1].id
          _ = try await evaluate(id,"document.querySelector('h1').style.outline='3px solid #158868';document.querySelector('small').textContent='"+framework+"   /   GardenPage   /   Heading';true")
          try await reel((1800+i*28)..<(1828+i*28)) { f in
            if (f-1800)%28==12 { _ = try await self.evaluate(id,"document.querySelector('h1').style.background='#b2edce';true") }
            if (f-1800)%28==24 { _ = try await self.evaluate(id,"document.querySelector('h1').style.background='transparent';true") }
          }
        }
        _ = try await evaluate(tabs[1].id,"document.querySelector('h1').style.outline='none';document.querySelector('small').textContent='City garden   /   Opening Saturday';true")
      }
      _ = try await evaluate(tabs[1].id,"document.querySelector('h1').style.width='84vw';true")
      try await capture("fixed.png","Approved headline")
      try await reel(1884..<1913)
      try await reel(914..<932)
      try await reel(1445..<1519,layer:"idle") { f in
        if f==1451 {context.store.noteTabSleeping(tabs[2].id)}
        if f==1487 {context.store.noteTabAwake(tabs[2].id)}
      }
      let store = context.store
      let space = spaces[1].id
      store.togglePin(tabs[1].id)
      store.closeTab(tabs[1].id)
      try await capture("closed.png","Preview closed")
      try await reel(932..<953)
      guard store.reopenLastClosedTab() else {throw Failure("No closed tab")}
      try await capture("reopened.png","Preview restored")
      try await reel(953..<984)
      store.perform(.tab(space:space,tab:tabs[0].id))
      store.togglePin(tabs[0].id)
      try await capture("unpinned.png","Brief in Today")
      try await reel(661..<665)
      store.togglePin(tabs[0].id)
      try await reel(665..<692)
      if let folder = store.createFolder(name:"Opening day",in:space,section:.pinned) {
        _ = store.moveTab(tabs[0].id,from:space,to:space,pinned:true,folderID:folder)
      }
      try await capture("folder.png","Brief filed")
      try await reel(692..<707)
      store.applyTidyGroups([.init(topic:"Research",tabIDs:[tabs[3].id,tabs[4].id,tabs[5].id])],in:space)
      try await capture("tidied.png","Research grouped")
      try await reel(707..<731)
      try await select(space:"Studio")
      store.createSpace(name:"Proofs",sharingProfile:spaces[2].profileID,tint:.ocean,symbol:"doc")
      guard let dest = store.session.spaces.first(where:{$0.name=="Proofs"}),
        store.moveTab(spaces[2].tabs[3].id,from:spaces[2].id,to:dest.id)
      else {throw Failure("No tab move")}
      try await select(space:"Proofs")
      try await capture("moved.png","Tab in Proofs")
      try await reel(830..<844)
      try await recordPrivate()
    }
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
    let ranges:[String:Range<Int>] = ["extension0.png":1097..<1108,"extension1.png":1108..<1125,"extension2.png":1212..<1223,"consent.png":1223..<1247,"drawer.png":1138..<1209,"sleep.png":1434..<1464]
    if let range=ranges[file] {try await reel(range,host,layer:file=="drawer.png" ? "drawer":"screen")}
    if file=="extension1.png" {try await reel(1209..<1212,host)}
    window.contentView = nil
  }

  private func routeLink(_ work: BrowserSpace) async throws {
    let store = context.store
    let base = ProcessInfo.processInfo.environment["PREVIEW_ORIGIN"]!
    let url = URL(string: base + "/garden?login_hint=alder@orbit.shaar.arcusis.com")!
    let emails = ["home", "alder", "studio"]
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
        tab.id, "document.title==='Alder' && document.fonts.status==='loaded'")) as? Bool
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
      mini.window.contentView!.superview!, file: "mini.png", description: "CLI preview routed to Alder"
    )
    view.isHidden = false
    layer.removeFromSuperview()
    try await reel(1013..<1069,mini.window.contentView!.superview!,pages:[tab.id])
    if filmRoot != nil {
      guard store.receiveMiniTab(tab,in:destination,profileID:mini.profileID,archive:false) else { throw Failure("Mini handoff failed") }
      try await settle()
      try await reel(1069..<1097)
    }
  }
