// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore

/// The slider tracks locally. Only a completed drag or accessibility action seeks the video.
@MainActor
final class PictureInPictureTimeline: NSView {
  let slider: NSSlider = VideoSlider()
  private let elapsed = NSTextField(labelWithString: "")
  private let total = NSTextField(labelWithString: "")
  private var clock: PictureInPictureClock?
  private var ticker: Task<Void, Never>?
  var isCounting: Bool { ticker != nil }
  var onSeek: ((Double) -> Void)?

  override init(frame: NSRect) {
    super.init(frame: frame)
    slider.cell = VideoSliderCell()
    slider.userInterfaceLayoutDirection = .leftToRight
    slider.minValue = 0
    slider.isContinuous = false
    slider.target = self
    slider.action = #selector(seek)
    let label = PanelsL10n.string("Playback position")
    slider.toolTip = label
    slider.setAccessibilityLabel(label)
    addSubview(slider)
    for text in [elapsed, total] {
      text.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
      text.textColor = .white
      text.alignment = .center
      text.userInterfaceLayoutDirection = .leftToRight
      addSubview(text)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  isolated deinit { ticker?.cancel() }

  func update(_ sample: PictureInPictureClock?, hovering: Bool) {
    ticker?.cancel()
    ticker = nil
    clock = sample
    isHidden = sample == nil
    guard let sample else { return }
    slider.maxValue = sample.duration
    total.stringValue = Self.time(sample.duration)
    refresh()
    needsLayout = true
    guard hovering, sample.rate > 0 else { return }
    ticker = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        guard let self else { return }
        guard self.window != nil else {
          self.ticker = nil
          return
        }
        self.refresh()
        if self.slider.doubleValue >= sample.duration {
          self.ticker = nil
          return
        }
      }
    }
  }

  private func refresh() {
    guard let clock, slider.cell?.isHighlighted != true else { return }
    slider.doubleValue = clock.position()
    elapsed.stringValue = Self.time(slider.doubleValue)
  }

  @objc private func seek() {
    guard let clock, (0...clock.duration).contains(slider.doubleValue) else { return }
    elapsed.stringValue = Self.time(slider.doubleValue)
    onSeek?(slider.doubleValue)
  }

  override func layout() {
    super.layout()
    let hide = bounds.width < 280
    elapsed.isHidden = hide
    total.isHidden = hide
    let width: CGFloat = hide ? 0 : 62
    elapsed.frame = NSRect(x: 0, y: 3, width: width, height: 16)
    total.frame = NSRect(x: bounds.width - width, y: 3, width: width, height: 16)
    slider.frame = bounds.insetBy(dx: width, dy: 0)
  }

  private static func time(_ seconds: Double) -> String {
    let value = Int(seconds)
    if value >= 3600 {
      return String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
    }
    return String(format: "%d:%02d", value / 60, value % 60)
  }
}

private final class VideoSlider: NSSlider {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Use the native thumb and tracking behavior with a high-contrast played range.
private final class VideoSliderCell: NSSliderCell {
  override func drawBar(inside rect: NSRect, flipped: Bool) {
    let bar = NSRect(x: rect.minX, y: rect.midY - 2, width: rect.width, height: 4)
    NSColor.white.withAlphaComponent(0.35).setFill()
    NSBezierPath(roundedRect: bar, xRadius: 2, yRadius: 2).fill()
    let end = knobRect(flipped: flipped).midX
    var played = bar
    played.size.width = min(bar.width, max(0, end - bar.minX))
    NSColor.white.setFill()
    NSBezierPath(roundedRect: played, xRadius: 2, yRadius: 2).fill()
  }
}
