// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

  // Offline 30 fps clock. Each frame samples the live window hierarchy and
  // current remote Chromium surface. Never schedule frames on a real display.
  private var filmRoot: URL? {
    ProcessInfo.processInfo.environment["FILM_TAKE"].map { URL(fileURLWithPath:$0) }
  }

  private func reel(_ range: Range<Int>, _ surface: NSView? = nil,
                    pages: [UUID]? = nil, layer: String = "screen",
                    action: (Int) async throws -> Void = { _ in }) async throws {
    guard let filmRoot else { return }
    print("REEL",layer,range)
    fflush(stdout)
    let tick = ContinuousClock()
    for f in range {
      let now = tick.now
      try await action(f)
      let dest = filmRoot.appending(path:String(format:"%@-%04d.jpg",layer,f))
      if FileManager.default.fileExists(atPath:dest.path) { continue }
      try await Task.sleep(for:.milliseconds(18))
      let ids = pages ?? (surface == nil ? context.store.session.selectedPage.map { [$0.tab.id] } ?? [] : [])
      var layers:[(NSView,NSImageView)] = []
      defer { for (view,image) in layers { image.removeFromSuperview(); view.isHidden=false } }
      let original = context.store.session.selectedPage?.tab.id
      var surfaces:[(UUID,NSImage)]=[]
      for id in ids {
        if ids.count>1 {
          context.store.perform(.tab(space:context.store.session.selectedSpaceID,tab:id))
          try await Task.sleep(for:.milliseconds(75))
        }
        let bytes:Data? = await withCheckedContinuation { continuation in
          runtime.captureProbeTabID(id.uuidString) { continuation.resume(returning:$0) }
        }
        guard let bytes, let image=NSImage(data:bytes) else { throw Failure("Missing capture at frame \(f)") }
        surfaces.append((id,image))
      }
      if ids.count>1, let original {
        context.store.perform(.tab(space:context.store.session.selectedSpaceID,tab:original))
        try await Task.sleep(for:.milliseconds(40))
      }
      for (id,image) in surfaces {
        guard let view=runtime.view(forTabID:id.uuidString),
          let parent=view.superview else { throw Failure("No live viewport at frame \(f)") }
        let layer=NSImageView(frame:view.frame)
        layer.image=image
        layer.imageScaling = .scaleAxesIndependently
        parent.addSubview(layer,positioned:.above,relativeTo:view)
        view.isHidden=true
        layers.append((view,layer))
      }
      let view=surface ?? context.window.contentView!.superview!
      guard !NSApp.isActive, NSApp.windows.allSatisfy({!$0.isVisible}) else {throw Failure("Window safety check failed")}
      try autoreleasepool {
        view.layoutSubtreeIfNeeded()
        let size=view.bounds.size
        let factor:CGFloat = filmRoot.lastPathComponent == "retina" || size.width <= 950 ? 2 : 1.5
        guard let bmp=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:Int(size.width*factor),
          pixelsHigh:Int(size.height*factor),bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,
          isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)
        else { throw Failure("No frame buffer") }
        bmp.size=size
        view.cacheDisplay(in:view.bounds,to:bmp)
        guard let data=bmp.representation(using:.jpeg,properties:[.compressionFactor:1.0])
        else { throw Failure("No frame bytes") }
        try data.write(to:dest,options:.atomic)
      }
      try await tick.sleep(until:now.advanced(by:.nanoseconds(33333333)))
    }
  }

  private func recordSearch(_ spaces:[BrowserSpace]) async throws {
    guard filmRoot != nil else {return}
    let store=context.store
    store.dismissCommand()
    try await settle()
    try await reel(844..<914) { f in
      if f == 846 {store.showCommand()}
      if (857...885).contains(f) {
        store.commandQuery=String("garden".prefix(1+(f-857)/5))
      }
      if f == 896 || f == 902 {store.moveCommandSelection(by:1)}
      if f == 910 {store.acceptCommand(); try await self.settle()}
    }
    try await select(space:"Studio")
  }

  private func recordInspector(_ inspector:InspectorModel, tab:UUID) async throws {
    guard filmRoot != nil else {return}
    try await reel(1519..<1553) { f in
      if [1521,1527,1538].contains(f) {
        let css = f == 1521 ? "header" : f == 1527 ? "button" : "h1"
        let _:Bool = await withCheckedContinuation { c in
          self.runtime.inspectorProbePointer(inTabID:tab.uuidString,selector:css,frames:[],click:false,modifiers:0) { c.resume(returning:$0) }
        }
      }
    }
  }

  private func recordPaste(_ tab:UUID, text:String) async throws {
    guard filmRoot != nil else {return}
    let fields=text.components(separatedBy:"Selected element:").last!.components(separatedBy:"\n\n")[0]
    let literal=String(decoding:try JSONEncoder().encode(fields),as:UTF8.self)
    _ = try await evaluate(tab,"""
      document.body.innerHTML='<main style="padding:4vw"><small>Folio   /   Alder   /   Draft</small><h1 style="font-size:5.2vw">Review notes</h1><pre style="font-size:2vw;background:#e2f0dc;padding:1vw 3vw;border-radius:2vw" id="selection"></pre><input autofocus style="width:100%;font:3.2vw S;padding:2vw;border:1px solid #aed3bb;border-radius:1vw" placeholder="Ask about this heading"></main>';true
      """)
    try await reel(1617..<1688) { f in
      if f==1619 {
        _ = try await self.evaluate(tab,"document.querySelector('pre').textContent='Selected element:'+\(literal);document.querySelector('input').focus();true")
      }
      if (1634...1679).contains(f) {
        _ = try await self.evaluate(tab,"document.querySelector('input').value='Keep the title on one line.'.slice(0,\(1+(f-1634)*27/45));true")
      }
    }
  }

  private func recordPrivate() async throws {
    guard filmRoot != nil, let host else {return}
    host.perform(.newPrivateWindow)
    try await wait("Hidden private owner") { !host.privateWindowOwners.isEmpty }
    let owner=host.privateWindowOwners[0]
    owner.window.setFrame(NSRect(origin:.zero,size:size),display:false)
    try await settle()
    try await reel(1969..<2011,owner.window.contentView!.superview!) { f in
      if f==1993 {owner.store.showCommand()}
      if f==2005 {owner.store.dismissCommand()}
    }
  }

  // Fictional desktop props live in the isolated page. These surfaces have
  // no access to a shell, account provider, screen, or connected device.
  private func pickups() async throws {
    if filmRoot.map({FileManager.default.fileExists(atPath:$0.appending(path:"screen-1968.jpg").path)}) == true {
      try await recovery()
      return
    }
    let t = context.store.session.selectedSpace.tabs[0]
    let id = t.id
    _ = try await loaded(id, expected:t.url)
    _ = try await evaluate(id,"""
      document.body.innerHTML=`<style>
      body{color:#123931;background:#fffdf8;font:5.2vw S;margin:0;padding:7vw}
      nav{height:6vw;color:#dd846b;font-size:4vw;letter-spacing:.5vw}
      h2{font:700 6.5vw/1.1 S;margin:3vw 0}
      section{border-radius:2vw;padding:1vw 2vw;margin:1vw 0}
      section.on{background:#d2eedc}
      button{font:4vw S;color:white;border:0;border-radius:6vw;padding:2vw 6vw;background:#00533b}
      </style><nav>● <span style="color:#f5b755">●</span> <span style="color:#60b68d">●</span></nav><main></main>`;
      true
      """)
    _ = try await evaluate(id,"document.querySelector('main').innerHTML='<h2>Choose a profile</h2><section style=\"color:#215d89\">●　 Studio</section><section style=\"color:#b65847\">●　 Personal</section><section style=\"color:#007854\">●　 Client</section>';true")
    try await reel(26..<85,layer:"accounts") { f in
      if [40,57,72].contains(f) {
        _ = try await self.evaluate(id,"document.querySelectorAll('section').forEach((el,i)=>el.classList.toggle('on',i===\(f==40 ? 0:f==57 ? 1:2)));true")
      }
    }
    _ = try await evaluate(id,"""
      document.body.style='background:#102d2c;color:white;padding:3vw 6vw;font:4vw monospace';
      document.querySelector('main').innerHTML='<div id="line"></div><div style="margin:3vw 0;font-size:3vw" id="sub"></div><a style="color:#99ffd5"></a>';true
      """)
    try await reel(73..<122,layer:"terminal") { f in
      _ = try await self.evaluate(id,"line.textContent='$ '+'alder preview'.slice(0,\(max(0,f-84)));sub.textContent=\(f>=98 ? "'Open your client workspace'":"''");document.querySelector('a').textContent=\(f>=101 ? "'orbit.shaar.arcusis.com/garden'":"''");document.querySelector('a').style.textDecoration=\(f>=110 ? "'underline'":"'none'");true")
    }
    _ = try await evaluate(id,"""
      document.body.removeAttribute('style');document.querySelector('main').innerHTML='<span style="font:4vw S">Alder　/　Client preview</span><h2>You’re signed in as<br>the wrong account.</h2><button>Switch account</button>';true
      """)
    try await reel(121..<225,layer:"wrong") { f in
      if [140,158,178,198,208].contains(f) {
        _ = try await self.evaluate(id,"document.querySelector('button').style.background=\(f==178 ? "'#07976a'":"'#00533b'");document.querySelector('button').innerText=\(f>=198 ? "'Choose profile…'":"'Switch account'");document.querySelector('h2').style.color=\(f==158 ? "'#ae4a31'":"'#123931'");true")
      }
    }
    _ = try await evaluate(id,"document.body.style='margin:0;padding:0';document.body.innerHTML='<img src=flight0.jpg style=width:100vw;height:100vh;object-fit:cover>';for(let i=0;i<14;i++)new Image().src='flight'+i+'.jpg';true")
    try await settle()
    try await reel(1420..<1434,layer:"video") { f in
      _ = try await self.evaluate(id,"document.images[0].src='flight\(f-1420).jpg';true")
    }
    guard context.engine.navigateCurrentPage(to:URL(string:"http://garden.test:10900/")!) else {throw Failure("Fixture navigation")}
    try await Task.sleep(for:.seconds(3))
    try await reel(1941..<1969) { f in
      if f==1953 { _ = try? await self.evaluate(id,"document.querySelector('#details-button')?.click();true") }
    }
    try await recovery()
  }


  private func recovery() async throws {
    let store = context.store
    let space = store.session.spaces[1]
    let garden = space.tabs[1]
    try await select(space:"Alder")
    store.perform(.tab(space:space.id,tab:garden.id))
    _ = try await loaded(garden.id,expected:garden.url)
    try await settle()
    try await reel(914..<932)
    store.togglePin(garden.id)
    store.closeTab(garden.id)
    try await select(space:"Alder")
    try await reel(932..<953)
    guard store.reopenLastClosedTab(), let page=store.session.selectedPage else {throw Failure("Reopen failed")}
    _ = try await loaded(page.tab.id,expected:garden.url)
    try await settle()
    try await reel(953..<984)
  }
