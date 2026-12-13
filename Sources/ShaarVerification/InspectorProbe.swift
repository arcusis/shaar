// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import ChromiumBridgeVerification
import Foundation
import SwiftUI

@testable import ArcusisBrowser

/// Real renderer input and native Inspector captures in disposable, offscreen windows.
@MainActor
final class InspectorProbe {
  let engine: BrowserEngine
  let store: BrowserStore
  let root: URL
  let fixture: URL
  let phase: String
  private var checks: [String] = []

  init(engine: BrowserEngine, store: BrowserStore, root: URL, fixture: URL, phase: String) {
    self.engine = engine
    self.store = store
    self.root = root
    self.fixture = fixture
    self.phase = phase
  }

  func run() async throws -> [String] {
    do {
      try await exercise()
      try report(nil)
      return checks
    } catch {
      try? report(error)
      throw error
    }
  }

  private func exercise() async throws {
    let returning = store.session.selectedSpaceID
    try expect(
      store.createSpace(
        name: "Inspector fixture", sharingProfile: store.session.selectedSpace.profileID,
        tint: .ocean), "Inspector fixture space opens")
    let space = store.session.selectedSpaceID
    var address = URLComponents(url: fixture, resolvingAgainstBaseURL: false)!
    address.host = "inspector.localhost"
    address.path = "/inspector"
    address.query = nil
    store.perform(.open(address.url!))
    try await loaded(host: "inspector.localhost")
    let target = try require(engine.siteControlTarget, "Inspector fixture has an owned page")
    let identity = target.tabID.uuidString
    let oldFrame = engine.runtime.view(forTabID: identity)?.frame
    let keyWindow = NSApp.keyWindow
    engine.toggleInspector(for: target)
    let model = try require(engine.inspectors[target.tabID], "Inspector model exists")
    try await wait("Inspector page script installs") {
      try await model.evaluate("!!globalThis.__shaarInspectorV2") as? Bool == true
    }
    try await wait("native dock gives Inspector its own layout space") {
      self.engine.runtime.window(forID: self.engine.windowID)?.contentView?.layoutSubtreeIfNeeded()
      guard let before = oldFrame, let after = self.engine.runtime.view(forTabID: identity)?.frame
      else { return false }
      return after.width > 0 && after.height > 0
        && (after.width < before.width || after.height < before.height)
    }
    try await proveLayoutOverlays(model)
    try await proveAccessibleName(model)
    try await provePickerNavigation(model)
    try expect(
      NSApp.keyWindow === keyWindow
        && engine.runtime.window(forID: engine.windowID)?.isVisible == false,
      "Inspector never orders a window or changes desktop focus")
    try await componentDetails()
    checks += try await InspectorAICopyProbe(
      engine: engine, store: store, root: root, fixture: fixture, phase: phase
    ).run()
    if phase == "initial"
      && ProcessInfo.processInfo.environment["SHAAR_INSPECTOR_PUBLIC_CAPTURE"] == "1"
    {
      try await publicCaptures()
    }
    try expect(
      NSApp.keyWindow === keyWindow
        && engine.runtime.window(forID: engine.windowID)?.isVisible == false,
      "all Inspector feature captures preserve desktop focus and remain offscreen")
    store.perform(.space(returning))
    try expect(store.removeSpace(space), "Inspector fixture tabs close")
    try await wait("closing tab releases its Inspector") {
      self.engine.inspectors[target.tabID] == nil
    }
  }

