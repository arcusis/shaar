// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import InspectorScripts
import JavaScriptCore
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite @MainActor struct InspectorPanelTests {
  @Test func inspectorTitleIsAHeading() {
    #expect(InspectorPanel.titleAccessibilityTraits.contains(.isHeader))
  }

  @Test func elementCaptureBackendFailuresUseHebrewRecoveryCopy() {
    let backendError = NSError(
      domain: "DevTools", code: 1,
      userInfo: [NSLocalizedDescriptionKey: "The engine refused the request."])
    #expect(
      InspectorModel.captureFailureMessage(for: backendError, language: .hebrew)
        == "הדף לא הצליח להשלים את הבקשה מכלי הבדיקה.")

    let known = InspectorFailure("Element data could not be displayed.")
    #expect(
      InspectorModel.captureFailureMessage(for: known)
        == InspectorL10n.display(known.localizedDescription))
  }

  @Test func inspectorCopyControlsRevealForVoiceOverFocus() {
    #expect(
      InspectorCopyButtonVisibility.isVisible(
        hovered: false, keyboardFocused: false, accessibilityFocused: true))
    #expect(
      InspectorCopyButtonVisibility.isVisible(
        hovered: true, keyboardFocused: false, accessibilityFocused: false))
    #expect(
      InspectorCopyButtonVisibility.isVisible(
        hovered: false, keyboardFocused: true, accessibilityFocused: false))
    #expect(
      !InspectorCopyButtonVisibility.isVisible(
        hovered: false, keyboardFocused: false, accessibilityFocused: false))
  }

  init() { _ = NSApplication.shared }

  @Test func collapsedInspectorSectionsUseDirectionAwareForwardChevron() {
    #expect(InspectorSection<EmptyView>.disclosureSymbol(isCollapsed: true) == "chevron.forward")
    #expect(
      InspectorSection<EmptyView>.disclosureSymbol(isCollapsed: false) == "chevron.down")
  }

  private var target: SiteControlTarget {
    .init(tabID: UUID(), profileID: UUID(), url: URL(string: "https://example.com/inspect")!)
  }

  @Test func inspectorPollBacksOffAfterUnchangedLockedReadsThenResets() {
    var cadence = InspectorPollCadence()
    cadence.selectionLocked = true
    for _ in 0..<3 { cadence.note(.unchanged) }
    #expect(cadence.delay == InspectorPollCadence.fastInterval)
    cadence.note(.unchanged)
    #expect(cadence.unchangedReads == 4)
    #expect(cadence.delay == InspectorPollCadence.idleInterval)
    cadence.note(.changed)
    #expect(cadence.unchangedReads == 0)
    #expect(cadence.delay == InspectorPollCadence.fastInterval)
    for _ in 0..<4 { cadence.note(.unchanged) }
    #expect(cadence.delay == InspectorPollCadence.idleInterval)
    cadence.wake()
    #expect(cadence.delay == InspectorPollCadence.fastInterval)
  }

  @Test func inspectorPollStaysFastWhilePicking() {
    var cadence = InspectorPollCadence()
    cadence.picking = true
    for _ in 0..<20 { cadence.note(.unchanged) }
    #expect(cadence.delay == .milliseconds(150))
    for _ in 0..<4 { cadence.note(.unavailable) }
    #expect(cadence.unavailableReads == 4)
    #expect(cadence.delay == .milliseconds(150))
    cadence.note(.changed)
    cadence.picking = false
    cadence.selectionLocked = true
    #expect(cadence.delay == .milliseconds(150))
  }

  @Test func inspectorPollBacksOffWhenReadsMissThePage() {
    var cadence = InspectorPollCadence()
    cadence.picking = true
    for _ in 0..<4 { cadence.note(.unavailable) }
    #expect(cadence.delay == .milliseconds(150))
    cadence.picking = false
    #expect(cadence.delay == .seconds(1))
    cadence.note(.unchanged)
    #expect(cadence.unavailableReads == 0)
    #expect(cadence.delay == .milliseconds(150))
  }

  @Test func inspectorPollBacksOffInThePagePanel() {
    var cadence = InspectorPollCadence()
    cadence.pagePanel = true
    for _ in 0..<3 { cadence.note(.unchanged) }
    #expect(cadence.delay == .milliseconds(150))
    cadence.note(.unchanged)
    #expect(cadence.delay == .seconds(1))
  }

  @Test func inspectorModelWakesThePollWhenTheUserMoves() throws {
    let model = InspectorModel(target: target, engine: nil)
    model.open()
    defer { model.close() }
    func idle() {
      model.pollCadence.picking = false
      model.pollCadence.selectionLocked = true
      model.pollCadence.pagePanel = false
      model.pollCadence.wake()
      for _ in 0..<4 { model.pollCadence.note(.unchanged) }
      #expect(model.pollCadence.delay == .seconds(1))
    }
    idle()
    model.pick()
    #expect(model.pollCadence.delay == .milliseconds(150))
    idle()
    model.setPanelMode(.page)
    #expect(model.pollCadence.delay == .milliseconds(150))
    idle()
    model.documentChanged(url: URL(string: "https://example.com/next")!, committed: true)
    #expect(model.pollCadence.delay == .milliseconds(150))
    try model.receive(Self.fixtureSelection())
    idle()
    model.selectAncestor(1)
    #expect(model.pollCadence.delay == .milliseconds(150))
  }

  @Test func inspectorRefreshTreatsAMissingPageAsUnavailable() async {
    let model = InspectorModel(target: target, engine: nil)
    model.open()
    defer { model.close() }
    #expect(await model.refresh() == .unavailable)
  }

  @Test func shippingPickerScriptParsesAsJavaScript() throws {
    let context = try #require(JSContext())
    let parse = try #require(
      context.evaluateScript("source => { new Function(source); return true; }"))
    #expect(parse.call(withArguments: [InspectorPageScript.install])?.toBool() == true)
    #expect(context.exception == nil)
  }

  @Test func highlightOverlayViewBoxUsesOverlayDrawingBox() throws {
    let context = try #require(JSContext())
    let harness = #"""
      (source, overlayWidth, overlayHeight, docClientWidth, docClientHeight, targetRect) => {
        const attrs = new WeakMap();
        const makeNode = (tag, rect) => {
          const children = [];
          const node = {
            localName: tag,
            namespaceURI: 'http://www.w3.org/2000/svg',
            dataset: {},
            style: {},
            classList: [],
            offsetWidth: 120,
            clientWidth: rect?.width ?? 0,
            clientHeight: rect?.height ?? 0,
            isConnected: true,
            parentElement: null,
            children,
            get childElementCount() { return children.length; },
            append(...items) { children.push(...items); },
            replaceChildren(...items) { children.length = 0; children.push(...items); },
            remove() {},
            setAttribute(k, v) {
              let map = attrs.get(node);
              if (!map) { map = new Map(); attrs.set(node, map); }
              map.set(k, String(v));
            },
            getAttribute(k) { return attrs.get(node)?.get(k) ?? null; },
            attachShadow() { return makeNode('shadow'); },
            addEventListener() {},
            removeEventListener() {},
            getContext() {
              return { clearRect() {}, fillRect() {}, getImageData() { return { data: [255, 255, 255, 255] }; } };
            },
            getBoundingClientRect() { return rect ?? { left: 10, top: 20, width: 120, height: 40 }; },
          };
          return node;
        };
        const svgs = [];
        let badge = null;
        const docEl = makeNode('html');
        docEl.clientWidth = docClientWidth;
        docEl.clientHeight = docClientHeight;
        const doc = {
          documentElement: docEl,
          createElement(tag) {
            const node = makeNode(tag);
            if (tag === 'div') badge = node;
            return node;
          },
          createElementNS(_ns, tag) {
            const node = makeNode(tag, tag === 'svg' ? { left: 0, top: 0, width: overlayWidth, height: overlayHeight } : null);
            if (tag === 'svg') svgs.push(node);
            return node;
          },
          elementFromPoint() { return docEl; },
        };
        const computed = {
          borderTopWidth: '0px', borderRightWidth: '0px', borderBottomWidth: '0px', borderLeftWidth: '0px',
          paddingTop: '0px', paddingRight: '0px', paddingBottom: '0px', paddingLeft: '0px',
          marginTop: '0px', marginRight: '0px', marginBottom: '0px', marginLeft: '0px',
          backgroundColor: 'rgb(255, 255, 255)', colorScheme: 'light',
        };
        const win = {
          document: doc,
          frames: [],
          innerWidth: 1100,
          innerHeight: 850,
          addEventListener() {},
          removeEventListener() {},
          getComputedStyle() { return computed; },
        };
        doc.defaultView = win;
        docEl.ownerDocument = doc;
        globalThis.window = win;
        globalThis.document = doc;
        globalThis.innerWidth = win.innerWidth;
        globalThis.innerHeight = win.innerHeight;
        globalThis.getComputedStyle = win.getComputedStyle;
        globalThis.CSS = { escape: (s) => String(s) };
        globalThis.ResizeObserver = class { observe() {} disconnect() {} };
        eval(source);
        const target = makeNode('div', targetRect ?? { left: 10, top: 20, width: 120, height: 40 });
        target.ownerDocument = doc;
        globalThis.__shaarInspectorV2.select(target);
        const result = {
          svg: svgs[0]?.getAttribute('viewBox') ?? '',
          emphasis: svgs[1]?.getAttribute('viewBox') ?? '',
          badgeTop: badge?.style?.top ?? '',
        };
        globalThis.__shaarInspectorV2.stop();
        return result;
      }
      """#
    let run = try #require(context.evaluateScript(harness))

    // Standards mode with visible 15px scrollbars
    let withScrollbar = try #require(
      run.call(withArguments: [InspectorPageScript.install, 1085, 835, 1085, 835])?.toDictionary())
    #expect(context.exception == nil)
    #expect(withScrollbar["svg"] as? String == "0 0 1085 835")
    #expect(withScrollbar["emphasis"] as? String == "0 0 1085 835")

    // Quirks mode (no doctype) on a tall 5000px page: documentElement.clientHeight is full page
    // height, while the fixed SVG overlay is sized to the visible drawing area (1085 x 835).
    let quirksLongPage = try #require(
      run.call(withArguments: [
        InspectorPageScript.install, 1085, 835, 1085, 5000,
        ["left": 10, "top": 10, "width": 120, "height": 900],
      ])?.toDictionary())
    #expect(context.exception == nil)
    #expect(quirksLongPage["svg"] as? String == "0 0 1085 835")
    #expect(quirksLongPage["emphasis"] as? String == "0 0 1085 835")
    #expect(quirksLongPage["badgeTop"] as? String == "807px")

    // Fallback to innerWidth/innerHeight when overlay has not laid out yet (0 x 0)
    let zeroOverlay = try #require(
      run.call(withArguments: [InspectorPageScript.install, 0, 0, 0, 0])?.toDictionary())
    #expect(context.exception == nil)
    #expect(zeroOverlay["svg"] as? String == "0 0 1100 850")
    #expect(zeroOverlay["emphasis"] as? String == "0 0 1100 850")
  }

  @Test func selectionValidationAndNavigationRetireNativeState() async throws {
    let model = InspectorModel(target: target, engine: nil)
    #expect(!model.isOpen)
    #expect(throws: InspectorFailure.self) { try model.receive(Self.fixtureSelection()) }
    model.open()
    model.open()
    try model.receive(Self.fixtureSelection())
    #expect(model.mode == .locked && model.selection?.dimensions == "180 × 48")
    #expect(model.selection?.contrastGrade == "AAA")
    model.pick()
    model.navigate("invalid")
    model.selectAncestor(-1)
    model.documentChanged(url: URL(string: "https://example.com/next")!, committed: true)
    #expect(model.target.url.path == "/next")
    #expect(model.mode == .picking && model.selection == nil)
    try model.receive(Self.fixtureSelection(locked: false))
    #expect(model.mode == .picking)
    await model.refresh()
    model.close()
    model.close()
    #expect(model.mode == .closed && model.selection == nil)
    await #expect(throws: InspectorFailure.self) { _ = try await model.evaluate("true") }
  }

  @Test func panelRendersRealSelectionAcrossColorFormatsAndContrastLimits() async throws {
    let model = InspectorModel(target: target, engine: nil)
    model.open()
    defer { model.close() }
    let previous = NSApp.keyWindow
    var appearances: [Data] = []
    for scheme in [ColorScheme.light, .dark] {
      for format in InspectorColor.Format.allCases {
        model.colorFormat = format
        var value = Self.fixtureSelection(limit: format == .oklch ? "Gradient background" : nil)
        value.renderedFonts = ["Arial"]
        value.pageFonts = ["Arial", "Georgia"]
        value.fontsAvailable = format != .rgb
        try model.receive(value)
        let image = try await Self.render(InspectorPanel(model: model), scheme: scheme)
        #expect(image.count > 4_096)
        appearances.append(image)
      }
    }
    #expect(appearances[0] != appearances[3])
    model.documentChanged(url: target.url, committed: true)
    #expect(try await Self.render(InspectorPanel(model: model), scheme: .light).count > 4_096)
    #expect(NSApp.keyWindow === previous)
  }

  @Test func awaitingPickerAcknowledgesModeChangeBeforeNextInput() async throws {
    let model = InspectorModel(target: target, engine: nil)
    model.open()
    defer { model.close() }
    try model.receive(Self.fixtureSelection())
    #expect(model.mode == .locked)
    let pending = try #require(model.pick())
    #expect(model.mode == .locked)
    await pending.value
    #expect(model.mode == .picking)
  }

  @Test func invalidRendererPacketsCannotReplaceValidSelection() throws {
    let model = InspectorModel(target: target, engine: nil)
    model.open()
    defer { model.close() }
    let good = Self.fixtureSelection()
    try model.receive(good)
    let malformed = InspectorSelection(
      id: -1, revision: 0, locked: true, tag: "button", label: "button", component: nil,
      css: "button", xpath: "//button", playwright: "page.locator('button')",
      jsPath: "document.body",
      frames: [], ancestors: [], box: good.box, typography: good.typography,
      colors: good.colors, foreground: good.foreground, backdrop: good.backdrop, contrastLimit: nil)
    #expect(throws: InspectorFailure.self) { try model.receive(malformed) }
    #expect(model.selection == good)
  }

  static func fixtureSelection(locked: Bool = true, limit: String? = nil) -> InspectorSelection {
    .init(
      id: 8, revision: 1, locked: locked, tag: "button", label: "button.save",
      component: "SaveButton",
      css: ".save", xpath: "/html/body/button",
      playwright: "page.getByRole('button', {name:'Save'})",
      jsPath: "document.querySelector('.save')", frames: ["iframe"],
      ancestors: [
        .init(id: 1, label: "html"), .init(id: 2, label: "body"), .init(id: 3, label: "main"),
        .init(id: 8, label: "button.save"),
      ],
      box: .init(
        width: 180, height: 48, contentWidth: 136, contentHeight: 24,
        margin: ["8px", "12px", "8px", "12px"], border: Array(repeating: "2px", count: 4),
        padding: ["10px", "20px", "10px", "20px"]),
      typography: .init(
        family: "Arial, sans-serif", size: "16px", weight: "600", lineHeight: "24px",
        letterSpacing: "0.25px", preview: "Save changes"),
      colors: [
        .init(label: "Text", value: .init(css: "black", rgba: [0, 0, 0, 1])),
        .init(label: "Background", value: .init(css: "white", rgba: [1, 1, 1, 1])),
        .init(label: "Border", value: .init(css: "rgba(0,0,0,.5)", rgba: [0, 0, 0, 0.5])),
      ],
      foreground: .init(css: "black", rgba: [0, 0, 0, 1]),
      backdrop: .init(css: "white", rgba: [1, 1, 1, 1]), contrastLimit: limit)
  }

  static func render(_ panel: some View, scheme: ColorScheme) async throws -> Data {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 320, height: 1000), styleMask: [], backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    let hosting = NSHostingView(
      rootView: panel.frame(width: 320, height: 1000).environment(\.colorScheme, scheme))
    window.contentView = hosting
    defer {
      window.contentView = nil
      window.close()
    }
    hosting.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(30))
    let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    #expect(!window.isVisible)
    return try #require(bitmap.representation(using: .png, properties: [:]))
  }
}
