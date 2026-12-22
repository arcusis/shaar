// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit

  /// What lies over a question. Another program needs no permission to lay a window with other words
  /// over it and to let the click through, and a page can do the same with a floating video.
  enum AgentQuestionCover: Equatable, Sendable {
    /// With the name that the app gives itself.
    case app(String?)
    /// Another window of Shaar.
    case shaar
    /// macOS shows the question at another place than Shaar put it, for example almost outside of the
    /// screen while the user looks at the desktop. Its window does not hear about that.
    case elsewhere
    /// macOS did not say what is there.
    case unknown

    /// `nil` if nothing lies over it. Nobody has to allow Shaar to ask for places and owners.
    @MainActor static func over(_ question: NSWindow) -> Self? {
      guard let number = CGWindowID(exactly: question.windowNumber), number > 0 else {
        return .unknown
      }
      let windows = CGWindowListCopyWindowInfo(
        [.optionOnScreenAboveWindow, .optionIncludingWindow], number)
      return find(
        in: windows as? [[String: Any]], over: number,
        at: place(of: question.frame, on: NSScreen.screens.first?.frame ?? .zero))
    }

    /// The list of windows counts from the upper edge of the first screen, a window from its lower
    /// edge.
    static func place(of frame: NSRect, on firstScreen: NSRect) -> CGRect {
      CGRect(
        x: frame.minX, y: firstScreen.maxY - frame.maxY, width: frame.width, height: frame.height)
    }

    /// - Parameters:
    ///   - windows: The question and everything above it, as macOS describes them.
    ///   - expected: Where Shaar put the question.
    static func find(
      in windows: [[String: Any]]?, over question: CGWindowID, at expected: CGRect,
      shaar: pid_t = getpid(),
      program: (pid_t) -> String? = program(of:)
    ) -> Self? {
      let windows = windows?.map(Window.init) ?? []
      guard let place = windows.first(where: { $0.number == question })?.place else {
        return .unknown
      }
      guard isSame(place, expected) else { return .elsewhere }
      let above = windows.first { window in
        window.number != question && window.canBeSeen && window.meets(place)
          && !isPartOfTheScreen(window, program)
      }
      guard let above else { return nil }
      return above.owner == shaar ? .shaar : .app(AgentShownText.clean(above.ownerName))
    }

    private static func isSame(_ one: CGRect, _ other: CGRect) -> Bool {
      one.insetBy(dx: -1, dy: -1).contains(other) && other.insetBy(dx: -1, dy: -1).contains(one)
    }

    private struct Window {
      let number: CGWindowID?
      let owner: pid_t?
      let ownerName: String?
      let level: Int?
      let place: CGRect?
      /// Also `true` if macOS does not say it.
      let canBeSeen: Bool

      init(_ raw: [String: Any]) {
        func number(_ key: CFString) -> NSNumber? { raw[key as String] as? NSNumber }
        self.number = number(kCGWindowNumber)?.uint32Value
        owner = number(kCGWindowOwnerPID)?.int32Value
        ownerName = raw[kCGWindowOwnerName as String] as? String
        level = number(kCGWindowLayer)?.intValue
        place = (raw[kCGWindowBounds as String] as? NSDictionary)
          .flatMap { CGRect(dictionaryRepresentation: $0) }
        canBeSeen = number(kCGWindowAlpha).map { $0.doubleValue > 0 } ?? true
      }

      func meets(_ question: CGRect) -> Bool { place?.intersects(question) ?? true }
    }

    private static let windowServer =
      "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/Resources/WindowServer"
    private static let dock = "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock"

    /// The menu bar, the pointer and the Dock always lie above other windows. Their names prove
    /// nothing, because every program chooses its own, so the place of the program counts.
    private static func isPartOfTheScreen(
      _ window: Window, _ program: (pid_t) -> String?
    ) -> Bool {
      guard let level = window.level.flatMap(CGWindowLevel.init(exactly:)) else { return false }
      let keys: [CGWindowLevelKey] =
        switch window.owner.flatMap(program) {
        case windowServer: [.mainMenuWindow, .cursorWindow]
        case dock: [.dockWindow]
        default: []
        }
      return keys.contains { CGWindowLevelForKey($0) == level }
    }

    static func program(of process: pid_t) -> String? {
      var path = [UInt8](repeating: 0, count: Int(4 * MAXPATHLEN))
      let length = proc_pidpath(process, &path, UInt32(path.count))
      return length > 0 ? String(decoding: path.prefix(Int(length)), as: UTF8.self) : nil
    }
  }
#endif