  private func provePickerNavigation(_ model: InspectorModel) async throws {
    // Keep the same offscreen renderer active from the first animation-frame hover
    // through the last key. Ordering the window out between events can lose focus.
    let tabID = model.target.tabID.uuidString
    engine.runtime.probeSetRendererMetricsVisible(true, forTabID: tabID)
    defer { engine.runtime.probeSetRendererMetricsVisible(false, forTabID: tabID) }
    guard let window = engine.runtime.view(forTabID: tabID)?.window,
      window.alphaValue == 0, !window.isKeyWindow
    else { throw InspectorFailure("Inspector input requires a transparent, non-key window.") }
    try await hoverUntilPreviewed(model, selector: "#save") { model.selection?.tag == "span" }
    try expect(model.mode == .picking, "hover leaves selection unlocked")
    let overlay =
      try await model.evaluate("globalThis.__shaarInspectorV2.overlay()") as? [String: Any]
    try expect(
      overlay?["painted"] as? Bool == true && (overlay?["colors"] as? [String])?.count == 4,
      "hover paints margin, border, padding, and content shading")
    try expect(
      (overlay?["badge"] as? String)?.contains("span#label") == true
        && (overlay?["badge"] as? String)?.contains("×") == true,
      "hover badge names the element and its border box")
    try await proveNamedOverlay(model)
    try expect(
      await pointer(model, selector: "#label", click: true),
      "trusted click locks the hovered element")
    try await wait("click locks the selected button label") {
      model.mode == .locked && model.selection?.identifier == "label"
        && model.selection?.locked == true
    }
    try expect(
      try await model.evaluate("window.clicked||0") as? Int == 0,
      "locking does not activate the page button")
    try await key(model, "ArrowUp")
    try await wait("arrow up selects the parent button") {
      model.selection?.tag == "button" && model.selection?.identifier == "save"
    }
    let button = try require(model.selection, "button details are available")
    try expect(
      button.box.padding == ["10px", "20px", "10px", "20px"]
        && button.box.border == Array(repeating: "2px", count: 4),
      "box model reflects computed padding and border")
    try expect(
      button.typography.size == "16px" && button.typography.weight == "600",
      "typography reflects actual computed size and weight")
    try expect(
      button.fontsAvailable && button.renderedFonts.contains(where: { $0.contains("Arial") }),
      "Chromium reports rendered font rather than a CSS fallback guess")
    try expect(
      button.colors.first(where: { $0.label == "Background" })?.value.formatted(.hex) == "#2563EB",
      "color swatch preserves the computed button fill")
    try expect(
      button.contrastGrade == "AA" && (button.contrast ?? 0) > 5,
      "solid text contrast has measured WCAG AA result")
    try expect(
      button.playwright.contains("getByTestId") && button.jsPath.contains("querySelector"),
      "header exposes Playwright and JavaScript targets")
    try expect(
      try await model.evaluate("document.querySelectorAll(\(json(button.css))).length") as? Int
        == 1, "copied CSS resolves uniquely")
    try await capture(model, stem: "\(phase)-inspector")
    try await styles(model)
    try await key(model, "ArrowRight")
    try await wait("arrow right selects next sibling") { model.selection?.css == "#next" }
    try await key(model, "ArrowLeft")
    try await wait("arrow left selects previous sibling") { model.selection?.css == "#save" }
    try await key(model, "ArrowDown")
    try await wait("arrow down selects first child") { model.selection?.tag == "span" }
    let ancestor = try require(
      model.selection?.ancestors.first(where: { $0.label == "main" }),
      "breadcrumb exposes parent ancestry")
    model.selectAncestor(ancestor.id)
    try await wait("breadcrumb selects its ancestor") { model.selection?.tag == "main" }
    await model.pick()?.value
    try expect(
      await pointer(model, selector: "#transparent", click: true),
      "transparent text can be selected")
    try await wait("transparent text data arrives") { model.selection?.css == "#transparent" }
    try expect(
      model.selection?.foreground.rgba.last == 0.5 && model.selection?.contrastGrade == "Fail",
      "alpha is retained precisely when calculating contrast")
    await model.pick()?.value
    try expect(
      await pointer(model, selector: "#gradient", click: true), "gradient element can be selected")
    try await wait("gradient data arrives") { model.selection?.css == "#gradient" }
    try expect(
      model.selection?.contrast == nil && model.selection?.contrastLimit != nil,
      "complex backgrounds do not receive a fabricated contrast pass")
    await model.pick()?.value
    try expect(
      await pointer(model, selector: "#nested", frames: ["#frame"], click: true),
      "trusted input reaches same-origin iframe element")
    try await wait("iframe selection retains context") { model.selection?.frames.count == 1 }
    try expect(
      model.selection?.playwright.contains("frameLocator") == true
        && model.selection?.jsPath.contains("contentDocument") == true,
      "copied locators retain iframe context")
    try await key(model, "Escape")
    try await wait("Escape removes Inspector and its overlay") { !model.isOpen }
    try expect(
      try await model.evaluate("document.querySelector('[data-shaar-inspector]')===null") as? Bool
        == true, "exit leaves no overlay behind")
  }

  private func publicCaptures() async throws {
    for (name, address) in [
      (
        "mdn",
        "https://developer.mozilla.org/en-US/docs/Web/CSS/CSS_box_model/Introduction_to_the_CSS_box_model"
      ),
      ("wcag", "https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html"),
    ] {
      let url = URL(string: address)!
      store.perform(.open(url))
      try await loaded(host: url.host!)
      let target = try require(engine.siteControlTarget, "public page has an owned target")
      engine.toggleInspector(for: target)
      let model = try require(engine.inspectors[target.tabID], "public Inspector exists")
      try await wait("public Inspector installs") {
        try await model.evaluate("!!globalThis.__shaarInspectorV2") as? Bool == true
      }
      try expect(
        await pointer(model, selector: "h1", click: true),
        "public heading selected with trusted renderer input")
      try await wait("public heading styles arrive") { model.selection?.locked == true }
      try await wait("rendered public page fonts are listed") {
        model.selection?.pageFonts.isEmpty == false
      }
      try await capture(model, stem: "public-\(name)")
      model.tab = .styles
      await model.styles.refresh(force: true)
      try expect(
        !model.styles.rules.isEmpty && !model.styles.computed.isEmpty,
        "public CSS rules and computed values arrive")
      try expect(
        model.styles.rules.contains { $0.source.hasPrefix("https://") },
        "public CSS resolves a real source URL and generated line")
      try await capture(model, stem: "public-\(name)-css")
      model.tab = .accessibility
      await model.details.refresh(force: true)
      try expect(
        model.details.accessibility?.role == "heading",
        "public heading has a Chromium accessibility role")
      try await capture(model, stem: "public-\(name)-a11y")
      await model.pick()?.value
      try expect(
        await pointer(model, selector: "main img", click: true),
        "public image selected with trusted input")
      try await wait("public image details arrive") { model.selection?.tag == "img" }
      model.tab = .assets
      await model.details.refresh(force: true)
      try expect(
        model.details.assets?.images.first?.naturalWidth ?? 0 > 0,
        "public asset has real natural dimensions")
      try await capture(model, stem: "public-\(name)-assets")
      let image: Data? = await withCheckedContinuation { continuation in
        engine.runtime.captureProbeTabID(target.tabID.uuidString) {
          continuation.resume(returning: $0)
        }
      }
      try image?.write(to: root.appending(path: "public-\(name)-page.png"))
      model.setPanelMode(.page)
      let tools = try require(model.pageTools, "public Page tools exist")
      try await wait("public page diagnostics start") {
        await tools.refresh()
        return tools.startedAt != nil
      }
      if name == "mdn" {
        tools.tool = .vitals
        try await wait("public renderer metrics arrive") {
          await tools.refresh()
          return tools.developer.performanceSnapshot?.heapBytes != nil && tools.cpu != nil
        }
        try await capture(model, stem: "public-mdn-vitals")
        tools.tool = .network
        await tools.refresh()
        try expect(!tools.requests.isEmpty, "public page lists observed navigation resources")
        try await capture(model, stem: "public-mdn-network")
      } else {
        tools.tool = .simulations
        await tools.refresh()
        try await capture(model, stem: "public-wcag-simulations")
        tools.tool = .report
        try await capture(model, stem: "public-wcag-report")
        tools.tool = .console
        await tools.refresh()
        try await capture(model, stem: "public-wcag-console")
        tools.tool = .storage
        tools.storageArea = "local"
        try await tools.loadStorage()
        try await capture(model, stem: "public-wcag-storage")
      }
      model.close()
    }
    store.perform(.open(URL(string: "https://react.dev/learn")!))
    try await loaded(host: "react.dev")
    let target = try require(engine.siteControlTarget, "React page has owned target")
    engine.toggleInspector(for: target)
    let model = try require(engine.inspectors[target.tabID], "React Inspector exists")
    try await wait("React Inspector installs") {
      try await model.evaluate("!!globalThis.__shaarInspectorDetails") as? Bool == true
    }
    try expect(await pointer(model, selector: "h1", click: true), "public React heading selected")
    try await wait("public React heading locks") { model.selection?.locked == true }
    model.tab = .component
    await model.details.refresh(force: true)
    try expect(
      model.details.tree?.framework == "React", "public React runtime exposes a real component tree"
    )
    try await capture(model, stem: "public-react-component")
    model.setPanelMode(.page)
    let tools = try require(model.pageTools, "React page tools exist")
    try await wait("public React technology marker arrives") {
      await tools.refresh()
      return tools.signals.contains { $0.name == "React" }
    }
    try await capture(model, stem: "public-react-tech")
    model.close()
  }

