// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import CoreGraphics
  import Foundation
  import ImageIO
  import ShaarAgentProtocol
  import UniformTypeIdentifiers

  /// A picture of a page in which everything an agent must not see is covered.
  struct AgentPagePicture: Equatable, Sendable {
    let png: Data
    /// How many places are covered, also those outside of the picture.
    let coveredCount: Int
  }

  extension AgentPage {
    /// The numbers of everything that a picture must not show: secrets, and frames that do not
    /// belong to the page. With each of them the parts of it that a style sheet writes, because the
    /// page can draw those elsewhere. `nil` if the engine gave one of them no number.
    var placesToCover: [Int: Set<Int>]? {
      let frames = Set(tree.foreignFrames.map(\.elementIndex))
      let texts = secretTexts
      var places: [Int: Set<Int>] = [:]
      for node in tree.nodes where node.place == .page && !node.isInUserAgentShadow {
        guard
          frames.contains(node.index) || texts.contains(node.index) || isSecret[node.index]
            || showsASecretValue(node)
        else { continue }
        guard let id = node.backendNodeId else { return nil }
        if node.kind == .styleSheetPart {
          guard let element = elementAround(node).backendNodeId else { return nil }
          places[element, default: []].insert(id)
        } else {
          places[id, default: []] = places[id] ?? []
        }
      }
      return places
    }

    private func elementAround(_ part: Node) -> Node {
      surroundings(of: part).first(where: \.isElement) ?? part
    }

    /// An ordinary field can hold the number of a card as well.
    private func showsASecretValue(_ node: Node) -> Bool {
      guard node.isElement else { return false }
      let own =
        ["input", "textarea"].contains(node.tag)
        ? [node.attributes["value"], node.attributes["placeholder"]] : []
      return (own + engineNodes(node).map(\.value)).contains { $0.map(isSecretText) ?? false }
    }
  }

  extension AgentPageReader {
    /// The page is read before and after the picture. If something has moved in between, nobody
    /// knows what the picture shows, and there is none.
    func picture(
      ofWholePage: Bool = false
    ) async throws -> (picture: AgentPagePicture, page: AgentPage) {
      let page = try await read()
      let before = try await layout(of: page)
      guard !ofWholePage || before.covers.isEmpty else {
        throw AgentControlError(
          .sensitiveFieldRefused,
          "Parts of this page have to be covered. That works only without fullPage.")
      }
      let reply = try await engine.call(
        .picture, ["format": "png", "captureBeyondViewport": ofWholePage], in: target)
      let after = try await layout(of: read())
      guard before.isStillTrue(after) else {
        throw AgentControlError(.staleRef, "The page moved during the picture. Try again.")
      }
      let data = reply["data"] as? String
      let (places, view) = (before.covers.values.flatMap { $0 }, before.view)
      let covered = await AgentPageWork.run {
        data.flatMap { Data(base64Encoded: $0) }
          .flatMap { AgentPictureCover.cover(places, of: view, in: $0) }
      }
      guard let covered else {
        throw AgentControlError(.engineError, "The picture cannot be used.")
      }
      return (AgentPagePicture(png: covered, coveredCount: before.covers.count), page)
    }

    private func layout(of page: AgentPage) async throws -> AgentPageLayout {
      let known = await AgentPageWork.run { page.isComplete() ? page.placesToCover : nil }
      guard let document = page.tree.rootDocumentId, let places = known,
        places.reduce(0, { $0 + 1 + $1.value.count }) <= AgentPageLayout.maxCovers,
        let view = try await box(of: document)
      else { throw Self.unknownPlace }
      var covers: [Int: [CGRect]] = [:]
      for (element, parts) in places {
        var boxes = [try await box(of: element)]
        for part in parts { boxes.append(try await box(of: part)) }
        let drawn = boxes.compactMap { $0 }
        // What a style sheet writes was read out, so it is drawn somewhere.
        guard parts.isEmpty || !drawn.isEmpty else { throw Self.unknownPlace }
        if !drawn.isEmpty { covers[element] = drawn }
      }
      if !covers.isEmpty, try await self.view().scale != 1 {
        throw AgentControlError(
          .sensitiveFieldRefused,
          "Parts of this page have to be covered, and that is not possible while it is magnified.")
      }
      return AgentPageLayout(document: document, view: view, covers: covers)
    }

    private static let unknownPlace = AgentControlError(
      .sensitiveFieldRefused, "Shaar cannot tell which parts of this page have to be covered.")

    /// What of the page is on the screen.
    struct View: Equatable {
      let box: CGRect
      let scrolled: CGVector
      /// More than 1 if the user has zoomed in with two fingers.
      let scale: Double
    }

    func view() async throws -> View {
      let reply = try await engine.call(.viewOfPage, in: target)
      let view = reply["cssVisualViewport"] as? [String: Any] ?? [:]
      let numbers = ["clientWidth", "clientHeight", "pageX", "pageY", "scale"].compactMap {
        (view[$0] as? NSNumber)?.doubleValue
      }
      guard numbers.count == 5, numbers.allSatisfy({ $0.isFinite && abs($0) < 1e7 }) else {
        throw AgentControlError(.engineError, "The engine did not say what is on the screen.")
      }
      return View(
        box: CGRect(x: 0, y: 0, width: numbers[0], height: numbers[1]),
        scrolled: CGVector(dx: numbers[2], dy: numbers[3]), scale: numbers[4])
    }

    /// Where the engine draws something, in the units of the page. `nil` if it draws nothing.
    func box(of number: Int) async throws -> CGRect? {
      let reply: [String: Any]
      do {
        reply = try await engine.call(.boxOfElement, ["backendNodeId": number], in: target)
      } catch  where AgentPageLayout.saysNothingIsDrawn(error) { return nil }
      guard let box = AgentPageLayout.box(reply) else {
        throw AgentControlError(.engineError, "The engine did not say where a part of the page is.")
      }
      return box.isEmpty ? nil : box
    }
  }

  /// Where the page is and what of it has to be covered, at one moment.
  struct AgentPageLayout: Equatable {
    static let maxCovers = 500

    let document: Int
    /// The visible part. It is the box of the document itself, which no style sheet can change.
    let view: CGRect
    /// For every place, all boxes that it is drawn in.
    let covers: [Int: [CGRect]]

    /// Whether everything that has to be covered later was covered already.
    func isStillTrue(_ later: AgentPageLayout) -> Bool {
      document == later.document && view == later.view
        && later.covers.allSatisfy { number, boxes in
          boxes.allSatisfy { box in
            covers[number]?.contains { $0.insetBy(dx: -1, dy: -1).contains(box) } ?? false
          }
        }
    }

    /// Any other error can mean that something is drawn after all.
    static func saysNothingIsDrawn(_ error: any Error) -> Bool {
      AgentEngineFailure(error) == .chromiumError
        && error.localizedDescription.hasPrefix("Could not compute box model")
    }

    /// The engine gives four corners, because the element can be turned.
    static func box(_ reply: [String: Any]) -> CGRect? {
      guard let model = reply["model"] as? [String: Any], let list = model["border"] as? [NSNumber],
        list.count == 8
      else { return nil }
      let numbers = list.map(\.doubleValue)
      guard numbers.allSatisfy({ $0.isFinite && abs($0) < 1e9 }) else { return nil }
      let points = stride(from: 0, to: 8, by: 2).map {
        CGRect(x: numbers[$0], y: numbers[$0 + 1], width: 0, height: 0)
      }
      return points.dropFirst().reduce(points[0]) { $0.union($1) }
    }
  }

  enum AgentPictureCover {
    private static let maxPixels = 64_000_000

    /// `nil` if this is no picture of exactly that view.
    static func cover(_ boxes: [CGRect], of view: CGRect, in png: Data) -> Data? {
      guard let source = CGImageSourceCreateWithData(png as CFData, nil),
        CGImageSourceGetType(source) as String? == UTType.png.identifier,
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
        let width = properties[kCGImagePropertyPixelWidth] as? Int,
        let height = properties[kCGImagePropertyPixelHeight] as? Int,
        width > 0, height > 0, width <= maxPixels / height
      else { return nil }
      guard !boxes.isEmpty else { return png }

      let scale = CGFloat(width) / view.width
      guard abs(view.minX) < 0.5, abs(view.minY) < 0.5,
        abs(view.height * scale - CGFloat(height)) <= max(2, scale),
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
        let context = CGContext(
          data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return nil }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      context.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
      for box in boxes {
        // Pictures are drawn from the bottom up, pages from the top down.
        let top = CGFloat(height) - box.minY * scale
        context.fill(
          CGRect(
            x: box.minX * scale, y: top - box.height * scale, width: box.width * scale,
            height: box.height * scale
          ).insetBy(dx: -1, dy: -1).integral)
      }
      return context.makeImage().flatMap(encode)
    }

    private static func encode(_ image: CGImage) -> Data? {
      let data = NSMutableData()
      guard
        let destination = CGImageDestinationCreateWithData(
          data, UTType.png.identifier as CFString, 1, nil)
      else { return nil }
      CGImageDestinationAddImage(destination, image, nil)
      return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
  }
#endif
