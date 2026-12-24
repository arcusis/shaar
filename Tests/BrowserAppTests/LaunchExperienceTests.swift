// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct LaunchExperienceTests {
  @Test func gatewayArchShapeProducesNonEmptyPath() {
    let path = GatewayArchShape().path(in: CGRect(x: 0, y: 0, width: 216, height: 278))
    #expect(!path.isEmpty)
    #expect(path.boundingRect.width > 200)
    #expect(path.boundingRect.height > 260)
  }

  @Test func gatewayLaunchStageViewRendersOffscreenInNormalAndReduceMotion() throws {
    let dumpDir = ProcessInfo.processInfo.environment["SHAAR_DUMP_LAUNCH_FRAMES"]
    let moments: [(String, Bool, Double)] = [
      ("orb", false, 1.8), ("expand", false, 3.55), ("icon", false, 4.2), ("opening", false, 4.8),
      ("settled", false, 6.5), ("leaving", false, 8.2), ("reduce-motion", true, 1),
    ]
    let displays = [
      ("small", CGSize(width: 1280, height: 772)), ("large", CGSize(width: 2560, height: 1410)),
    ]
    for language in BrowserLanguage.supported {
      for (display, size) in displays {
        for (moment, reduceMotion, elapsed) in moments {
          let host = NSHostingView(
            rootView: GatewayLaunchStageView(
              reduceMotion: reduceMotion, language: language, previewElapsed: elapsed, onSkip: {}))
          host.sizingOptions = []
          host.frame = NSRect(origin: .zero, size: size)
          host.layoutSubtreeIfNeeded()
          let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
          host.cacheDisplay(in: host.bounds, to: rep)
          guard let dumpDir, let png = rep.representation(using: .png, properties: [:]) else {
            continue
          }
          let name = "\(language.rawValue)-\(display)-\(moment).png"
          try png.write(to: URL(fileURLWithPath: dumpDir).appending(path: name))
        }
      }
    }
  }

  @Test func launchExperiencePresentAndDismissRespectSoundPreference() {
    _ = NSApplication.shared  // The splash is shown while the app runs.
    let defaults = UserDefaults.standard
    let previous = defaults.object(forKey: "launchSoundEnabled")
    defer {
      if let previous {
        defaults.set(previous, forKey: "launchSoundEnabled")
      } else {
        defaults.removeObject(forKey: "launchSoundEnabled")
      }
      LaunchExperience.shared.dismissImmediately()
    }

    defaults.removeObject(forKey: "launchSoundEnabled")
    #expect(LaunchExperience.isSoundEnabled)

    defaults.set(false, forKey: "launchSoundEnabled")
    #expect(!LaunchExperience.isSoundEnabled)

    LaunchExperience.shared.present()
    var revealed = false
    LaunchExperience.shared.deferReveal { revealed = true }
    #expect(!revealed)
    LaunchExperience.shared.dismissImmediately()
    #expect(revealed)

    var immediate = false
    LaunchExperience.shared.deferReveal { immediate = true }
    #expect(immediate)
  }

  @Test func inlineSymbolPickerRendersOffscreen() {
    var selected = "person.fill"
    let binding = Binding(get: { selected }, set: { selected = $0 })
    let host = NSHostingView(rootView: SymbolPicker(symbol: binding, inline: true))
    host.frame = NSRect(x: 0, y: 0, width: 420, height: 260)
    host.layoutSubtreeIfNeeded()
    let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)
    #expect(rep != nil)
    if let rep {
      host.cacheDisplay(in: host.bounds, to: rep)
    }
  }

  @Test func chromiumPageContainerDoesNotForwardPlainTypingToPerformKeyEquivalent() throws {
    final class RecordingChildView: NSView {
      var equivalentCount = 0
      override func performKeyEquivalent(with event: NSEvent) -> Bool {
        equivalentCount += 1
        return true
      }
    }

    let container = ChromiumPageContainerView()
    #expect(container.acceptsFirstMouse(for: nil))
    let child = RecordingChildView()
    container.addSubview(child)

    let plainKey = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, characters: "d", charactersIgnoringModifiers: "d", isARepeat: false,
        keyCode: 2))
    #expect(!container.performKeyEquivalent(with: plainKey))
    #expect(child.equivalentCount == 0)

    let commandKey = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0, windowNumber: 0,
        context: nil, characters: "c", charactersIgnoringModifiers: "c", isARepeat: false,
        keyCode: 8))
    #expect(container.performKeyEquivalent(with: commandKey))
    #expect(child.equivalentCount == 1)
  }
}