  private func componentDetails() async throws {
    var address = URLComponents(url: fixture, resolvingAgainstBaseURL: false)!
    address.host = "inspector.localhost"
    address.path = "/inspector-components"
    address.query = nil
    store.perform(.open(address.url!))
    try await loaded(host: "inspector.localhost")
    let target = try require(engine.siteControlTarget, "component fixture has an owned target")
    engine.toggleInspector(for: target)
    let model = try require(engine.inspectors[target.tabID], "component Inspector exists")
    try await wait("component scripts and real runtimes install") {
      try await model.evaluate(
        "!!globalThis.__shaarInspectorDetails && !!document.querySelector('#react-counter') && !!document.querySelector('#vue-counter')"
      ) as? Bool == true
    }
    _ = try await model.evaluate("mountInspectorSvelte(); true")
    for (selector, framework, name, count) in [
      ("#react-counter", "React", "ReactCounter", 2), ("#vue-counter", "Vue", "VueCounter", 3),
      ("#svelte-counter", "Svelte", "InspectorCounter", 4),
    ] {
      try await selectDetail(model, selector: selector)
      model.tab = .component
      await model.details.refresh(force: true)
      let details = model.details
      try expect(
        details.tree?.framework == framework && details.component?.name == name,
        "real \(framework) component name resolves")
      if framework == "Svelte" {
        try expect(
          model.selection?.component == "InspectorCounter",
          "Svelte header uses exposed component name")
      }
      try expect(
        details.component?.source?.isEmpty == false, "\(framework) dev source metadata is preserved"
      )
      func currentCount() -> Int? {
        guard let component = details.component else { return nil }
        if framework == "React",
          let slots = try? JSONSerialization.jsonObject(with: Data(component.hooks.utf8))
            as? [[String: Any]]
        {
          return slots.first?["value"] as? Int
        }
        guard
          let state = try? JSONSerialization.jsonObject(with: Data(component.state.utf8))
            as? [String: Any]
        else { return nil }
        return framework == "Vue"
          ? (state["data"] as? [String: Any])?["count"] as? Int : state["count"] as? Int
      }
      try expect(currentCount() == count, "\(framework) state reflects actual runtime value")
      try expect(
        await pointer(model, selector: selector, click: true),
        "locked \(framework) control remains usable")
      try await wait("\(framework) live state updates") {
        await details.refresh(force: true)
        return currentCount() == count + 1
      }
      try await capture(model, stem: "\(phase)-inspector-\(framework.lowercased())")
    }
    try expect(
      try await model.evaluate("globalThis.inspectorGetterCalls||0") as? Int == 0,
      "component snapshot does not invoke application getters")
    try await selectDetail(model, selector: "#react-counter")
    model.tab = .accessibility
    await model.details.refresh(force: true)
    try expect(
      model.details.accessibility?.role == "button"
        && model.details.accessibility?.name == "React counter: 3",
      "Chromium supplies actual role and accessible name")
    try expect(
      model.details.accessibility?.tabOrder == 1,
      "document tab-order estimate matches fixture order")
    try await capture(model, stem: "\(phase)-inspector-a11y")
    try await selectDetail(model, selector: "#missing-alt")
    await model.details.refresh(force: true)
    try expect(
      model.details.accessibility?.warnings.contains(where: { $0.contains("no alt") }) == true,
      "missing image alt produces a warning")
    try await selectDetail(model, selector: "#hidden-focus")
    await model.details.refresh(force: true)
    try expect(
      model.details.accessibility?.warnings.contains(where: { $0.contains("hidden from") }) == true,
      "aria-hidden focus target produces a warning")
    try await selectDetail(model, selector: "#asset")
    model.tab = .assets
    await model.details.refresh(force: true)
    let image = try require(model.details.assets?.images.first, "selected image asset exists")
    try expect(
      image.mime == "image/png" && image.naturalWidth == 64 && image.naturalHeight == 48
        && image.renderedWidth == 128 && image.renderedHeight == 96,
      "asset reports true format and natural versus rendered dimensions")
    let frame = try require(image.frameID, "asset resource belongs to a frame")
    let data = try await model.details.resourceData(url: image.url, frameID: frame)
    let bitmap = try require(NSBitmapImageRep(data: data), "download returns actual image bytes")
    try expect(
      bitmap.pixelsWide == 64 && bitmap.pixelsHigh == 48,
      "downloaded asset retains original resolution")
    try await capture(model, stem: "\(phase)-inspector-assets")
    try await selectDetail(model, selector: "#vector")
    await model.details.refresh(force: true)
    try expect(
      model.details.assets?.svg?.contains("Fixture vector") == true
        && model.details.assets?.svgTruncated == false, "SVG copy preserves actual vector markup")
    model.close()
  }

