// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Foundation
import JavaScriptCore
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite @MainActor struct InspectorStorageCockpitTests {
  typealias Model = InspectorStorageCockpitModel

  /// JavaScriptCore drains the promise queue after evaluation. Schedule IDB events
  /// as microtasks so the tests exercise the actual expression, including commit and abort.
  @MainActor private final class Fixture {
    let context: JSContext
    let inspector: InspectorModel
    let tools: InspectorPageToolsModel
    let model: Model
    static let scope = "https://example.com/app/"

    init(_ page: Model.Page = .databases) throws {
      let context = try #require(JSContext())
      self.context = context
      context.evaluateScript(Self.script)
      try #require(context.exception == nil)
      let target = SiteControlTarget(
        tabID: UUID(), profileID: UUID(), url: URL(string: Self.scope)!)
      inspector = InspectorModel(target: target, engine: nil)
      inspector.open()
      let developer = DeveloperPageModel(target: target, engine: nil)
      tools = InspectorPageToolsModel(inspector: inspector, developer: developer)
      tools.tool = .storage
      tools.start()
      model = Model(
        tools: tools, page: page,
        evaluate: { expression in
          context.evaluateScript("reply = null; calls++; (" + expression + ").then(v => reply = v)")
          try #require(context.exception == nil)
          return context.objectForKeyedSubscript("reply")?.toString()
        },
        reload: { context.evaluateScript("reloads++") })
    }

    func close() {
      tools.stop()
      inspector.close()
    }

    func check(_ expression: String) -> Bool {
      context.evaluateScript(expression)?.toBool() == true
    }

    static let script = #"""
      var location = {origin:'https://example.com'}, performance = {timeOrigin:42};
      var reply, calls=0, closed=0, reloads=0, updates=0, skips=0, removed=[];
      var later = fn => Promise.resolve().then(fn);
      var value = {n:42n, data:new Uint8Array(4), map:new Map(), date:new Date(0)};
      value.self = value;
      value.long = 'x'.repeat(100000);
      var count=51, dbNames=['db'], blocked=false, abort=false;
      var database = {
        objectStoreNames:['store'], close(){closed++},
        transaction(name,mode) {
          const tx = {objectStore(){
            return {
              clear(){later(() => {
                if (abort || mode !== 'readwrite') tx.onabort();
                else { count=0; tx.oncomplete(); }
              })},
              openCursor(){
                let index=0;
                const req = {};
                const next = () => later(() => {
                  req.result = index >= count ? null : {
                    key:index, value, advance(n){ index+=n; next(); },
                    continue(){ index++; next(); }
                  };
                  req.onsuccess();
                  if (!req.result || index===50 && req.result.key===50) tx.oncomplete();
                });
                next();
                return req;
              }
            };
          }};
          return tx;
        }
      };
      var indexedDB = {
        async databases(){return dbNames.map(name=>({name}))},
        open(name){
          const req = {result:database,transaction:{abort(){req.onerror()}}};
          later(() => dbNames.includes(name) ? req.onsuccess() : req.onupgradeneeded());
          return req;
        },
        deleteDatabase(name){
          const req = {};
          later(() => {
            if (blocked) return req.onblocked();
            removed.push(name);
            dbNames=dbNames.filter(n => n!==name);
            req.onsuccess();
          });
          return req;
        }
      };
      var registration = {
        scope:'https://example.com/app/',
        installing:{scriptURL:'install.js'}, active:{scriptURL:'active.js'},
        waiting:{scriptURL:'wait.js',postMessage(message){if(message.type==='SKIP_WAITING') skips++}},
        async update(){updates++},
        async unregister(){removed.push('sw'); registrations=[]; return true}
      };
      var registrations = [registration];
      var navigator = {serviceWorker:{async getRegistrations(){return registrations}}};
      var keys = [{method:'GET',url:'https://example.com/index.html'}], buckets=['assets'];
      var cache = {
        async keys(){return keys},
        async match(){return {status:200,statusText:'OK',headers:[['content-type','text/html']]}},
        async delete(request){ keys=keys.filter(k=>k!==request);return true }
      };
      var caches = {
        async keys(){return buckets},
        async has(name){return buckets.includes(name)},
        async open(){return cache},
        async delete(name){removed.push(name);buckets=buckets.filter(k=>k!==name);return true}
      };
      var localStorage = {clear(){removed.push('local')}};
      var sessionStorage = {clear(){removed.push('session')}};
      """#
  }

  @Test func cursorPagesAreBoundedAndConfirmationWaitsForCommit() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let model = fixture.model
    await model.load(.databases)
    #expect(model.snapshot?.names == ["db"])
    await model.load(.stores("db"))
    #expect(model.page.parent == .databases)
    #expect(model.snapshot?.names == ["store"])
    await model.load(.records("db", "store", 0))
    let first = try #require(model.snapshot)
    #expect(first.more && first.rows.count == 50)
    #expect(first.rows.first?.key == "0")
    #expect(first.rows.last?.key == "49")
    #expect(first.rows.allSatisfy { $0.preview.utf16.count <= 2048 })
    let preview = try #require(first.rows.first?.preview)
    #expect(preview.contains("42n") && preview.contains("Uint8Array(4)") && preview.contains("…"))
    #expect(model.page.shifted(forward: false) == nil)
    let second = try #require(model.page.shifted(forward: true))
    await model.load(second)
    #expect(model.snapshot?.more == false)
    #expect(model.snapshot?.rows.map(\.key) == ["50"])
    #expect(second.shifted(forward: false) == .records("db", "store", 0))
    #expect(fixture.check("closed===3"))
    model.request(.clearStore)
    #expect(model.pending == .clearStore)
    model.cancel()
    await model.confirm()
    #expect(fixture.check("count===51"))
    model.request(.clearStore)
    await model.confirm()
    #expect(model.snapshot?.rows.isEmpty == true)
    #expect(model.page == .records("db", "store", 0))
    await model.load(try #require(model.page.parent))
    model.request(.deleteDatabase)
    await model.confirm()
    #expect(model.page == .databases)
    #expect(model.snapshot?.names.isEmpty == true)
    #expect(fixture.check("removed.join() === 'db'"))
  }

  @Test func workerControlsUseTheExactScopeAndReportMessageDelivery() async throws {
    let fixture = try Fixture(.services)
    defer { fixture.close() }
    let model = fixture.model
    await model.load(.services)
    let worker = try #require(model.snapshot?.workers.first)
    #expect(worker.scope == Fixture.scope)
    #expect(worker.active == "active.js" && worker.waiting == "wait.js")
    #expect(worker.installing == "install.js")
    await model.performWorkerAction(.update(worker.scope))
    await model.performWorkerAction(.skipWaiting(worker.scope))
    #expect(
      model.message
        == InspectorToolsL10n.string("Request sent. The worker must handle SKIP_WAITING."))
    await model.bypass()
    #expect(fixture.check("updates===1 && skips===1 && reloads===1 && !removed.length"))
    await model.performWorkerAction(.unregister(worker.scope + "other"))
    #expect(model.snapshot == nil && model.message == Model.Failure.changed.errorDescription)
    #expect(fixture.check("!removed.length"))
    await model.load(.services)
    await model.performWorkerAction(.unregister(worker.scope))
    #expect(model.snapshot?.workers.isEmpty == true)
    #expect(fixture.check("removed.join()==='sw'"))
    fixture.context.evaluateScript("navigator = {}; caches = undefined")
    await model.load(.services)
    #expect(model.snapshot?.workersUnavailable == true && model.snapshot?.cachesUnavailable == true)
  }

  @Test func cacheUsesOriginalRequestAndProtectsAmbiguousURLs() async throws {
    let fixture = try Fixture(.services)
    defer { fixture.close() }
    let model = fixture.model
    await model.load(.services)
    #expect(model.snapshot?.names == ["assets"])
    await model.load(.entries("assets", 0))
    let row = try #require(model.snapshot?.rows.first)
    #expect(row.deletable == true)
    #expect(row.preview == "GET · 200 OK\ncontent-type: text/html")
    #expect(model.page.shifted(forward: true) == .entries("assets", 50))
    model.request(.deleteEntry(row.key))
    fixture.context.evaluateScript("keys.push({...keys[0]})")
    await model.confirm()
    #expect(model.message == Model.Failure.changed.errorDescription)
    #expect(fixture.check("keys.length===2"))
    await model.load(model.page)
    #expect(model.snapshot?.rows.first?.deletable == false)
    fixture.context.evaluateScript("keys.pop()")
    await model.load(model.page)
    model.request(.deleteEntry(row.key))
    await model.confirm()
    #expect(model.snapshot?.rows.isEmpty == true)
    model.request(.deleteCache)
    await model.confirm()
    #expect(model.page == .services && model.snapshot?.names.isEmpty == true)
    #expect(fixture.check("removed.join()==='assets'"))
  }

  @Test func clearOriginRequiresConfirmationAndAttemptsAllCategories() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let model = fixture.model
    await model.load(.databases)
    model.request(.clearOrigin)
    model.cancel()
    await model.confirm()
    await model.performWorkerAction(.clearOrigin)
    #expect(fixture.check("removed.length===0"))
    fixture.context.evaluateScript("dbNames.push('second');buckets.push('extra')")
    model.request(.clearOrigin)
    await model.confirm()
    #expect(model.message == nil && model.page == .databases)
    #expect(fixture.check("removed.sort().join()==='assets,db,extra,local,second,session,sw'"))
    fixture.context.evaluateScript("removed=[]; localStorage=null; buckets=['other']")
    model.request(.clearOrigin)
    await model.confirm()
    #expect(model.message == Model.Failure.partial.errorDescription)
    #expect(fixture.check("removed.sort().join()==='other,session'"))
  }

  @Test func failuresSurfaceWithoutFalseSuccess() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let model = fixture.model
    await model.load(.stores("db"))
    fixture.context.evaluateScript("blocked=true")
    model.request(.deleteDatabase)
    await model.confirm()
    #expect(model.message == Model.Failure.blocked.errorDescription && !model.busy)
    await model.load(.records("db", "store", 0))
    fixture.context.evaluateScript("abort=true")
    model.request(.clearStore)
    await model.confirm()
    #expect(model.message == Model.Failure.failed.errorDescription)
    #expect(fixture.check("closed===3 && count===51"))
    await model.load(.stores("gone"))
    #expect(model.message != nil && model.snapshot == nil)
    #expect(fixture.check("dbNames.join()==='db'"))
  }

  @Test func originDocumentAndLifecycleFenceDestructiveCommands() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let model = fixture.model
    await model.load(.databases)
    model.request(.clearOrigin)
    fixture.context.evaluateScript("location.origin='https://elsewhere.test'")
    await model.confirm()
    #expect(model.message == Model.Failure.changed.errorDescription)
    fixture.context.evaluateScript("location.origin='https://example.com'")
    await model.load(.databases)
    model.request(.clearOrigin)
    fixture.context.evaluateScript("performance.timeOrigin++")
    await model.confirm()
    #expect(fixture.check("removed.length===0"))
    await model.load(.databases)
    model.request(.clearOrigin)
    fixture.inspector.documentChanged(url: fixture.inspector.target.url, committed: true)
    await model.confirm()
    #expect(fixture.check("calls===5 && !removed.length"))
    let stale = Model(tools: fixture.tools, page: .databases) { _ in
      fixture.tools.stop()
      fixture.tools.start()
      return #"{"document":1,"names":[],"workers":[],"rows":[],"more":false}"#
    }
    await stale.load(.databases)
    #expect(stale.snapshot == nil && !stale.busy && stale.message == nil)
  }

  @Test func namesAreDataAndTruncationIsVisible() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let attack = "x\");removed.push('bad');//\nשלום\\"
    fixture.context.setObject(attack, forKeyedSubscript: "attack" as NSString)
    fixture.context.evaluateScript(
      "dbNames=[attack,'','x'.repeat(4097),...Array(200).fill('test')]")
    await fixture.model.load(.databases)
    #expect(fixture.model.snapshot?.limited == true)
    #expect(fixture.model.snapshot?.names.count == 199)
    #expect(fixture.model.snapshot?.names.first == attack)
    await fixture.model.load(.stores(attack))
    #expect(fixture.check("removed.length===0 && closed===1"))
    #expect(fixture.model.snapshot?.names == ["store"])
  }

  @Test func untrustedResponsesAreBoundedOnBothSidesOfTheBridge() throws {
    func rejected(_ json: String) {
      #expect(throws: Model.Failure.limit) { try Model.Snapshot.decode(json) }
    }
    rejected(String(repeating: "x", count: 1_048_577))
    for (field, values) in [
      ("rows", Array(repeating: #"{"key":"a","preview":"b"}"#, count: 51)),
      ("rows", ["{\"key\":\"a\",\"preview\":\"\(String(repeating: "x", count: 2049))\"}"]),
      ("names", Array(repeating: "\"\"", count: 201)),
      ("workers", ["{\"scope\":\"\(String(repeating: "x", count: 8193))\"}"]),
    ] {
      let dict = ["rows", "names", "workers"].map { key in
        "\"\(key)\":[\(field == key ? values.joined(separator: ",") : "")]"
      }.joined(separator: ",")
      rejected("{\"document\":1,\"more\":false,\(dict)}")
    }
    #expect(Model.Failure.limit.errorDescription != nil)
    #expect(Model.Page.services.shifted(forward: true) == nil)
    #expect(Model.Page.services.parent == nil)
    #expect(Model.Page.entries("", 0).parent == .services)
    #expect(Model.Action.clearStore.operation(on: .services) == nil)
  }

  @Test func narrowOffscreenPanelsRenderBothDirectionsWithoutAWindow() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let model = fixture.model
    let previous = NSApplication.shared.keyWindow
    func layout(_ content: some View, _ direction: LayoutDirection) {
      let host = NSHostingView(
        rootView: content.environment(\.layoutDirection, direction).frame(width: 320, height: 680))
      host.frame = NSRect(x: 0, y: 0, width: 320, height: 680)
      host.layoutSubtreeIfNeeded()
      #expect(host.fittingSize.width == 320)
      #expect(host.window == nil)
    }
    for direction in [LayoutDirection.leftToRight, .rightToLeft] {
      layout(InspectorStorageView(model: fixture.tools), direction)
      for page in [
        Model.Page.databases, .stores("db"), .records("db", "store", 0), .services,
        .entries("assets", 0),
      ] {
        await model.load(page)
        try #require(model.snapshot != nil)
        layout(InspectorStorageContent(model: model), direction)
        if case .entries = page {
          model.request(.deleteEntry("https://example.com/index.html"))
        } else if case .records = page {
          model.request(.clearStore)
        } else {
          model.request(.clearOrigin)
        }
        layout(InspectorStorageContent(model: model), direction)
        model.cancel()
      }
    }
    #expect(NSApplication.shared.keyWindow === previous)
  }

  @Test func localizedControlsHaveHebrewDirectionAndEnglishParity() {
    for key in [
      "IndexedDB", "Cache & SW", "CacheStorage", "Bypass for Network", "Update", "Skip Waiting",
      "Unregister", "Clear Store", "Delete Database", "Delete Cache", "Clear Origin Storage",
    ] {
      #expect(BrowserLocalization.string(key, table: "InspectorTools", language: .english) == key)
      let he = BrowserLocalization.string(key, table: "InspectorTools", language: .hebrew)
      #expect(!he.isEmpty && he != key)
      if ["IndexedDB", "CacheStorage"].contains(key) { #expect(he.hasPrefix("\u{200F}")) }
    }
  }
}
