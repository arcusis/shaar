// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import JavaScriptCore
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite @MainActor struct EventScrubberTests {
  typealias Event = EventScrubberModel.Event
  typealias Sample = EventScrubberModel.Sample

  private func sample(_ now: Double, _ events: [Event] = [], warnings: [String] = []) -> Sample {
    Sample(
      early: true, now: now, events: events, warnings: warnings,
      width: 1024, height: 768, dpr: 2, x: 4, y: 8)
  }

  @Test func rollingBoundaryLateArrivalWrapAndIdleEviction() {
    let model = EventScrubberModel()
    model.receive(sample(60, [Event(.submit, at: 0), Event(.click, at: 0.75)]))
    #expect(model.events.count == 2)
    model.receive(
      sample(
        60.5,
        [
          Event(.networkEnd, at: 60), Event(.networkStart, at: 0.5),
          Event(.console, at: 0.49), Event(.exception, at: 61), Event(.keydown, at: .nan),
        ]))
    #expect(model.events.map(\.time) == [0.5, 0.75, 60])
    model.receive(sample(61, [Event(.console, at: 61)]))
    #expect(model.events.map(\.time) == [60, 61])
    model.receive(sample(122))
    #expect(model.events.isEmpty)
    model.receive(sample(123, Array(repeating: Event(.click, at: 123), count: 600)))
    #expect(model.events.count == 128)
    #expect(model.markdown.contains("28 additional events omitted"))
    model.receive(sample(.infinity))
    #expect(model.now == 123)
    model.receive(sample(1))
    #expect(model.events.isEmpty)
  }

  @Test func adjustableStepsAreOneSecondAndSelectionTracksOnlyAtLiveEdge() {
    let model = EventScrubberModel()
    model.receive(sample(100))
    #expect(model.cursor == 100 && model.window == 95...100)
    model.step(forward: false)
    #expect(model.cursor == 99)
    model.receive(sample(102))
    #expect(model.cursor == 99)
    model.step(forward: true)
    #expect(model.cursor == 100)
    model.seek(-1)
    model.step(forward: false)
    #expect(model.cursor == 42 && model.window == 42...47)
    model.receive(sample(103))
    #expect(model.cursor == 43)
    model.seek(.nan)
    #expect(model.cursor == 43)
    model.seek(103)
    model.step(forward: true)
    model.receive(sample(105))
    #expect(model.cursor == 105)
  }

  @Test func frameBudgetAndExpiration() throws {
    let model = EventScrubberModel()
    let image = try #require(
      CGContext(
        data: nil, width: 64, height: 48,
        bitsPerComponent: 8, bytesPerRow: 256, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
    for index in 1...30 {
      model.receive(sample(Double(index)))
      model.appendFrame(image)
    }
    #expect(model.frames.count == 24 && model.frames.first?.time == 7)
    #expect(model.frames.reduce(0) { $0 + $1.bytes } <= 400 * 1024)
    model.receive(sample(90))
    #expect(model.frames.count == 1)
    model.receive(sample(91))
    #expect(model.frames.isEmpty)
    #expect(sample(1).clip?["scale"] == 0.03125)
  }

  @Test func sliceIncludesBoundariesAndDiscardsUntrustedFields() throws {
    let data = Data(
      #"""
      [{"kind":"keydown","time":48,"value":0,"request":0,"key":"sensitive"},
       {"kind":"console","time":50,"value":0,"request":0,"message":"Authorization: Bearer private"},
       {"kind":"networkError","time":52.5,"value":503,"request":5,"url":"https://u:p@host/?token=x"}]
      """#.utf8)
    let rows = try JSONDecoder().decode([Event].self, from: data)
    let model = EventScrubberModel()
    model.receive(
      sample(
        60,
        rows + [
          Event(.submit, at: 47.49), Event(.click, at: 52.51),
          Event(.longTask, at: 47.5, value: 95), Event(.cls, at: 52, value: 0.125),
        ]))
    model.seek(50)
    #expect(model.window == 47.5...52.5)
    let output = model.markdown
    #expect(output.contains("-2.500s longTask 95 ms"))
    #expect(output.contains("+2.500s networkError #5 HTTP 503"))
    #expect(output.contains("cls 0.125"))
    for excluded in ["submit", "click", "sensitive", "Authorization", "private", "host", "token"] {
      #expect(!output.contains(excluded))
    }
    model.tenSeconds = true
    #expect(model.window == 45...55)
    #expect(model.markdown.contains("submit") && model.markdown.contains("click"))
  }

  @Test func removesOnlyOwnHookEvenWhenCancelledDuringRegistration() async {
    let model = EventScrubberModel()
    var methods = [String]()
    var source = ""
    let task = Task { @MainActor in
      await model.withHook { method, params in
        methods.append(method)
        if let script = params["source"] as? String {
          source = script
          withUnsafeCurrentTask { $0?.cancel() }
          return ["identifier": "this-registration"]
        }
        if method.hasPrefix("Page.") {
          #expect(params["identifier"] as? String == "this-registration")
        } else {
          let key = (params["expression"] as? String)?.components(separatedBy: "?.").first
          #expect(key.map { source.contains($0) } == true)
        }
        return [:]
      } run: { _ in
        Issue.record("Cancelled session began recording")
      }
    }
    await task.value
    #expect(
      methods == [
        "Page.addScriptToEvaluateOnNewDocument",
        "Page.removeScriptToEvaluateOnNewDocument", "Runtime.evaluate",
      ])
    await model.withHook { _, _ in
      [:]
    } run: { _ in
      Issue.record("Missing identifier")
    }
    #expect(model.unavailable)
  }

  @Test func lateAttachDoesNotClaimServerDOMOrInstallTwice() async throws {
    let model = EventScrubberModel()
    let context = try #require(JSContext())
    context.evaluateScript(Self.page)
    let owner = UUID()
    var calls = 0
    try await model.poll(owner: owner) { expression in
      calls += 1
      return context.evaluateScript(expression)?.toObject()
    } screenshot: { _ in
      nil
    }
    #expect(calls == 2)
    #expect(!model.hydration.preDocument)
    #expect(model.hydration.mismatches.isEmpty)
    #expect(context.evaluateScript("typeof parse")?.toString() == "undefined")
    #expect(model.frames.isEmpty)
    let other = UUID()
    context.evaluateScript(HydrationCaptureScript.dispose(other))
    #expect(context.evaluateScript(HydrationCaptureScript.key(owner))?.isObject == true)
    context.evaluateScript(HydrationCaptureScript.dispose(owner))
    do {
      try await model.poll(owner: owner) { _ in
        false
      } screenshot: { _ in
        nil
      }
      Issue.record("Invalid diagnostics reply accepted")
    } catch {
      #expect(error is InspectorFailure)
    }
  }

  @Test func closedPaneAndUnavailableTarget() async throws {
    let target = SiteControlTarget(
      tabID: UUID(), profileID: UUID(),
      url: try #require(URL(string: "https://example.com/")))
    let developer = DeveloperPageModel(target: target, engine: nil)
    let inspector = InspectorModel(target: target, engine: nil)
    let view = EventScrubberView(inspector: inspector, developer: developer)
    let image = try await InspectorPanelTests.render(view, scheme: .light)
    #expect(!image.isEmpty)
    let model = EventScrubberModel()
    await model.record(developer)
    #expect(model.unavailable)
    let timeline = EventTimeline(model: model, copy: { _ in })
    let empty = try await InspectorPanelTests.render(timeline, scheme: .dark)
    #expect(!empty.isEmpty)
    model.reset()
    #expect(!model.unavailable)
  }

  @Test func hebrewLabelsAndEventTitles() {
    for key in ["Server HTML", "Client HTML"] + EventScrubberModel.Kind.allCases.map(\.title) {
      let english = BrowserLocalization.string(key, table: "InspectorDetails", language: .english)
      let hebrew = BrowserLocalization.string(key, table: "InspectorDetails", language: .hebrew)
      #expect(english == key && hebrew != key)
      if key.hasSuffix("HTML") { #expect(hebrew.hasPrefix("\u{200F}HTML")) }
    }
  }

  @Test func pollAndRenderWithoutVisibleWindows() async throws {
    let model = EventScrubberModel()
    let owner = UUID()
    let fixture = try #require(JSContext())
    fixture.evaluateScript(Self.page)
    let install = HydrationCaptureScript.install(owner, preDocument: true)
    #expect(!install.contains("innerHTML"))
    #expect(fixture.evaluateScript(install)?.toBool() == true)
    #expect(fixture.evaluateScript(install)?.toBool() == true)
    fixture.evaluateScript(
      """
      tick=600;
      parse([{addedNodes:[body,leaf]}]);
      leaf.textContent = "Client";
      leaf.attributes.class = "blue";
      listeners.click(); listeners.keydown(); listeners.submit();
      metrics.longtask({getEntries:()=>[{startTime:130,duration:90}]});
      metrics.event({getEntries:()=>[{startTime:140,duration:220,interactionId:1}]});
      metrics['layout-shift']({getEntries:()=>[{startTime:150,value:0.3}]});
      metrics.resource({getEntries:()=>[{startTime:160,responseEnd:200,responseStatus:200}]});
      """)
    #expect(fixture.exception == nil)
    var captures = 0
    for _ in 0..<2 {
      try await model.poll(owner: owner) { source in
        fixture.evaluateScript(source)?.toObject()
      } screenshot: { clip in
        captures += 1
        #expect(clip["scale"] == 0.03125)
        return
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
      }
    }
    #expect(captures == 1 && model.frames.count == 1)
    #expect(model.events.count == 12)
    #expect(Set(model.events.map(\.kind)) == Set(EventScrubberModel.Kind.allCases))
    #expect(model.hydration.signals == [.react418])
    #expect(model.hydration.mismatches.map(\.field) == ["class", "text"])
    #expect(model.hydration.mismatches.last?.server == "<p>Server</p>")
    #expect(model.hydration.mismatches.last?.client == "<p>Client</p>")
    #expect(!model.markdown.contains("sensitive"))
    #expect(!model.hydration.prompt.contains("Server</p>"))
    fixture.evaluateScript(HydrationCaptureScript.dispose(owner))
    #expect(fixture.evaluateScript("aborted && disconnected === 5")?.toBool() == true)
    #expect(fixture.evaluateScript(HydrationCaptureScript.key(owner))?.isUndefined == true)
    for direction in [LayoutDirection.leftToRight, .rightToLeft] {
      let panel = EventTimeline(model: model, copy: { _ in })
        .environment(\.layoutDirection, direction)
      let png = try await InspectorPanelTests.render(
        panel, scheme: direction == .leftToRight ? .light : .dark)
      #expect(!png.isEmpty)
    }
  }

  private static let page = #"""
    var window=globalThis,top=window,location={protocol:'https:'},innerWidth=1024,innerHeight=768,
      scrollX=0,scrollY=0,devicePixelRatio=2,tick=100,performance={now:()=>tick,timeOrigin:1000};
    var listeners={},metrics={},parse,aborted=false,disconnected=0;
    function addEventListener(name,callback){listeners[name]=callback;}
    class AbortController {abort(){aborted=true;}}
    class MutationObserver {
      constructor(callback){parse=callback;}
      observe(){}
      disconnect(){disconnected++;}
    }
    globalThis.PerformanceObserver = class {
      static supportedEntryTypes=['resource','event','longtask','layout-shift'];
      constructor(callback){this.callback=callback;}
      observe({type}){metrics[type]=this.callback;}
      disconnect(){disconnected++;}
    }
    var body={localName:'body',nodeType:1,closest:()=>null,contains:()=>true,childElementCount:1,
      getAttribute:()=>null};
    var leaf={localName:'p',nodeType:1,closest:()=>null,parentElement:body,attributes:{class:'red'},
      textContent:'Server',childElementCount:0,getAttribute(key){return this.attributes[key]??null;}};
    body.children=[leaf];
    var document={body,readyState:'loading',addEventListener};
    var snapshot={console:[{time:1570,level:'error',message:'Minified React error #418'},
      {time:1580,level:'log',message:'sensitive'}],
      network:[{start:510,end:560,status:503}]};
    var __shaarBugReportV1={snapshot:()=>snapshot};
    """#
}

@Suite struct SSRHydrationTests {
  @Test func frameworkWarningsAndFalsePositives() {
    typealias Signal = SSRHydrationDiffModel.Signal
    let fixtures: [(String, Signal)] = [
      ("Minified React error #418; visit https://react.dev/errors/418", .react418),
      ("https://reactjs.org/docs/error-decoder.html?invariant=423", .react423),
      ("Minified React error #425", .react425),
      ("React #418", .react418),
      ("Warning: Text content did not match. Server: A Client: B", .react),
      ("Next.js hydration failed because the server rendered HTML didn't match", .next),
      ("[Vue warn]: Hydration node mismatch", .vue),
      ("Hydration completed but contains mismatches.", .vue),
      ("https://svelte.dev/e/hydration_mismatch", .svelte),
      ("[astro-island] Error hydrating component", .astro),
      ("Hydration failed", .generic),
    ]
    for (message, signal) in fixtures {
      #expect(Signal.parse(message) == signal)
    }
    for message in [
      "React issue #418", "error #423", "React error #4250", "hydration complete",
      "server returned 418", "unrelated Vue warning",
    ] {
      #expect(Signal.parse(message) == nil)
    }
  }

  @Test func multipleDivergencesInsertionsAndDeletionRespectGraphemes() {
    typealias Mismatch = SSRHydrationDiffModel.Mismatch
    for (server, client, removed, added) in [
      ("<b>א 👩‍💻</b>", "<b>ב 👨‍💻</b>", "א👩‍💻", "ב👨‍💻"),
      ("<div id=\"a\">", "<div id=\"ab\">", "", "b"),
      ("<span>", "", "<span>", ""),
      ("<p>equal</p>", "<p>equal</p>", "", ""),
    ] {
      let diff = Mismatch(path: [1], field: "text", server: server, client: client).diff
      #expect(diff.server.map(\.text).joined() == server)
      #expect(diff.client.map(\.text).joined() == client)
      #expect(diff.server.filter(\.changed).map(\.text).joined() == removed)
      #expect(diff.client.filter(\.changed).map(\.text).joined() == added)
    }
  }

  @Test func requiresWarningAndEarlySnapshotAndExportsOnlyKnownCoordinates() {
    var model = SSRHydrationDiffModel()
    let row = SSRHydrationDiffModel.Mismatch(
      path: [1, 2], field: "class",
      server: "sensitive", client: "private")
    model.compare([row])
    model.observe("Minified React error #425")
    model.observe("Minified React error #425")
    model.compare([row])
    #expect(model.mismatches.isEmpty)
    model.preDocument = true
    model.compare([row, row, .init(path: [], field: "untrusted", server: "X", client: "Y")])
    #expect(model.mismatches.count == 1 && model.signals.count == 1)
    #expect(model.prompt.contains("1.2:class") && model.prompt.contains("React #425"))
    #expect(!model.prompt.contains("sensitive") && !model.prompt.contains("private"))
  }
}