  private func selectDetail(_ model: InspectorModel, selector: String) async throws {
    await model.pick()?.value
    try expect(
      await pointer(model, selector: selector, click: true), "detail fixture element selected")
    try await wait("detail selection locks \(selector)") {
      guard model.mode == .locked, let selection = model.selection, selection.locked else {
        return false
      }
      return try await model.evaluate(
        "(()=>{const api=globalThis.__shaarInspectorV2,el=api.element(),state=api.read().selection;return state?.locked&&state.id===\(selection.id)&&(el?.id===\(self.json(String(selector.dropFirst())))||el?.closest('svg')?.id===\(self.json(String(selector.dropFirst()))));})()"
      ) as? Bool == true
    }
  }

  private func proveNamedOverlay(_ model: InspectorModel) async throws {
    let install = """
      (()=>{
        document.getElementById('overlay-proof')?.remove();
        const plate=document.createElement('div');
        plate.id='overlay-proof';
        plate.style.cssText='position:fixed;left:8px;bottom:8px;width:340px;height:160px;background:#ffffff;z-index:5';
        const named=document.createElement('div');
        named.id='overlay-name';
        named.className='alpha bravo charlie delta echo';
        named.textContent='Named';
        named.style.cssText='position:absolute;left:16px;top:64px;width:200px;height:36px;background:#ffffff';
        plate.append(named);
        document.body.append(plate);
        return true;
      })()
      """
    try expect(
      try await model.evaluate(install) as? Bool == true,
      "overlay fixture adds a named element with five classes")
    try expect(
      await pointer(model, selector: "#overlay-name", click: false),
      "trusted pointer hovers the named overlay fixture")
    try await wait(
      "hover badge shows the id, more than two classes, a hidden count, and the border box"
    ) {
      self.namedBadge(
        try await model.evaluate("globalThis.__shaarInspectorV2.overlay()"), fill: "dark")
    }
    let darken = """
      (()=>{
        const plate=document.getElementById('overlay-proof');
        const named=document.getElementById('overlay-name');
        if(!plate||!named)return false;
        plate.style.background='#111111';
        named.style.background='#111111';
        return true;
      })()
      """
    try expect(
      try await model.evaluate(darken) as? Bool == true, "overlay fixture switches to a dark page")
    try expect(
      await pointer(model, selector: "#save", click: false),
      "pointer leaves the named fixture before the dark sample")
    try await wait("hover returns to the button before sampling the dark background") {
      try await model.evaluate("globalThis.__shaarInspectorV2.element()?.id") as? String == "label"
    }
    try expect(
      await pointer(model, selector: "#overlay-name", click: false),
      "trusted pointer hovers the named fixture on a dark page")
    try await wait("hover badge uses a light fill on a dark page") {
      self.namedBadge(
        try await model.evaluate("globalThis.__shaarInspectorV2.overlay()"), fill: "light")
    }
    try expect(
      await pointer(model, selector: "#overlay-name", click: true),
      "named overlay fixture can be locked")
    try await wait("named element stays locked for capture") {
      model.selection?.identifier == "overlay-name" && model.mode == .locked
    }
    try await capture(model, stem: "\(phase)-inspector-overlay-name")
    try expect(
      try await model.evaluate("document.getElementById('overlay-proof')?.remove(); true") as? Bool
        == true, "overlay fixture is removed")
    await model.pick()?.value
    try expect(
      await pointer(model, selector: "#save", click: false),
      "trusted pointer returns to the authored button")
    try await wait("hover returns to the button label") {
      model.selection?.tag == "span" && model.mode == .picking
    }
  }

  private func namedBadge(_ value: Any?, fill: String) -> Bool {
    guard let overlay = value as? [String: Any], let text = overlay["badge"] as? String,
      overlay["painted"] as? Bool == true, (overlay["colors"] as? [String])?.count == 4,
      overlay["badgeFill"] as? String == fill
    else { return false }
    return text.contains("div#overlay-name.alpha.bravo.charlie.delta +1") && text.contains("×")
  }

