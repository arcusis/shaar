// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  /// An engine that shows one sample page. A test can change the page after each command.
  @MainActor
  final class AgentPageEngineSample: AgentEngine {
    let supportsAgents = true
    var page: AgentPageSample
    var afterCommand: (AgentEngineCommand, AgentPageEngineSample) -> Void = { _, _ in }
    var failure: (AgentEngineCommand, [String: Any]) -> (any Error)? = { _, _ in nil }
    /// Where something is drawn, by its number. Everything else is not drawn.
    var boxes: [Int: CGRect] = [:]
    var png = Data()
    var zoom: Double? = 1
    private(set) var commands: [AgentEngineCommand] = []
    private(set) var frames: [String?] = []

    init(_ page: AgentPageSample) { self.page = page }

    func call(
      _ command: AgentEngineCommand, _ params: [String: Any], in target: AgentEngineTarget
    ) async throws -> [String: Any] {
      commands.append(command)
      defer { afterCommand(command, self) }
      if let error = failure(command, params) { throw error }
      switch command {
      case .pageTree: return page.document
      case .accessibilityTree:
        let frame = params["frameId"] as? String
        frames.append(frame)
        let tree = try #require(AgentPageTree(reply: page.document))
        let document = tree.documents.first {
          frame == nil ? $0.key == 0 : $0.value.frameId == frame
        }
        let index = try #require(document).key
        return try #require(AgentScreenReaderSample(tree).replies[index])
      case .boxOfElement:
        guard let box = (params["backendNodeId"] as? Int).flatMap({ boxes[$0] }) else {
          throw Self.failure("Could not compute box model.")
        }
        let corners = [
          box.minX, box.minY, box.maxX, box.minY, box.maxX, box.maxY, box.minX, box.maxY,
        ]
        return ["model": ["border": corners.map { NSNumber(value: Double($0)) }]]
      case .viewOfPage:
        guard let zoom else { return [:] }
        let view = [
          "clientWidth": 100, "clientHeight": 50, "pageX": 0, "pageY": 0, "scale": zoom,
        ]
        return ["cssVisualViewport": view.mapValues { NSNumber(value: $0) }]
      case .picture: return ["data": png.base64EncodedString()]
      default: return [:]
      }
    }

    static func failure(_ message: String) -> NSError {
      NSError(
        domain: AgentEngineFailure.errorDomain, code: AgentEngineFailure.chromiumError.rawValue,
        userInfo: [NSLocalizedDescriptionKey: message])
    }
  }

  @MainActor @Suite struct AgentSnapshotTests {
    private nonisolated static let site = "https://site.example/account"
    private static let target = AgentEngineTarget(tabID: "T", profileID: "P", windowID: "W")

    private func engine(_ body: String, at address: String = site) throws -> AgentPageEngineSample {
      AgentPageEngineSample(try AgentPageSample(body, at: address))
    }

    private func read(
      _ engine: AgentPageEngineSample, withOtherSites: Bool = false
    ) async throws -> AgentPage {
      try await AgentPageReader(
        engine: engine, target: Self.target, passwordFields: AgentPasswordFields()
      ).read(withOtherSites: withOtherSites)
    }

    private func code(_ engine: AgentPageEngineSample) async throws -> AgentErrorCode? {
      await #expect(throws: AgentControlError.self) { _ = try await read(engine) }?.code
    }

    // MARK: - Reading

    private static let frames = """
      <p>Page</p><iframe src='/own'><p>Own</p></iframe>
      <iframe src='https://ads.example/x'><p>Ad</p></iframe>
      <iframe src='chrome-extension://abc/a.html'><p>Panel</p></iframe>
      """

    @Test func onlyTheFramesThatMayBeReadAreAskedFor() async throws {
      let engine = try engine(Self.frames)
      #expect(try await read(engine).text().lines == ["Page", "Own"])
      #expect(engine.frames == [nil, "frame of /own"])
      let all = try self.engine(Self.frames)
      let page = try await read(all, withOtherSites: true)
      #expect(page.text(withOtherSites: true).lines == ["Page", "Own", "Ad"])
      #expect(all.frames == [nil, "frame of /own", "frame of https://ads.example/x"])
    }

    @Test func aFrameThatIsGoneIsEmptyButThePageItselfIsNot() async throws {
      let gone = NSError(domain: AgentEngineFailure.errorDomain, code: 13)
      let engine = try engine(Self.frames)
      engine.failure = { command, params in
        command == .accessibilityTree && params["frameId"] != nil ? gone : nil
      }
      let page = try await read(engine)
      #expect(page.text().lines == ["Page"])
      #expect(!page.isComplete)
      engine.failure = { command, _ in command == .accessibilityTree ? gone : nil }
      await #expect(throws: NSError.self) { _ = try await read(engine) }
      // Everything else is no reason to go on, for example a stop by the user.
      engine.failure = { _, params in params["frameId"] == nil ? nil : CancellationError() }
      await #expect(throws: CancellationError.self) { _ = try await read(engine) }
    }

    @Test func aPageThatAgentsMayNotSeeIsNotRead() async throws {
      let engine = try engine("<p>Text</p>", at: "chrome://settings/")
      #expect(try await code(engine) == .restrictedURLRefused)
      #expect(!engine.commands.contains(.accessibilityTree))
    }

    @Test(arguments: ["https://other.example/", site])
    func aPageThatChangesWhileItIsReadIsNotUsed(next: String) async throws {
      let engine = try engine("<p>Text</p>")
      let other = try AgentPageSample(
        "<p>Other</p>", at: next, rootNumber: next == Self.site ? 77 : 1)
      engine.afterCommand = { command, engine in
        if command == .accessibilityTree { engine.page = other }
      }
      #expect(try await code(engine) == .staleRef)
    }

    /// "Show password" makes an ordinary field of it. Going away and back must not help.
    @Test func aFieldThatHidItsContentIsRememberedWhileTheTabIsOpen() async throws {
      let engine = try engine("<input type='password' aria-label='Field' value='Tr0ub4dor'/>")
      let fields = AgentPasswordFields()
      let reader = AgentPageReader(engine: engine, target: Self.target, passwordFields: fields)
      let shown = "<input type='text' aria-label='Field' value='Tr0ub4dor'/>"
      func isSecret(_ page: AgentPageSample) async throws -> Bool? {
        engine.page = page
        return try await reader.read().elements().first?.isSecret
      }
      #expect(try await isSecret(engine.page) == true)
      #expect(try await isSecret(AgentPageSample(shown, at: Self.site)) == true)
      // The same numbers on other pages.
      #expect(try await isSecret(AgentPageSample(shown, at: "https://b.example/")) == false)
      #expect(try await isSecret(AgentPageSample(shown, at: Self.site, rootNumber: 77)) == false)
      #expect(try await isSecret(AgentPageSample(shown, at: Self.site)) == true)
    }

    // MARK: - Snapshot

    private func snapshot(
      _ body: String, at address: String = site, withOtherSites: Bool = false, maxBytes: Int = .max
    ) throws -> AgentSnapshot {
      var references = AgentPageReferences()
      return try AgentPageSample(body, at: address, title: "Orders").page()
        .snapshot(&references, title: "Tab", withOtherSites: withOtherSites, maxBytes: maxBytes)
    }

    @Test func aSnapshotNamesTheElementsAndGivesTheText() throws {
      var references = AgentPageReferences()
      let page = try AgentPageSample(
        "<p>Two shoes</p><button>Next</button><input type='password' aria-label='Password'/>",
        at: Self.site, title: "Orders"
      ).page()
      let snapshot = page.snapshot(&references, title: "Tab")
      #expect(
        snapshot.text == """
          Orders
          @e1 [button] Next
          @e2 [textbox] Password [withheld]
          ---
          Two shoes
          Next
          [withheld]
          """)
      #expect((snapshot.generation, snapshot.elementCount, snapshot.withheldCount) == (1, 2, 1))
      #expect(snapshot.address == Self.site && snapshot.origin == "https://site.example")
      #expect(!snapshot.isCut)
      #expect(try references.element("@e1", generation: 1).facts.accessibleName == "Next")
    }

    @Test func aPageWithoutATitleHasTheOneOfItsTab() throws {
      var references = AgentPageReferences()
      let text = try AgentPage("<p>A</p>").snapshot(&references, title: "Tab").text
      #expect(text == "Tab\n---\nA")
    }

    @Test func aSecretInANameOrTheAddressIsWithheld() throws {
      var references = AgentPageReferences()
      let card = "4111 1111 1111 1111"
      let page = try AgentPageSample(
        "<button>Pay with \(card)</button>", at: Self.site + "?token=abc#x", title: "Card \(card)"
      ).page()
      let snapshot = page.snapshot(&references, title: "Tab")
      #expect(snapshot.text == "[withheld]\n@e1 [button] [withheld]\n---\n[withheld]")
      #expect(snapshot.address == Self.site)
      // The rules still judge the whole name.
      #expect(
        try references.element("@e1", generation: 1).facts.accessibleName?.contains(card) == true)
    }

    @Test func framesThatWereNotReadAreCounted() throws {
      let without = try snapshot(Self.frames)
      #expect(without.skippedFrames == 2)
      #expect(without.sites.isEmpty && !without.hasUnknownSite)
      let with = try snapshot(Self.frames, withOtherSites: true)
      #expect(with.skippedFrames == 1)
      #expect(with.sites == ["https://ads.example"])
      let empty = "<iframe src='https://ads.example/' shows='nothing'/>"
      #expect(try snapshot(empty, withOtherSites: true).skippedFrames == 1)
    }

    /// A name is read as well, also if the frame shows no text.
    @Test func theSiteOfAnElementCountsAsRead() throws {
      func button(_ address: String) throws -> AgentSnapshot {
        try snapshot(
          "<iframe src='\(address)'><button aria-label='Ad'/></iframe>", withOtherSites: true)
      }
      #expect(try button("https://ads.example/").sites == ["https://ads.example"])
      #expect(try button("data:text/html,x").hasUnknownSite)
    }

    @Test func aSnapshotKeepsToItsSizeAndSaysSo() throws {
      let body = "<button>Next</button><p>\(String(repeating: "word ", count: 50))</p><p>End</p>"
      let cut = try snapshot(body, maxBytes: 60)
      #expect(cut.isCut)
      #expect(cut.text == "Orders\n@e1 [button] Next\n---\nNext")
      let tiny = try snapshot(body, maxBytes: 10)
      #expect(tiny.isCut && tiny.text == "Orders\n@e1")
      #expect(try !snapshot(body).isCut)
    }

    @Test func aPageWithTooManyElementsSaysSo() throws {
      let body = (0...AgentSnapshot.maxElements).map { "<button>B\($0)</button>" }.joined()
      let snapshot = try snapshot(body)
      #expect(snapshot.elementCount == AgentSnapshot.maxElements)
      #expect(snapshot.isCut)
      #expect(snapshot.text.contains("(More elements are not listed.)\n---"))
    }
  }
#endif
