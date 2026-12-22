// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import Foundation
  import JavaScriptCore
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  /// Answers like the engine for a page with a button (5) and a field (6).
  @MainActor
  final class FakeAgentEngine: AgentEngine {
    struct Call {
      let command: AgentEngineCommand
      let params: [String: Any]
    }

    private(set) var calls: [Call] = []
    var document = "1"
    /// What the script that is not about the page itself says.
    var scriptResult: Any = "type"
    var replies: [AgentEngineCommand: [String: Any]] = [
      .boxOfElement: ["model": ["border": [10, 20, 50, 20, 50, 40, 10, 40]]],
      .picture: ["data": FakeAgentEngine.picture(width: 1600, height: 1200)],
    ]
    var failures: Set<AgentEngineCommand> = []

    func call(
      _ command: AgentEngineCommand, _ params: [String: Any], in target: AgentEngineTarget
    ) async throws -> [String: Any] {
      calls.append(Call(command: command, params: params))
      if failures.contains(command) {
        throw NSError(domain: "org.arcusis.shaar.engine.devtools", code: 13)
      }
      switch command {
      case .script:
        let isAboutPage = params["expression"] as? String == AgentPageScript.facts
        return ["result": ["value": isAboutPage ? facts : scriptResult]]
      case .accessibilityTree:
        return FakeScreenReaderNode.reply(
          FakeScreenReaderNode(
            role: "RootWebArea", element: 1,
            children: [
              FakeScreenReaderNode(role: "button", name: "Send", element: 5),
              FakeScreenReaderNode(role: "textbox", name: "Mail", element: 6),
            ]))
      default: return replies[command] ?? [:]
      }
    }

    static func picture(width: Int, height: Int) -> String {
      let picture = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)
      return picture?.representation(using: .png, properties: [:])?.base64EncodedString() ?? ""
    }

    func params(of command: AgentEngineCommand) -> [[String: Any]] {
      calls.filter { $0.command == command }.map(\.params)
    }

    private var facts: [String: Any] {
      [
        "document": document, "url": "https://example.com/", "title": "Example", "width": 800,
        "height": 600, "fullWidth": 800, "fullHeight": 20_000,
      ]
    }
  }

  @MainActor
  @Suite struct AgentPagesTests {
    private let engine = FakeAgentEngine()
    private let pages: AgentPages

    init() { pages = AgentPages(engine: engine, texts: AgentLongTexts()) }

    @discardableResult
    private func ask(
      _ method: AgentMethod, _ params: [String: JSONValue] = [:]
    ) async throws -> JSONValue {
      try await pages.answer(AgentRequest(method, params), in: FakeAgentTabs.target)
    }

    private func mouse() -> [String] {
      engine.params(of: .mouse).map { "\($0["type"]!) \($0["x"]!),\($0["y"]!)" }
    }

    private func code(_ work: () async throws -> JSONValue) async -> AgentErrorCode? {
      do {
        _ = try await work()
        return nil
      } catch {
        return AgentError(error).code
      }
    }

    @Test func readsAPage() async throws {
      let answer = try await ask(.snapshot)
      #expect(answer["title"] == "Example")
      #expect(answer["url"] == "https://example.com/")
      #expect(answer["snapshot"] == "- button \"Send\" [e1]\n- textbox \"Mail\" [e2]")
      engine.scriptResult = "All the text"
      #expect(try await ask(.text) == "All the text")
    }

    @Test func clicksTheMiddleOfAnElement() async throws {
      try await ask(.snapshot)
      try await ask(.click, ["ref": "e1", "count": 2])
      #expect(
        mouse() == [
          "mouseMoved 30.0,30.0", "mousePressed 30.0,30.0", "mouseReleased 30.0,30.0",
          "mousePressed 30.0,30.0", "mouseReleased 30.0,30.0",
        ])
      #expect(engine.params(of: .scrollToElement).first?["backendNodeId"] as? Int == 5)
      #expect(engine.params(of: .mouse).last?["clickCount"] as? Int == 2)
    }

    @Test func clicksOnlyWhatCanBeSeen() async throws {
      try await ask(.snapshot)
      engine.replies[.boxOfElement] = ["model": ["border": [0, 500, 100, 500, 100, 900, 0, 900]]]
      try await ask(.hover, ["ref": "e1"])
      #expect(mouse() == ["mouseMoved 50.0,550.0"])
      engine.replies[.boxOfElement] = ["model": ["border": [0, 700, 9, 700, 9, 900, 0, 900]]]
      #expect(await code { try await ask(.click, ["ref": "e1"]) } == .notVisible)
      engine.failures = [.scrollToElement]
      #expect(await code { try await ask(.click, ["ref": "e1"]) } == .notVisible)
    }

    @Test func clicksAPoint() async throws {
      try await ask(.click, ["point": "3, 4.5"])
      #expect(mouse().last == "mouseReleased 3.0,4.5")
      #expect(await code { try await ask(.click, ["point": "3"]) } == .invalidArgument)
      #expect(await code { try await ask(.click, ["point": "-1,2"]) } == .invalidArgument)
    }

    @Test func namesOfAnotherDocumentAreGone() async throws {
      #expect(await code { try await ask(.click, ["ref": "e1"]) } == .elementNotFound)
      try await ask(.snapshot)
      engine.document = "2"
      #expect(await code { try await ask(.click, ["ref": "e1"]) } == .elementNotFound)
      #expect(mouse().isEmpty)
    }

    @Test func fillsAField() async throws {
      try await ask(.snapshot)
      try await ask(.fill, ["ref": "e2", "value": "a\"b"])
      #expect(engine.params(of: .focusElement).first?["backendNodeId"] as? Int == 6)
      #expect(engine.params(of: .insertText).first?["text"] as? String == "a\"b")
      try await ask(.fill, ["ref": "e2", "value": ""])
      #expect(engine.params(of: .key).first?["key"] as? String == "Delete")
      #expect(engine.params(of: .insertText).count == 1)
      try await ask(.fill, ["ref": "e2", "value": .string(String(repeating: "ש", count: 3_000))])
      let parts = engine.params(of: .insertText).dropFirst().compactMap { $0["text"] as? String }
      #expect(parts.map(\.count) == [2_000, 1_000])
      engine.scriptResult = "done"
      try await ask(.fill, ["ref": "e2", "value": "2026-12-23"])
      #expect(engine.params(of: .insertText).count == 3)
      engine.scriptResult = "This is no field."
      #expect(await code { try await ask(.fill, ["ref": "e2", "value": "a"]) } == .pageError)
    }

    @Test func typesKeyByKey() async throws {
      try await ask(.type, ["text": "aB\n👍🏽"])
      let pressed = engine.params(of: .key).filter { $0["type"] as? String == "keyDown" }
      #expect(pressed.map { $0["text"] as? String } == ["a", "B", "\r"])
      #expect(engine.params(of: .insertText).first?["text"] as? String == "👍🏽")
      #expect(engine.params(of: .focusElement).isEmpty)
    }

    @Test func choosesAnOption() async throws {
      try await ask(.snapshot)
      engine.scriptResult = "done"
      try await ask(.choose, ["ref": "e2", "option": "Two"])
      engine.scriptResult = "There is only: One"
      #expect(await code { try await ask(.choose, ["ref": "e2", "option": "Two"]) } == .pageError)
    }

    @Test func scrolls() async throws {
      engine.scriptResult = true
      try await ask(.scroll, ["direction": "up", "amount": 50])
      #expect(
        (engine.params(of: .script).last?["expression"] as? String)?.contains("top: -50") == true)
      engine.scriptResult = false
      #expect(await code { try await ask(.scroll, ["direction": "down"]) } == .notVisible)
    }

    @Test func dragsWithTheMouse() async throws {
      try await ask(.snapshot)
      engine.scriptResult = false
      try await ask(.drag, ["ref": "e1", "to": "e2"])
      #expect(mouse().count == 13)
      #expect(engine.params(of: .mouse)[5]["buttons"] as? Int == 1)
      engine.scriptResult = true
      try await ask(.drag, ["ref": "e1", "to": "e2"])
      #expect(mouse().count == 13)
    }

    @Test func takesPictures() async throws {
      // The screen draws two dots for a point.
      let answer = try await ask(.screenshot)["picture"]?.stringValue
      let picture = try #require(
        answer.flatMap { Data(base64Encoded: $0) }.flatMap(NSBitmapImageRep.init))
      #expect(picture.pixelsWide == 800 && picture.pixelsHigh == 600)
      try await ask(.screenshot, ["fullPage": true])
      let clip = engine.params(of: .picture).last?["clip"] as? [String: Any]
      #expect(clip?["height"] as? CGFloat == 16_000)
      engine.replies[.picture] = ["data": "QUJD"]
      #expect(await code { try await ask(.screenshot) } == .pageError)
    }

    @Test func waits() async throws {
      engine.scriptResult = true
      try await ask(.wait, ["text": "Ready"])
      engine.scriptResult = false
      #expect(
        await code { try await ask(.wait, ["selector": "p", "timeout": 1]) } == .timeout)
      engine.failures = [.script]
      #expect(await code { try await ask(.wait, ["load": true, "timeout": 1]) } == .timeout)
    }

    @Test func uploadsIntoAHiddenField() async throws {
      try await ask(.snapshot)
      engine.replies[.pageTree] = [
        "root": [
          "backendNodeId": 1,
          "children": [
            [
              "backendNodeId": 2,
              "children": [
                ["backendNodeId": 5],
                ["backendNodeId": 9, "nodeName": "INPUT", "attributes": ["type", "file"]],
              ],
            ],
            ["backendNodeId": 6, "nodeName": "INPUT", "attributes": ["type", "text"]],
          ],
        ]
      ]
      let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      try Data().write(to: file)
      defer { try? FileManager.default.removeItem(at: file) }
      try await ask(.upload, ["ref": "e1", "files": [.string(file.path)]])
      #expect(engine.params(of: .pageTree).first?["depth"] as? Int == 64)
      #expect(engine.params(of: .chooseFiles).first?["backendNodeId"] as? Int == 9)
      let missing = await code { try await ask(.upload, ["ref": "e1", "files": ["/missing"]]) }
      #expect(missing == .invalidArgument)
    }

    nonisolated static let scripts = [
      AgentPageScript.facts, AgentPageScript.text, AgentPageScript.isVisible("a[title='\"']"),
      AgentPageScript.fill("a\"\\\n</script>"), AgentPageScript.choose("One 'two'"),
      AgentPageScript.scroll(x: 0, y: -5),
      AgentPageScript.drag(from: CGPoint(x: 1.5, y: 2), to: CGPoint(x: 3, y: 4)),
    ]

    @Test(arguments: scripts) func everyScriptIsOneExpression(script: String) throws {
      let context = try #require(JSContext())
      let code = JSStringCreateWithCFString("void (\(script))" as CFString)
      defer { JSStringRelease(code) }
      #expect(JSCheckScriptSyntax(context.jsGlobalContextRef, code, nil, 1, nil))
    }
  }

  @Suite struct AgentKeyTests {
    @Test func pressesKeys() throws {
      let tab = try AgentKey("shift+tab")
      #expect(tab.press["key"] as? String == "Tab")
      #expect(tab.press["modifiers"] as? Int == 8)
      #expect(tab.press["text"] == nil)
      #expect(try AgentKey("+").press["text"] as? String == "+")
      #expect(try AgentKey("Control++").press["modifiers"] as? Int == 2)
      #expect(try AgentKey("Control+a").press["text"] == nil)
      #expect(try AgentKey("Enter").press["text"] as? String == "\r")
      #expect(try AgentKey("space").press["code"] as? String == "Space")
      #expect(try AgentKey("a").press["windowsVirtualKeyCode"] as? Int == 65)
    }

    @Test(arguments: ["Command+a", "F19x", "", "Shift+"]) func refusesOthers(text: String) {
      #expect(throws: AgentError.self) { try AgentKey(text) }
    }
  }
#endif
