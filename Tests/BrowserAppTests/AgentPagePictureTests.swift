// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import CoreGraphics
  import Foundation
  import ImageIO
  import ShaarAgentProtocol
  import Testing
  import UniformTypeIdentifiers

  @testable import ArcusisBrowser

  @MainActor @Suite struct AgentPagePictureTests {
    private static let site = "https://site.example/account"
    private static let target = AgentEngineTarget(tabID: "T", profileID: "P", windowID: "W")
    private static let card = "4111 1111 1111 1111"
    private static let view = CGRect(x: 0, y: 0, width: 100, height: 50)
    private static let password = "<input type='password' aria-label='Password'/>"

    // MARK: - What is covered

    /// The texts and tags of what a picture of this page must not show.
    private func covered(_ body: String) throws -> [String] {
      let page = try AgentPage(body)
      return try #require(page.placesToCover).keys.sorted().compactMap {
        page.tree.indexByBackendNodeId[$0].map { page.tree.nodes[$0] }
      }.map { $0.isText ? $0.text : $0.tag }
    }

    @Test func secretsAndFramesThatAreNotOfThePageAreCovered() throws {
      #expect(try covered("<p>Text</p><input aria-label='Name' value='Dana'/>").isEmpty)
      #expect(try covered("<p>Text</p>" + Self.password) == ["input"])
      #expect(try covered("<p>Text</p><p>Card \(Self.card)</p>") == ["Card \(Self.card)"])
      #expect(
        try covered(
          """
          <iframe src='/own'><p>Own</p><p>\(Self.card)</p></iframe>
          <iframe src='https://ads.example/'><p>\(Self.card)</p></iframe>
          <iframe src='chrome-extension://abc/a.html'/><iframe src='/x' sandbox=''/>
          """) == [Self.card, "iframe", "iframe", "iframe"])
    }

    /// A picture shows more than a screen reader reads out.
    @Test(arguments: ["aria-hidden='true'", "inert=''", "unseen=''"])
    func aSecretOnlyForTheEyesIsCoveredToo(attribute: String) throws {
      let body = "<div \(attribute)><p>\(Self.card)</p>\(Self.password)</div>"
      #expect(try covered(body) == [Self.card, "input"])
    }

    @Test func hiddenTextDoesNotTakeANumberApart() throws {
      let body = "<p>4111 1111<span unseen=''>and</span>1111 1111</p>"
      #expect(try covered(body) == ["4111 1111", "1111 1111"])
    }

    @Test func aSecretInAnOrdinaryFieldIsCovered() throws {
      #expect(try covered("<input aria-label='Note' value='\(Self.card)'/>") == ["input"])
      #expect(try covered("<input aria-label='Note' placeholder='\(Self.card)'/>") == ["input"])
      #expect(
        try covered("<textarea aria-label='Note' placeholder='\(Self.card)'/>") == ["textarea"])
      #expect(try covered("<input type='submit' value='Pay with \(Self.card)'/>") == ["input"])
    }

    @Test func whatAStyleSheetWritesIsCoveredWithItsElement() throws {
      #expect(try covered("<p>Text</p><p before='\(Self.card)'/>") == ["p"])
      #expect(try covered("<p>Text</p><p before='New'/>").isEmpty)
    }

    @Test func aKeyInAScriptCoversNothing() throws {
      let body = "<script>-----BEGIN PRIVATE KEY-----</script><p>Text</p>"
      #expect(try covered(body).isEmpty)
    }

    // MARK: - Taking it

    private func engine(
      _ body: String, boxes: [String: CGRect] = [:]
    ) throws -> AgentPageEngineSample {
      let sample = try AgentPageSample(body, at: Self.site)
      let engine = AgentPageEngineSample(sample)
      engine.boxes = [1: Self.view]
      for (label, box) in boxes { engine.boxes[try sample.number(of: label)] = box }
      engine.png = try Self.picture(width: 200, height: 100)
      return engine
    }

    private func take(
      _ engine: AgentPageEngineSample, ofWholePage: Bool = false
    ) async throws -> AgentPagePicture {
      try await AgentPageReader(
        engine: engine, target: Self.target, passwordFields: AgentPasswordFields()
      )
      .picture(ofWholePage: ofWholePage).picture
    }

    private func code(
      _ engine: AgentPageEngineSample, ofWholePage: Bool = false
    ) async -> AgentErrorCode? {
      await #expect(throws: AgentControlError.self) {
        _ = try await take(engine, ofWholePage: ofWholePage)
      }?.code
    }

    private static let box = CGRect(x: 10, y: 5, width: 20, height: 10)

    @Test func thePictureIsCoveredWhereTheSecretIs() async throws {
      let engine = try engine(Self.password, boxes: ["Password": Self.box])
      let picture = try await take(engine)
      #expect(picture.coveredCount == 1)
      // Two pixels for one unit of the page, and one more around it.
      #expect(try Self.greyArea(picture.png) == CGRect(x: 19, y: 9, width: 42, height: 22))
      #expect(engine.commands.last != .picture)
    }

    /// The page can draw the part outside of its element, or give the element no box at all.
    @Test func whatAStyleSheetWritesIsCoveredWhereItIsDrawn() async throws {
      let body = "<p aria-label='Card' before='\(Self.card)'/>"
      let page = try AgentPageSample(body, at: Self.site).page()
      let part = try #require(page.tree.nodes.first { $0.kind == .styleSheetPart }?.backendNodeId)
      #expect(await code(try engine(body)) == .sensitiveFieldRefused)
      let empty = CGRect(x: 5, y: 5, width: 0, height: 10)
      #expect(await code(try engine(body, boxes: ["Card": empty])) == .sensitiveFieldRefused)
      let alone = try engine(body)
      alone.boxes[part] = Self.box
      let covered = CGRect(x: 19, y: 9, width: 42, height: 22)
      #expect(try await Self.greyArea(take(alone).png) == covered)
      let both = try engine(body, boxes: ["Card": Self.box])
      both.boxes[part] = CGRect(x: 60, y: 5, width: 20, height: 10)
      let picture = try await take(both)
      #expect(picture.coveredCount == 1)
      #expect(try Self.greyArea(picture.png) == CGRect(x: 19, y: 9, width: 142, height: 22))
    }

    @Test func aPictureWithoutSecretsStaysAsItIs() async throws {
      let engine = try engine("<p>Text</p>" + Self.password)
      let picture = try await take(engine)
      #expect(picture.png == engine.png && picture.coveredCount == 0)
      #expect(try await take(engine, ofWholePage: true).png == engine.png)
    }

    @Test func theWholePageHasNoPictureIfSomethingMustBeCovered() async throws {
      let engine = try engine(Self.password, boxes: ["Password": Self.box])
      #expect(await code(engine, ofWholePage: true) == .sensitiveFieldRefused)
      #expect(!engine.commands.contains(.picture))
    }

    @Test func aPageThatIsNotWhollyKnownHasNoPicture() async throws {
      let incomplete = try engine("<p>Text</p><iframe src='/own'><p>Own</p></iframe>")
      incomplete.failure = { command, params in
        command == .accessibilityTree && params["frameId"] != nil
          ? AgentPageEngineSample.failure("No frame") : nil
      }
      #expect(await code(incomplete) == .sensitiveFieldRefused)
      let without = try engine("<p>Text</p>")
      without.boxes = [:]
      #expect(await code(without) == .sensitiveFieldRefused)
      #expect(!incomplete.commands.contains(.picture) && !without.commands.contains(.picture))
    }

    @Test func aPageWithTooMuchToCoverHasNoPicture() async throws {
      func code(_ count: Int) async throws -> AgentErrorCode? {
        let engine = try engine(String(repeating: Self.password, count: count))
        do { _ = try await take(engine) } catch { return (error as? AgentControlError)?.code }
        return nil
      }
      #expect(try await code(500) == nil)
      #expect(try await code(501) == .sensitiveFieldRefused)
    }

    @Test(
      arguments: [(1.5, .sensitiveFieldRefused), (nil, .engineError)] as [(Double?, AgentErrorCode)]
    )
    func aMagnifiedPageHasNoPictureIfSomethingMustBeCovered(zoom: Double?, error: AgentErrorCode)
      async throws
    {
      let engine = try engine(Self.password, boxes: ["Password": Self.box])
      engine.zoom = zoom
      #expect(await code(engine) == error)
      #expect(!engine.commands.contains(.picture))
      let harmless = try self.engine("<p>Text</p>")
      harmless.zoom = zoom
      #expect(try await take(harmless).png == harmless.png)
    }

    @Test func aPageThatIsMagnifiedDuringThePictureHasNone() async throws {
      #expect(
        try await codeIfAfterPicture { engine, _ in engine.zoom = 2 }
          == .sensitiveFieldRefused)
    }

    /// Only one answer of the engine means that something is not drawn.
    @Test func anyOtherAnswerAboutAPlaceEndsIt() async throws {
      let engine = try engine(Self.password, boxes: ["Password": Self.box])
      let password = try engine.page.number(of: "Password")
      engine.failure = { command, params in
        command == .boxOfElement && params["backendNodeId"] as? Int == password
          ? AgentPageEngineSample.failure("No node found for given backend id") : nil
      }
      await #expect(throws: NSError.self) { _ = try await take(engine) }
      #expect(!engine.commands.contains(.picture))
    }

    // MARK: - A page that moves

    private func codeIfAfterPicture(
      _ change: @escaping (AgentPageEngineSample, Int) -> Void
    ) async throws -> AgentErrorCode? {
      let engine = try engine(Self.password, boxes: ["Password": Self.box])
      let password = try engine.page.number(of: "Password")
      engine.afterCommand = { command, engine in
        if command == .picture { change(engine, password) }
      }
      return await code(engine)
    }

    @Test func aPageThatMovesDuringThePictureHasNone() async throws {
      #expect(
        try await codeIfAfterPicture { $0.boxes[$1] = Self.box.offsetBy(dx: 0, dy: 3) }
          == .staleRef)
      #expect(
        try await codeIfAfterPicture { engine, _ in
          engine.boxes[1] = CGRect(x: 0, y: 0, width: 200, height: 100)
        } == .staleRef)
      let more = try AgentPageSample(
        Self.password + "<input type='password' aria-label='Second'/>", at: Self.site)
      let second = try more.number(of: "Second")
      #expect(
        try await codeIfAfterPicture { engine, _ in
          engine.page = more
          engine.boxes[second] = Self.box
        } == .staleRef)
      let other = try AgentPageSample(Self.password, at: Self.site, rootNumber: 77)
      #expect(
        try await codeIfAfterPicture { engine, _ in
          engine.page = other
          engine.boxes[77] = Self.view
        } == .staleRef)
    }

    @Test func aSecretThatWasNotDrawnBeforeIsNoticed() async throws {
      let engine = try engine(Self.password)
      let password = try engine.page.number(of: "Password")
      engine.afterCommand = { command, engine in
        if command == .picture { engine.boxes[password] = Self.box }
      }
      #expect(await code(engine) == .staleRef)
    }

    // MARK: - Where a place is in the picture

    @Test func aPictureThatDoesNotFitTheViewIsNotUsed() throws {
      let png = try Self.picture(width: 200, height: 100)
      func cover(_ view: CGRect, _ png: Data) -> Data? {
        AgentPictureCover.cover([Self.box], of: view, in: png)
      }
      #expect(cover(Self.view, png) != nil)
      // The user has zoomed in, so that only a part of the view is on the screen.
      #expect(cover(Self.view.offsetBy(dx: -4, dy: 0), png) == nil)
      #expect(cover(Self.view.offsetBy(dx: 0, dy: -4), png) == nil)
      #expect(cover(CGRect(x: 0, y: 0, width: 100, height: 80), png) == nil)
      #expect(cover(Self.view, Data("no picture".utf8)) == nil)
      #expect(AgentPictureCover.cover([], of: Self.view, in: Data("no picture".utf8)) == nil)
    }

    @Test func aTurnedPlaceIsCoveredWithAllItsCorners() {
      let corners = [10.0, 0, 20, 10, 10, 20, 0, 10].map { NSNumber(value: $0) }
      #expect(
        AgentPageLayout.box(["model": ["border": corners]])
          == CGRect(x: 0, y: 0, width: 20, height: 20))
      let endless = corners.dropLast() + [NSNumber(value: Double.infinity)]
      #expect(AgentPageLayout.box(["model": ["border": Array(endless)]]) == nil)
      #expect(AgentPageLayout.box(["model": ["border": Array(corners.dropLast())]]) == nil)
      #expect(AgentPageLayout.box([:]) == nil)
    }

    // MARK: - Pictures for the tests

    private static func context(_ width: Int, _ height: Int) throws -> CGContext {
      try #require(
        CGContext(
          data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }

    static func picture(width: Int, height: Int) throws -> Data {
      let context = try context(width, height)
      context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
      context.fill(CGRect(x: 0, y: 0, width: width, height: height))
      let data = NSMutableData()
      let destination = try #require(
        CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
      CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
      #expect(CGImageDestinationFinalize(destination))
      return data as Data
    }

    /// The area around everything that is not white, from the top.
    private static func greyArea(_ png: Data) throws -> CGRect {
      let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
      let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
      let context = try context(image.width, image.height)
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
      let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
      var area = CGRect.null
      for y in 0..<image.height {
        for x in 0..<image.width where bytes[(y * image.width + x) * 4] < 200 {
          area = area.union(CGRect(x: x, y: y, width: 1, height: 1))
        }
      }
      return area
    }
  }
#endif