  private func proveLayoutOverlays(_ model: InspectorModel) async throws {
    // Notes stays up while the commands run so the Design list is not polling beside them.
    model.tab = .notes
    _ = try await model.evaluate(
      """
      (() => {
        const grid = document.querySelector('#grid');
        grid.style.gridTemplateAreas = '"alpha bravo"';
        grid.children[0].style.gridArea = 'alpha';
        grid.children[1].style.gridArea = 'bravo';
        return true;
      })()
      """)
    _ = try await model.evaluate(
      "globalThis.__shaarInspectorV2.select(document.querySelector('#save'))")
    try await wait("layout list locks a selection") { model.selection?.locked == true }
    try await wait("fixture lists both grids and the flex container") {
      await model.layout.refresh()
      let containers = model.layout.containers
      return containers.contains { $0.key == "#grid" && $0.kind == .grid }
        && containers.contains { $0.key == "#other" && $0.kind == .grid }
        && containers.contains { $0.key == "#flex" && $0.kind == .flex }
    }
    try expect(!model.layout.showAreaNames, "area names stay off until asked")
    await model.layout.toggle("#grid")
    try expect(
      model.layout.isOn("#grid") && !model.layout.isOn("#other") && model.layout.failure == nil,
      "one grid overlay can be on alone")
    await model.layout.setAreaNames(true)
    try expect(
      model.layout.showAreaNames && model.layout.isOn("#grid") && model.layout.failure == nil,
      "area names are sent when asked")
    await model.layout.toggle("#grid")
    await model.layout.toggle("#other")
    try expect(
      model.layout.isOn("#other") && !model.layout.isOn("#grid") && model.layout.failure == nil,
      "the other grid can take the overlay")
    await model.layout.toggle("#flex")
    try expect(
      model.layout.isOn("#flex") && model.layout.failure == nil, "flex overlay is accepted")
    await model.layout.toggle("#flex")
    await model.layout.toggle("#other")
    await model.layout.toggle("#grid")
    try expect(
      model.layout.isOn("#grid") && model.layout.showAreaNames && !model.layout.isOn("#other")
        && !model.layout.isOn("#flex"),
      "the list capture shows one grid with area names")
    model.tab = .design
    try await capture(model, stem: "\(phase)-inspector-flex-grid")
    await model.layout.disableAll()
    try expect(
      !model.layout.isOn("#grid") && !model.layout.showAreaNames,
      "closing the overlays resets area names")
    _ = try await model.evaluate(
      """
      (() => {
        const grid = document.querySelector('#grid');
        grid.style.removeProperty('grid-template-areas');
        grid.children[0].style.removeProperty('grid-area');
        grid.children[1].style.removeProperty('grid-area');
        return true;
      })()
      """)
    await model.pick()?.value
    try await wait("layout probe returns to picking") { model.mode == .picking }
  }

  private func proveAccessibleName(_ model: InspectorModel) async throws {
    model.tab = .accessibility
    try await lockForName(model, selector: "h1")
    try await wait("heading locks for its accessible name") {
      model.selection?.locked == true && model.selection?.tag == "h1"
    }
    await model.details.refresh(force: true)
    let heading = model.details.accessibility
    try expect(
      model.details.failure == nil && heading?.name == "Inspect the details."
        && heading?.nameSource == "From the element's text",
      "heading name comes from its text (name \(heading?.name ?? "none"), source \(heading?.nameSource ?? "none"), \(model.details.failure ?? "ok"))"
    )
    try await lockForName(model, selector: "#labelled")
    try await wait("labelled button locks") {
      model.selection?.locked == true && model.selection?.identifier == "labelled"
    }
    await model.details.refresh(force: true)
    let labelled = model.details.accessibility
    let labelledRatio = model.selection?.contrast
    try expect(
      model.details.failure == nil && labelled?.name == "Apply the form"
        && labelled?.nameSource == "From aria-label"
        && labelled?.nameSource != heading?.nameSource,
      "aria-label button names a different source (name \(labelled?.name ?? "none"), source \(labelled?.nameSource ?? "none"), \(model.details.failure ?? "ok"))"
    )
    try await lockForName(model, selector: "#save")
    try await wait("save button locks for contrast") {
      model.selection?.locked == true && model.selection?.identifier == "save"
    }
    let saveText = model.selection?.contrast.map(InspectorContrastLine.ratioText)
    let labelledText = labelledRatio.map(InspectorContrastLine.ratioText)
    try expect(
      model.selection?.contrastLimit == nil && saveText == labelledText && saveText == "5.17:1"
        && model.selection?.contrastGrade == "AA",
      "solid button contrast matches Design (\(saveText ?? "none"))")
    try await lockForName(model, selector: "#gradient")
    try await wait("gradient locks") {
      model.selection?.locked == true && model.selection?.identifier == "gradient"
    }
    try expect(
      model.selection?.contrast == nil
        && model.selection?.contrastLimit == "Image or gradient behind text",
      "gradient contrast is the Design limitation")
    try await lockForName(model, selector: "#labelled")
    try await wait("labelled button returns for capture") {
      model.selection?.locked == true && model.selection?.identifier == "labelled"
    }
    await model.details.refresh(force: true)
    try expect(
      model.details.accessibility?.nameSource == "From aria-label"
        && model.selection?.contrast != nil
        && model.selection?.contrastLimit == nil,
      "the accessibility capture shows the name source and contrast")
    try await capture(model, stem: "\(phase)-inspector-name")
    model.tab = .design
    await model.pick()?.value
    try await wait("name probe returns to picking") { model.mode == .picking }
  }

  private func lockForName(_ model: InspectorModel, selector: String) async throws {
    _ = try await model.evaluate(
      "globalThis.__shaarInspectorV2.select(document.querySelector(\(json(selector))))")
  }

