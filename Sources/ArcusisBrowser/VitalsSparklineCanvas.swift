// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Build geometry at sample time. Canvas only strokes a cached path, including during resize.
struct VitalsSparkline {
  static let size = CGSize(width: 48, height: 24)
  private var samples: [Double?]
  private var cursor = 0
  private(set) var count = 0
  private(set) var path = Path()

  init(capacity: Int = 60) {
    precondition(capacity > 1)
    samples = Array(repeating: nil, count: capacity)
  }

  subscript(index: Int) -> Double? {
    precondition((0..<count).contains(index))
    return samples[(cursor + samples.count - count + index) % samples.count]
  }

  mutating func append(_ value: Double?) {
    samples[cursor] = value.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    cursor = (cursor + 1) % samples.count
    count = min(count + 1, samples.count)
    let peak = samples.reduce(0) { max($0, $1 ?? 0) }
    let step = Self.size.width / CGFloat(samples.count - 1)
    var line = Path()
    var connected = false
    for index in 0..<count {
      guard let sample = self[index] else {
        connected = false
        continue
      }
      let point = CGPoint(
        x: Self.size.width - step * CGFloat(count - index - 1),
        y: 22 - (peak > 0 ? sample / peak : 0) * 20)
      if connected { line.addLine(to: point) } else { line.move(to: point) }
      connected = true
    }
    path = line
  }
}

struct VitalsSparklineCanvas: View {
  let path: Path
  let color: Color

  var body: some View {
    Canvas { context, _ in
      context.stroke(path, with: .color(color), lineWidth: 1.5)
    }
    .frame(width: VitalsSparkline.size.width, height: VitalsSparkline.size.height)
    .accessibilityHidden(true)
  }
}
