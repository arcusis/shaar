// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Foundation
import InspectorScripts
import JavaScriptCore
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite @MainActor struct InspectorCSSDiffTests {
  /// Run the shipping renderer with a small declaration block and two lockable nodes.
  private func renderer() throws -> JSContext {
    let js = try #require(JSContext())
    js.evaluateScript(
      #"""
      const window=globalThis, CSS={supports:()=>true};
      window.frames=[];
      function addEventListener() {}
      function removeEventListener() {}
      function declaration() {
        return {
          cssText:'',
          getPropertyValue(key){return this.items()[key]?.replace(/ !important$/,'')||'';},
          getPropertyPriority(key){return this.items()[key]?.endsWith(' !important')?'important':'';},
          items(){return Object.fromEntries(this.cssText.split(';').filter(Boolean).map(x=>x.split(':')));},
          setProperty(key,value,priority){
            const obj=this.items();
            if(value)obj[key]=value+(priority?' !important':'');else delete obj[key];
            this.cssText=Object.entries(obj).map(pair=>pair.join(':')).join(';');
          },
          removeProperty(key){this.setProperty(key,'');}
        };
      }
      const sheet={cssRules:[]}, rule={selectorText:'.card',parentStyleSheet:sheet,style:declaration()};
      sheet.cssRules.push(rule);rule.style.cssText='padding:8px';
      window.document={defaultView:window,styleSheets:[sheet],createElement:()=>({style:declaration()}),
        createElementNS:()=>({style:{},remove(){},replaceChildren(){}})};
      const nodes=[1,2].map(id=>({id,isConnected:true,ownerDocument:document,style:declaration(),
        getAttribute(){return this.style.cssText||null;},
        setAttribute(key,value){this.style.cssText=value;}, removeAttribute(){this.style.cssText='';}}));
      let node=nodes[0],locked=true;
      node.style.cssText='padding:4px;color:red';
      globalThis.__shaarInspectorV2={element:()=>node,read:()=>({selection:{id:node.id,locked}}),
        onStop(){},addOverlay(){}};
      """#)
    #expect(js.evaluateScript(InspectorStyleScript.install)?.toBool() == true)
    js.evaluateScript("const api=globalThis.__shaarInspectorStyles;")
    #expect(js.exception == nil)
    return js
  }

  @Test func coalescesByTargetAndTracksPriorityToggleAndUndo() throws {
    let js = try renderer()
    js.evaluateScript(
      """
      api.edit(1,'padding','8px','');
      api.edit(1,'padding','12px','important');
      api.setEnabled(1,'element.style','','color',false);
      api.edit(1,'gap','16px','');
      api.editRule(1,'.card','padding:8px','padding','20px','');
      """)
    let rows = try #require(js.evaluateScript("api.diff()")?.toArray() as? [[String: String]])
    #expect(rows.compactMap { $0["kind"] } == ["changed", "removed", "added", "changed"])
    let diff = try InspectorCSSDiff.decode(rows)
    #expect(diff.changes.map(\.kind) == [.changed, .removed, .added, .changed])
    #expect(
      diff.css == """
        @@ element.style @@
        - padding: 4px;
        + padding: 12px !important;
        - color: red;
        + gap: 16px;
        @@ .card @@
        - padding: 8px;
        + padding: 20px;
        """)
    #expect(diff.tailwind.contains("- p-1\n+ !p-3"))
    #expect(diff.tailwind.contains("@@ .card @@\n- p-2\n+ p-5"))
    #expect(
      js.evaluateScript("api.undo().ok && rule.style.cssText==='padding:8px'")?.toBool() == true)
    js.evaluateScript(
      "api.edit(1,'gap','','');api.setEnabled(1,'element.style','','color',true);api.edit(1,'padding','4px','')"
    )
    #expect(js.evaluateScript("api.diff().length")?.toInt32() == 0)
    #expect(js.exception == nil)
  }

  @Test func revertsPastFiftyEditsAndIsolatesSelections() throws {
    let js = try renderer()
    js.evaluateScript("for(let i=1;i<=65;i++)api.edit(1,'padding',i+'px','')")
    #expect(js.evaluateScript("api.undoDepth()")?.toInt32() == 50)
    #expect(js.evaluateScript("api.diff()[0].before")?.toString() == "4px")
    #expect(js.evaluateScript("node=nodes[1];api.diff().length")?.toInt32() == 0)
    #expect(js.evaluateScript("api.edit(2,'gap','4px','');!!api.revert(1).error")?.toBool() == true)
    #expect(js.evaluateScript("locked=false;api.diff().length")?.toInt32() == 0)
    #expect(js.evaluateScript("locked=true;node=nodes[0];api.revert(1).ok")?.toBool() == true)
    #expect(js.evaluateScript("node.style.cssText")?.toString() == "padding:4px;color:red")
    #expect(js.evaluateScript("api.undoDepth()+api.diff().length")?.toInt32() == 0)
    #expect(js.evaluateScript("node=nodes[1];api.diff()[0].after")?.toString() == "4px")
    #expect(
      js.evaluateScript("api.revert().ok && node.getAttribute('style')===null")?.toBool() == true)
  }

  @Test func conflictingRulePreventsPartialRevert() throws {
    let js = try renderer()
    js.evaluateScript(
      """
      api.setEnabled(1,'element.style','','color',false);
      api.editRule(1,'.card','padding:8px','margin','20px','','padding');
      rule.style.cssText='margin:99px';
      """)
    #expect(
      js.evaluateScript("api.revert().error")?.toString().contains("Page styles changed") == true)
    #expect(js.evaluateScript("node.style.cssText")?.toString() == "padding:4px")
    #expect(js.evaluateScript("rule.style.cssText")?.toString() == "margin:99px")
    #expect(js.evaluateScript("rule.style.cssText='margin:20px';api.revert().ok")?.toBool() == true)
    #expect(js.evaluateScript("api.mutedRows().length")?.toInt32() == 0)
    #expect(js.evaluateScript("rule.style.cssText")?.toString() == "padding:8px")
    #expect(js.evaluateScript("node.style.cssText")?.toString() == "padding:4px;color:red")
  }

  @Test func rejectsUnboundedAndMalformedSnapshots() {
    #expect(throws: InspectorFailure.self) { try InspectorCSSDiff.decode(nil) }
    #expect(throws: InspectorFailure.self) {
      try InspectorCSSDiff.decode([["after": String(repeating: "a", count: 1_048_576)]])
    }
    #expect(throws: DecodingError.self) { try InspectorCSSDiff.decode([["property": "color"]]) }
  }
}

@Suite struct InspectorTailwindTests {
  @Test func defaultsAndFallbacks() {
    for (property, value, expected) in [
      ("padding", "1rem", "p-4"), ("padding-left", "1px", "pl-px"),
      ("padding-bottom", "6px", "pb-1.5"),
      ("margin-right", "-8px", "-mr-2"), ("margin", "auto", "m-auto"), ("gap", "0", "gap-0"),
      ("row-gap", "12px", "gap-y-3"), ("column-gap", "13px", "gap-x-[13px]"),
      ("padding", "4px 8px", "p-[4px_8px]"), ("color", "#FFF", "text-white"),
      ("background-color", "rgb(59, 130, 246)", "bg-blue-500"),
      ("color", "var(--ink)", "text-[color:var(--ink)]"),
      ("border-color", "#abcd12", "border-[#abcd12]"), ("font-size", "16px", "text-base"),
      ("font-size", "17px", "text-[length:17px]"), ("font-weight", "600", "font-semibold"),
      ("line-height", "24px", "leading-6"), ("line-height", "1.5", "leading-normal"),
      ("display", "flex", "flex"), ("display", "grid", "grid"),
      ("flex-direction", "column", "flex-col"),
      ("align-items", "center", "items-center"),
      ("justify-content", "space-between", "justify-between"),
      ("grid-template-columns", "repeat(3, minmax(0, 1fr))", "grid-cols-3"),
      ("grid-template-rows", "1fr auto", "grid-rows-[1fr_auto]"),
      ("border-radius", "8px", "rounded-lg"),
      ("border-radius", "15px", "rounded-[15px]"), ("opacity", "0.5", "opacity-50"),
      ("opacity", "75%", "opacity-75"), ("opacity", "0.333", "opacity-[0.333]"),
      ("z-index", "-10", "-z-10"), ("z-index", "42", "z-[42]"),
      ("--My_var", "var(--my_color) solid", "[--My_var:var(--my\\_color)_solid]"),
      ("box-shadow", "0 1px #aaa !important", "![box-shadow:0_1px_#aaa]"),
    ] {
      #expect(InspectorTailwindMapper.utility(property: property, value: value) == expected)
    }
  }
}

@Suite struct InspectorAgentBundleTests {
  typealias Bundle = InspectorAgentBundle

  private func request(_ status: Int, url: String) -> InspectorPageToolsModel.RequestRow {
    .init(
      id: status, url: url, method: "GET", status: status, duration: nil, bytes: nil, kind: "fetch")
  }

  @Test func fullBundleScrubsEachSourceBeforeEncoding() {
    var context = InspectorAIFormatterTests.context()
    context.source = "/Users/developer/src/SaveButton.tsx:12"
    context.accessibleName = "Save api_key=namePrivate"
    context.html.children.append(.init(text: "password=bodyPrivate"))
    context.selector = "[token='selectorPrivate']"
    let diagnostics = Bundle.Diagnostics(
      console: [
        .init(level: "warn", message: "notAnError", time: 1),
        .init(level: "error", message: "Unauthorized Authorization: Bearer authPrivate", time: 2),
        .init(level: "error", message: "Cookie: session=cookiePrivate", time: 3),
        .init(level: "unhandledrejection", message: "Rejected token=tokenPrivate", time: 4),
      ],
      requests: [
        request(200, url: "https://example.org/notAnError"),
        request(
          502, url: "https://userPrivate:passPrivate@example.org/api?queryPrivate#partPrivate"),
      ])
    let changes = InspectorCSSDiff([
      .init(selector: ".save", property: "padding", before: "4px", after: "8px"),
      .init(selector: ".save", property: "--access-token", before: "", after: "cssPrivate"),
      .init(
        selector: ".save", property: "background-image", before: "url(/test?relativePrivate)",
        after: ""),
    ])
    var simulation = DeveloperSimulation(
      device: .phone, network: .offline, cpu: .four,
      location: .london, timezone: .tokyo, language: .hebrew, reducedMotion: true)
    simulation.darkMode = true
    let output = Bundle.markdown(
      context, locator: "Bearer locatorPrivate", diff: changes,
      diagnostics: diagnostics, simulation: simulation)
    for field in [
      "## Element", "Selector:", "Role: button", "React: SaveButton", "/src/SaveButton.tsx:12",
      "HTML:", "## CSS diff", "- padding: 4px;", "+ p-2", "## Tailwind diff", "## Simulation",
      "phone", "offline", "4×", "dark: true", "reduced motion: true", "london", "tokyo",
      "hebrew", "## Console errors", "Rejected", "## Failed requests",
      "GET https://example.org/api", "502",
    ] {
      #expect(output.contains(field), "Missing `\(field)`")
    }
    #expect(!output.contains("Private"))
    #expect(!output.contains("/Users/developer/"))
    #expect(!output.contains("notAnError"))
    #expect(diagnostics.console.first?.hasPrefix("Rejected") == true)
    #expect(diagnostics.network.count == 1)
  }

  @Test func reservesSpaceForEachSectionAndClosesFences() {
    let long = String(repeating: "שלום🌍e\u{301}`````", count: 350)
    var context = InspectorAIFormatterTests.context()
    context.components = Array(repeating: "React: " + String(repeating: "A", count: 100), count: 12)
    context.accessibleName = long
    context.html = .init(tag: "div", children: Array(repeating: .init(text: long), count: 10))
    let diff = InspectorCSSDiff([
      .init(selector: ".x", property: "content", before: long, after: long + "x")
    ])
    let diagnostics = Bundle.Diagnostics(
      console: (0...15).map { .init(level: "error", message: "\($0) " + long, time: Double($0)) },
      requests: (400...415).map {
        request($0, url: "https://example.org/" + String(repeating: "a", count: 1200))
      })
    #expect(diagnostics.console.count == 10)
    #expect(diagnostics.network.count == 10)
    let output = Bundle.markdown(
      context, locator: long, diff: diff, diagnostics: diagnostics, simulation: .init())
    #expect(output.utf8.count <= 16 * 1024)
    #expect(output.contains("…"))
    #expect(!output.contains("\u{FFFD}"))
    #expect(output.contains("## Failed requests"))
    let fences = output.split(separator: "\n").filter { $0.hasPrefix("```") }
    #expect(fences == ["```diff", "```", "```diff", "```", "```", "```", "```", "```"])
    #expect(output.hasSuffix("```"))
    #expect(Bundle.bounded("a🌍b", bytes: 5) == "a…")
    for part in [Bundle.Part.css, .tailwind, .styles, .element] {
      let result = Bundle.markdown(
        context, locator: long, diff: diff, diagnostics: diagnostics,
        simulation: .init(), part: part)
      #expect(result.utf8.count <= 16 * 1024)
      #expect(!result.contains("## Simulation"))
      #expect(result.contains("## Element") == (part == .element))
      #expect(result.contains("## CSS diff") == (part == .styles))
    }
  }

  @Test func distinguishesUnavailableAndEmptyAndRejectsProtectedContext() {
    var context = InspectorAIFormatterTests.context()
    func output(_ diagnostics: Bundle.Diagnostics?) -> String {
      Bundle.markdown(
        context, locator: "", diff: .init(), diagnostics: diagnostics, simulation: nil)
    }
    #expect(output(nil).contains("Diagnostics unavailable"))
    #expect(output(nil).contains("No changes"))
    #expect(output(.init(console: [], requests: [])).contains("None recorded"))
    #expect(Bundle.describe(.init()) == "None")
    context.protected = true
    #expect(output(nil).isEmpty)
    #expect(InspectorAgentPayload.markdown(context, locator: "").isEmpty)
  }
}

@MainActor private final class BundleRuntime: ARCChromiumRuntime {
  private let page = NSView()
  var context: [String: Any] = [:]
  var cancelOnDiff: (() -> Void)?
  var requestedScreenshot = false

  override func view(forPrivateTabID tabID: String, windowID: String, contextID: String) -> NSView?
  {
    page
  }

  override func endInspector(forTabID tabID: String) {}

  override func privateInspectorCall(
    _ method: String, params: [AnyHashable: Any], tabID: String, windowID: String,
    contextID: String,
    completion: @escaping @MainActor @Sendable ([String: Any]?, (any Error)?) -> Void
  ) {
    let expression = params["expression"] as? String ?? ""
    let sanitize = "globalThis.__shaarInspectorCopy.sanitize("
    let value: Any
    if expression.hasPrefix("globalThis.__shaarInspectorCopy.context(") {
      value = context
    } else if expression.hasPrefix("globalThis.__shaarInspectorSource.resolve") {
      value =
        [
          "source": "/src/Panel.tsx:33", "component": "Panel", "chain": ["Panel"],
          "kind": "attribute",
        ] as [String: Any]
    } else if expression.hasPrefix(sanitize) {
      let data = Data(expression.dropFirst(sanitize.count).dropLast().utf8)
      value = (try? JSONSerialization.jsonObject(with: data)) ?? NSNull()
    } else if expression.contains("__shaarInspectorStyles.diff()") {
      cancelOnDiff?()
      value = [["selector": ".card", "property": "gap", "before": "8px", "after": "16px"]]
    } else {
      if method == "Page.captureScreenshot" { requestedScreenshot = true }
      value = true
    }
    completion(["result": ["value": value]], nil)
  }
}

extension InspectorAgentBundleTests {
  @Test @MainActor func textOnlyClipboardUsesLiveSelectionAndHonorsCancellation() async throws {
    let tabID = UUID()
    let store = BrowserStore(
      privateSession: try .privateWindow(sourceProfileID: UUID(), firstTabID: tabID))
    let runtime = BundleRuntime()
    runtime.context = try #require(
      JSONSerialization.jsonObject(
        with: JSONEncoder().encode(InspectorAIFormatterTests.context())) as? [String: Any])
    let session = PrivatePageSession(
      runtime: runtime, contextID: "bundle", windowID: "fixture",
      firstTabID: tabID, store: store)
    session.tabChanged(
      tabID, url: "https://example.test", title: "Fixture", loading: false,
      back: false, forward: false)
    let inspector = InspectorModel(
      target: try #require(session.inspectorTarget), privateSession: session)
    inspector.open()
    inspector.endPoll()
    defer {
      inspector.close()
      withExtendedLifetime(session) {}
    }
    try inspector.receive(InspectorPanelTests.fixtureSelection())
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    await inspector.sourceActions.copyForAgent(to: board)
    #expect(inspector.sourceActions.failure == nil)
    let text = try #require(board.string(forType: .string))
    #expect(text.contains("Panel.tsx:33"))
    #expect(text.contains("+ gap-4"))
    #expect(text.contains("Diagnostics unavailable"))
    #expect(board.string(forType: .init("net.daringfireball.markdown")) == text)
    #expect(board.data(forType: .png) == nil)
    #expect(!runtime.requestedScreenshot)
    await inspector.sourceActions.copyForAgent(.css, to: board)
    let css = board.string(forType: .string)
    #expect(css == "@@ .card @@\n- gap: 8px;\n+ gap: 16px;")
    runtime.cancelOnDiff = { [weak inspector] in inspector?.sourceActions.cancel() }
    await inspector.sourceActions.copyForAgent(.full, to: board)
    #expect(board.string(forType: .string) == css)
    #expect(!inspector.sourceActions.busy)
  }

  @Test @MainActor func diffStripAndMenuRenderOffscreenInBothDirections() async throws {
    let inspector = InspectorModel(
      target: .init(tabID: UUID(), profileID: UUID(), url: URL(string: "https://example.org")!),
      engine: nil)
    inspector.open()
    inspector.endPoll()
    defer { inspector.close() }
    try inspector.receive(InspectorPanelTests.fixtureSelection())
    inspector.tab = .styles
    let diff = InspectorCSSDiff([
      .init(selector: ".card", property: "gap", before: "4px", after: "8px")
    ])
    try inspector.styles.receive(
      rules: [], computed: [], selectionID: 8,
      generation: inspector.documentGeneration, diff: diff, undoDepth: 1)
    for direction in [LayoutDirection.leftToRight, .rightToLeft] {
      inspector.presentation.copyMenuOpen = true
      let panel = InspectorPanel(model: inspector).environment(\.layoutDirection, direction)
      let data = try await InspectorPanelTests.render(panel, scheme: .light)
      #expect(data.count > 4096)
    }
    inspector.styles.reset()
    #expect(inspector.styles.diff.changes.isEmpty)
    #expect(inspector.styles.undoDepth == 0)
  }
}