  private func styles(_ model: InspectorModel) async throws {
    engine.runtime.window(forID: engine.windowID)?.contentView?.layoutSubtreeIfNeeded()
    let pageID = model.target.tabID.uuidString
    let viewport = engine.runtime.view(forTabID: pageID)?.frame.size
    for tab in InspectorModel.Tab.allCases {
      model.tab = tab
      try await Task.sleep(for: .milliseconds(100))
      engine.runtime.window(forID: engine.windowID)?.contentView?.layoutSubtreeIfNeeded()
      let current = engine.runtime.view(forTabID: pageID)?.frame.size
      guard Self.sameViewport(viewport, current)
      else { throw InspectorFailure("Switching Inspector tabs resized the page viewport.") }
    }
    try expect(true, "Inspector tabs preserve the fixed dock and page viewport")
    model.tab = .styles
    let styles = model.styles
    await styles.refresh(force: true)
    try expect(
      styles.failure == nil && styles.selectedID == model.selection?.id,
      "CSS model follows locked element")
    try expect(
      styles.rules.contains {
        $0.selector.contains("button") && $0.source.contains("/inspector#style-")
          && $0.source.contains(":")
      }, "matched CSS resolves real inline source and line")
    let authored = styles.rules.first { $0.selector == "button" && $0.source.contains("#style-") }
    try expect(
      authored?.declarations.contains { $0.name == "font" } == true
        && authored?.declarations.contains { $0.name == "font-style" } == false,
      "matched declarations retain authored shorthand without generated longhands")
    try expect(
      styles.computed.contains { $0.name == "padding-top" && $0.value == "10px" },
      "computed CSS contains final used values")
    try expect(
      styles.css.contains("padding-top: 10px;") && styles.tailwind.contains("[padding-top:10px]"),
      "CSS and Tailwind exports include computed spacing")
    await styles.edit(property: "padding", value: "30px", important: true)
    try expect(
      try await model.evaluate("getComputedStyle(document.querySelector('#save')).padding")
        as? String == "30px", "live override changes actual renderer")
    await styles.undo()
    try expect(
      try await model.evaluate("document.querySelector('#save').getAttribute('style')===null")
        as? Bool == true,
      "undo restores absent style attribute exactly")
    try await wait("undo restores box details") { model.selection?.box.padding.first == "10px" }
    let authorRule = try require(
      styles.rules.first {
        $0.selector == "button" && $0.editable && $0.source.contains("#style-")
      }, "button author rule can be edited")
    await styles.editRule(authorRule, property: "outline-offset", value: "4px", important: false)
    let editedOffset =
      try await model.evaluate("getComputedStyle(document.querySelector('#save')).outlineOffset")
      as? String
    try expect(
      styles.failure == nil && editedOffset == "4px",
      "author rule edits change the renderer")
    await styles.undo()
    let restoredOffset =
      try await model.evaluate("getComputedStyle(document.querySelector('#save')).outlineOffset")
      as? String
    try expect(
      styles.failure == nil && restoredOffset == "0px",
      "undo removes the author rule edit")
    try expect(
      await pointer(model, selector: "#next", click: false, modifiers: 1),
      "trusted Option hover reaches page")
    let measurement =
      try await model.evaluate("globalThis.__shaarInspectorStyles.measurement()")
      as? [String: Double]
    try expect(
      abs((measurement?["horizontal"] ?? -999) - 32) < 0.5,
      "Option guide measures actual sibling gap")
    _ = await pointer(model, selector: "#next", click: false)
    let button = try require(model.selection, "screenshot selection exists")
    let png = try await styles.screenshot()
    guard let dimensions = Self.captureDimensions(png) else {
      throw InspectorFailure("Element screenshot is not a PNG.")
    }
    try expect(
      abs(Double(dimensions.width) - button.box.width * 2) <= 2
        && abs(Double(dimensions.height) - button.box.height * 2) <= 2,
      "element screenshot contains exactly two pixels per CSS pixel")
    try png.write(to: root.appending(path: "\(phase)-inspector-element@2x.png"))
    try await capture(model, stem: "\(phase)-inspector-css")
    for (selector, display) in [("#grid", "grid"), ("#flex", "flex")] {
      await model.pick()?.value
      try expect(
        await pointer(model, selector: selector, click: true), "layout fixture can be selected")
      // The fixture's center can hit a child; choose the container through its ancestor.
      try await wait("layout fixture locks") { model.mode == .locked }
      if model.selection?.css != selector {
        _ = try await model.evaluate(
          "(()=>{const api=globalThis.__shaarInspectorV2;for(let i=0;i<4&&api.element().id!==\(json(String(selector.dropFirst())));i++)api.navigate('up');return true;})()"
        )
      }
      try await wait("layout container details arrive") { model.selection?.css == selector }
      await styles.refresh(force: true)
      try expect(
        styles.computed.contains { $0.name == "display" && $0.value == display },
        "layout properties distinguish \(display)")
      await styles.toggleOverlay()
      try expect(
        styles.overlay && styles.failure == nil, "Chromium accepts real \(display) overlay")
      if display == "grid" {
        // shaar.48 forwards this test command only when its parameter object is
        // empty, so a rejected nodeIds call is checked through resolved tracks.
        var highlighted = false
        if let highlight = try? await model.withSelectedNode({ node in
          try await model.call(
            "Overlay.getGridHighlightObjectsForTest", params: ["nodeIds": [node]])
        }) {
          highlighted = !((highlight["highlights"] as? [String: Any]) ?? [:]).isEmpty
        }
        if highlighted {
          checks.append("Chromium computes grid highlight geometry")
        } else {
          try await expectGridTrackGeometry(model)
        }
      }
      await styles.clearOverlay()
      try expect(!styles.overlay, "layout overlay turns off")
    }
    await model.pick()?.value
    try expect(
      await pointer(model, selector: "#label", click: true), "selection returns to button child")
    try await wait("button child selected again") {
      model.selection?.identifier == "label" && model.selection?.locked == true
    }
    try await key(model, "ArrowUp")
    try await wait("button restored after CSS probe") { model.selection?.css == "#save" }
    model.tab = .design
  }

