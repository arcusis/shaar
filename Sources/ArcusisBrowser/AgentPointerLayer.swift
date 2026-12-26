// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import SwiftUI

  /// A page in its own fullscreen window has no SwiftUI page view to carry the overlay.
  final class FullscreenAgentPointerView: NSHostingView<AgentPointerLayer> {
    // AppKit must pass clicks through the host as well as the SwiftUI layer.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }
  }

  /// The pointers of all agents over one page.
  struct AgentPointerLayer: View {
    let tabID: UUID
    var pointers = AgentPointers.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
      let all = pointers.pointers[tabID] ?? []
      GeometryReader { geometry in
        if let page = pointers.pages[tabID] {
          ForEach(all) { pointer in
            let place = Self.place(of: pointer.point, on: page, in: geometry.size)
            // One way is a little faster than the other, so the pointer goes in a slight bow.
            AgentPointerView(pointer: pointer, place: place, page: geometry.size)
              .offset(x: place.x)
              .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: place.x)
              .offset(y: place.y)
              .animation(reduceMotion ? nil : .smooth(duration: 0.55), value: place.y)
              .transition(.opacity)
          }
        }
      }
      .animation(.easeOut(duration: 0.2), value: all.map(\.id))
      // A page has its left side on the left in every language.
      .environment(\.layoutDirection, .leftToRight)
      .clipped()
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }

    static func place(of point: CGPoint, on page: CGSize, in view: CGSize) -> CGPoint {
      CGPoint(x: point.x / page.width * view.width, y: point.y / page.height * view.height)
    }
  }

  /// The first agent has the color of Shaar, and each one after it another that goes with it.
  enum AgentPointerShade {
    static let all: [Color] = [
      .brandEmerald, Color(red: 0.12, green: 0.58, blue: 0.84),
      Color(red: 0.93, green: 0.55, blue: 0.13),
      Color(red: 0.55, green: 0.42, blue: 0.90), Color(red: 0.89, green: 0.34, blue: 0.51),
    ]

    static func of(_ pointer: AgentPointers.Pointer) -> Color { all[pointer.shade % all.count] }
  }

  struct AgentPointerView: View {
    /// The tip goes to a new place first, and is pressed there.
    private static let arrival = Duration.milliseconds(250)

    let pointer: AgentPointers.Pointer
    let place: CGPoint
    let page: CGSize
    @State private var presses = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
      ZStack(alignment: .topLeading) {
        arrow.keyframeAnimator(initialValue: Press(), trigger: presses) { [shade] arrow, press in
          arrow
            .scaleEffect(1 - 0.16 * press.depth, anchor: .topLeading)
            .background(alignment: .topLeading) { AgentPointerRing(shade: shade, part: press.ring) }
        } keyframes: { _ in
          KeyframeTrack(\.depth) {
            CubicKeyframe(1, duration: 0.12)
            CubicKeyframe(0, duration: 0.3)
          }
          KeyframeTrack(\.ring) { CubicKeyframe(1, duration: 0.45) }
        }
        if !pointer.id.isEmpty {
          AgentPointerName(name: pointer.id, shade: shade, place: place, page: page)
        }
      }
      .task(id: pointer.clicks) {
        guard pointer.clicks > 0, !reduceMotion else { return }
        guard (try? await Task.sleep(for: Self.arrival)) != nil else { return }
        presses = pointer.clicks
      }
    }

    private var shade: Color { AgentPointerShade.of(pointer) }

    /// Its tip is the point.
    private var arrow: some View {
      AgentPointerShape()
        .fill(
          LinearGradient(
            colors: [shade.mix(with: .white, by: 0.25, in: .device), shade, shade],
            startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .background {
          AgentPointerShape().stroke(.white, style: StrokeStyle(lineWidth: 3.5, lineJoin: .round))
        }
        .frame(width: 23, height: 23)
        .shadow(color: .black.opacity(0.32), radius: 2.5, y: 1.5)
    }

    private struct Press {
      var depth = 0.0
      var ring = 0.0
    }
  }

  /// Opens around the tip and fades. There is none before the first press and after the last.
  private struct AgentPointerRing: View {
    let shade: Color
    let part: Double

    var body: some View {
      Circle()
        .fill(shade.opacity(0.2))
        .stroke(shade, lineWidth: 2)
        .frame(width: 40, height: 40)
        .scaleEffect(0.3 + 0.7 * part)
        .opacity(part > 0 ? 1 - part : 0)
        .offset(x: -20, y: -20)
    }
  }

  /// The name of the program beside the arrow, on the side where the page has room for it.
  struct AgentPointerName: View {
    private static let font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
    private static let height: CGFloat = 22
    /// So that the white name can be read on every shade.
    static let darkness = 0.32

    let name: String
    let shade: Color
    let place: CGPoint
    let page: CGSize

    var body: some View {
      let size = CGSize(width: Self.width(of: name), height: Self.height)
      let corner = Self.corner(of: size, at: place, on: page)
      Text(verbatim: name)
        .font(Font(Self.font))
        .foregroundStyle(.white)
        .lineLimit(1)
        .frame(width: size.width, height: size.height)
        .background(shade.mix(with: .black, by: Self.darkness, in: .device), in: Capsule())
        .shadow(color: .black.opacity(0.22), radius: 3, y: 1.5)
        .offset(x: corner.x, y: corner.y)
    }

    private static func width(of name: String) -> CGFloat {
      ceil((name as NSString).size(withAttributes: [.font: font]).width) + 18
    }

    /// Where the name begins, from the tip of the arrow. It is on the right and below, if it is not
    /// cut off there.
    static func corner(of name: CGSize, at place: CGPoint, on page: CGSize) -> CGPoint {
      let (right, below) = (CGFloat(19), CGFloat(21))
      let hasRight = place.x + right + name.width <= page.width
      let hasBelow = place.y + below + name.height <= page.height
      return CGPoint(
        x: hasRight ? right : -name.width - 2, y: hasBelow ? below : -name.height - 2)
    }
  }

  /// An arrow with round corners.
  private struct AgentPointerShape: Shape {
    /// The place of each in the frame, and its radius.
    private static let corners = [
      (0.0, 0.0, 1.2), (1.0, 0.38, 2.2), (0.55, 0.55, 1.5), (0.38, 1.0, 2.2),
    ]

    func path(in rect: CGRect) -> Path {
      let points = Self.corners.map {
        CGPoint(x: rect.minX + $0.0 * rect.width, y: rect.minY + $0.1 * rect.height)
      }
      return Path { path in
        path.move(to: CGPoint(x: (points[3].x + rect.minX) / 2, y: (points[3].y + rect.minY) / 2))
        for (index, corner) in Self.corners.enumerated() {
          path.addArc(
            tangent1End: points[index], tangent2End: points[(index + 1) % points.count],
            radius: corner.2)
        }
        path.closeSubpath()
      }
    }
  }
#endif