  /// The fixture grid is `1fr 2fr` with a 12px gap and 8px padding. Used
  /// `grid-template-columns` values include the `px` unit, so they are parsed
  /// with parseFloat. The wider track is the 2fr column, and the tracks, gap,
  /// and padding fill the border box.
  private func expectGridTrackGeometry(_ model: InspectorModel) async throws {
    let geometry = try? await model.evaluate(
      """
      (() => {
        const el = document.querySelector('#grid');
        if (!el) return null;
        const style = getComputedStyle(el);
        const columns = style.gridTemplateColumns.split(/\\s+/).map((part) => Number.parseFloat(part));
        const box = el.getBoundingClientRect();
        return {
          columns,
          gap: Number.parseFloat(style.columnGap),
          padding: Number.parseFloat(style.paddingLeft),
          width: box.width
        };
      })()
      """)
    let object = geometry as? [String: Any]
    let columns = Self.jsonDoubles(object?["columns"])
    let gap = Self.jsonDouble(object?["gap"])
    let padding = Self.jsonDouble(object?["padding"])
    let width = Self.jsonDouble(object?["width"])
    let filled =
      columns.count == 2 && columns.allSatisfy { $0.isFinite && $0 > 0 } && gap != nil
      && padding != nil && width != nil && columns[1] > columns[0] * 1.4
      && abs(gap! - 12) < 0.5 && abs(padding! - 8) < 0.5
      && abs((columns[0] + columns[1] + gap! + padding! * 2) - width!) < 1
    try expect(
      filled,
      "Chromium resolves grid track geometry (columns=\(columns) gap=\(String(describing: gap)) padding=\(String(describing: padding)) width=\(String(describing: width)))"
    )
  }

  private static func jsonDoubles(_ value: Any?) -> [Double] {
    if let numbers = value as? [NSNumber] { return numbers.map(\.doubleValue) }
    if let numbers = value as? [Double] { return numbers }
    if let numbers = value as? [Int] { return numbers.map(Double.init) }
    let items: [Any]
    if let array = value as? [Any] {
      items = array
    } else if let array = value as? NSArray {
      items = array.compactMap { $0 }
    } else {
      return []
    }
    return items.compactMap { item in
      if let number = item as? NSNumber { return number.doubleValue }
      if let number = item as? Double { return number }
      if let number = item as? Int { return Double(number) }
      return nil
    }
  }

  private static func jsonDouble(_ value: Any?) -> Double? {
    if let number = value as? NSNumber { return number.doubleValue }
    if let number = value as? Double { return number }
    if let number = value as? Int { return Double(number) }
    return nil
  }

  static func sameViewport(_ expected: CGSize?, _ actual: CGSize?) -> Bool {
    guard let expected, let actual,
      [expected.width, expected.height, actual.width, actual.height].allSatisfy({
        $0.isFinite && $0 > 0
      })
    else { return false }
    return abs(expected.width - actual.width) < 0.5 && abs(expected.height - actual.height) < 0.5
  }

  private func loaded(host: String) async throws {
    try await wait("page loads at \(host)") {
      guard let target = self.engine.siteControlTarget, target.url.host == host,
        self.engine.pages[target.tabID]?.loading == false
      else { return false }
      return self.engine.runtime.view(forTabID: target.tabID.uuidString)?.superview != nil
    }
  }
  /// Hovers `selector` until the picker previews the expected element. An offscreen renderer can
  /// drop a single synthetic move while its first animation frame is pending, so the hover is
  /// sent again each second, as a real pointer keeps moving, instead of waiting on one event.
  private func hoverUntilPreviewed(
    _ model: InspectorModel, selector: String, _ previewed: () -> Bool
  ) async throws {
    for attempt in 0..<Int(15 * ProbeTimeout.scale) {
      guard await pointer(model, selector: selector, click: false) else {
        throw InspectorFailure("trusted pointer hovers the authored element")
      }
      if attempt == 0 { checks.append("trusted pointer hovers the authored element") }
      for _ in 0..<10 {
        if previewed() {
          checks.append("hover previews the deepest element")
          return
        }
        try await Task.sleep(for: .milliseconds(100))
      }
    }
    throw InspectorFailure("Timed out: hover previews the deepest element")
  }

  private func pointer(
    _ model: InspectorModel, selector: String, frames: [String] = [], click: Bool,
    modifiers: Int = 0
  ) async -> Bool {
    await withCheckedContinuation { continuation in
      engine.runtime.inspectorProbePointer(
        inTabID: model.target.tabID.uuidString, selector: selector, frames: frames, click: click,
        modifiers: modifiers
      ) { continuation.resume(returning: $0) }
    }
  }
  private func key(_ model: InspectorModel, _ key: String) async throws {
    let arrow = key.hasPrefix("Arrow")
    if arrow { _ = try await model.evaluate("window.__shaarProbeArrow = null") }
    let accepted: Bool = await withCheckedContinuation { continuation in
      engine.runtime.inspectorProbeKey(inTabID: model.target.tabID.uuidString, key: key) {
        continuation.resume(returning: $0)
      }
    }
    try expect(accepted, "native \(key) event is posted to the inspected view")
    if arrow {
      try await wait("trusted \(key) reaches the inspected page") {
        try await model.evaluate("window.__shaarProbeArrow") as? String == key
      }
    }
  }
  private func capture(_ model: InspectorModel, stem: String) async throws {
    for (name, scheme) in [("light", ColorScheme.light), ("dark", .dark)] {
      let panel = InspectorPanel(model: model).frame(width: 320, height: 960).environment(
        \.colorScheme, scheme)
      let host = NSHostingView(rootView: panel)
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 320, height: 960), styleMask: .borderless,
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
      window.contentView = host
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(150))
      guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
        throw InspectorFailure("Inspector capture could not render.")
      }
      host.cacheDisplay(in: host.bounds, to: bitmap)
      guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw InspectorFailure("Inspector capture could not encode.")
      }
      try png.write(to: root.appending(path: "\(stem)-\(name).png"))
      window.contentView = nil
      window.close()
    }
    let state = try await model.evaluate("globalThis.__shaarInspectorV2.read()")
    let metadata: [String: Any] = [
      "url": model.target.url.absoluteString, "state": state ?? NSNull(),
      "tab": model.tab.rawValue,
      "panelMode": model.panelMode.rawValue,
      "pageTool": model.pageTools?.tool.rawValue as Any? ?? NSNull(),
      "pageDiagnostics": model.pageTools.map { tools in
        [
          "technologies": tools.signals.map {
            ["name": $0.name, "version": $0.version as Any? ?? NSNull(), "source": $0.source]
          },
          "requests": tools.requests.map {
            [
              "url": $0.url, "method": $0.method, "status": $0.status,
              "duration": $0.duration as Any? ?? NSNull(), "bytes": $0.bytes as Any? ?? NSNull(),
            ]
          },
          "vitals": tools.developer.performanceSnapshot.map {
            [
              "lcp": $0.lcp as Any? ?? NSNull(), "inp": $0.inp as Any? ?? NSNull(),
              "cls": $0.cls as Any? ?? NSNull(), "fps": $0.fps as Any? ?? NSNull(),
              "heapBytes": $0.heapBytes as Any? ?? NSNull(),
            ]
          } as Any? ?? NSNull(),
        ] as [String: Any]
      } as Any? ?? NSNull(),
      "matchedRules": model.styles.rules.map { rule in
        [
          "selector": rule.selector, "source": rule.source,
          "declarations": rule.declarations.map { ["name": $0.name, "value": $0.value] },
        ] as [String: Any]
      },
      "computedStyles": model.styles.computed.map { ["name": $0.name, "value": $0.value] },
      "componentTree": try jsonValue(model.details.tree),
      "componentData": try jsonValue(model.details.component),
      "accessibility": model.details.accessibility.map { value in
        [
          "role": value.role, "name": value.name, "ignored": value.ignored as Any? ?? NSNull(),
          "tabOrder": value.tabOrder as Any? ?? NSNull(), "warnings": value.warnings,
          "aria": value.aria.map { ["name": $0.name, "value": $0.value] },
          "properties": value.properties.map { ["name": $0.name, "value": $0.value] },
        ] as [String: Any]
      } as Any? ?? NSNull(),
      "assets": Self.assetReceipt(model.details.assets),
      "renderedFonts": model.selection?.renderedFonts ?? [],
      "pageFonts": model.selection?.pageFonts ?? [],
    ]
    try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys])
      .write(to: root.appending(path: "\(stem).json"))
    checks.append("Inspector renders offscreen in light and dark on \(model.target.host)")
  }
  private func jsonValue<T: Encodable>(_ value: T?) throws -> Any {
    guard let value else { return NSNull() }
    return try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
  }
  private func wait(_ message: String, _ condition: () async throws -> Bool) async throws {
    for _ in 0..<Int(150 * ProbeTimeout.scale) {
      if try await condition() {
        checks.append(message)
        return
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw InspectorFailure("Timed out: \(message)")
  }
  private func expect(_ condition: Bool, _ message: String) throws {
    guard condition else { throw InspectorFailure(message) }
    checks.append(message)
  }
  private func require<T>(_ value: T?, _ message: String) throws -> T {
    guard let value else { throw InspectorFailure(message) }
    return value
  }
  private func json(_ value: String) -> String {
    String(data: try! JSONEncoder().encode(value), encoding: .utf8)!
  }
  private func report(_ error: Error?) throws {
    try Self.reportData(checks: checks, error: error).write(
      to: root.appending(path: "\(phase)-inspector-report.json"))
  }

  static func assetReceipt(_ assets: InspectorAssetsData?) -> Any {
    assets.map { value in
      [
        "images": value.images.map { image in
          [
            "url": image.url, "mime": image.mime as Any? ?? NSNull(),
            "renderedWidth": image.renderedWidth, "renderedHeight": image.renderedHeight,
            "naturalWidth": image.naturalWidth, "naturalHeight": image.naturalHeight,
            "transferSize": image.transferSize as Any? ?? NSNull(),
          ] as [String: Any]
        }, "fontFiles": value.fonts.map { ["url": $0.url, "mime": $0.mime] },
        "svgTruncated": value.svgTruncated,
      ] as [String: Any]
    } as Any? ?? NSNull()
  }

  static func captureDimensions(_ png: Data) -> CGSize? {
    guard png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
      let bitmap = NSBitmapImageRep(data: png), bitmap.pixelsWide > 0, bitmap.pixelsHigh > 0
    else { return nil }
    return CGSize(width: bitmap.pixelsWide, height: bitmap.pixelsHigh)
  }

  static func reportData(checks: [String], error: Error?) throws -> Data {
    try JSONSerialization.data(
      withJSONObject: [
        "passed": error == nil, "checks": checks,
        "error": error?.localizedDescription as Any? ?? NSNull(),
        "scope":
          "Offscreen native Inspector and trusted renderer input on owned loopback fixtures; public-page captures require explicit opt-in.",
      ], options: [.prettyPrinted, .sortedKeys]
    )
  }
}
