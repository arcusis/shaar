// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import WebKit

/// What WebKit offers under names that no public header declares. The App Store does not allow
/// them, so its build has none of it. Each one is looked up first, because macOS may drop it.
@MainActor
enum WebKitPrivateInterface {
  #if SHAAR_APPSTORE
    static func allowPictureInPicture(in preferences: NSObject) {}
    static let canMute = false
    static func setMuted(_ muted: Bool, for view: NSObject) {}
  #else
    private typealias SetMutedState = @convention(c) (NSObject, Selector, UInt) -> Void
    private static let setMutedState = NSSelectorFromString("_setPageMuted:")
    private static let mutedStateKey = "_mediaMutedState"
    /// The other parts of the state belong to the camera, the microphone and the shared screen.
    private static let audio: UInt = 1

    /// Off in every app but Apple's own. The page's button for it is missing then.
    static func allowPictureInPicture(in preferences: NSObject) {
      let setter = NSSelectorFromString("_setAllowsPictureInPictureMediaPlayback:")
      guard preferences.responds(to: setter) else { return }
      preferences.setValue(true, forKey: "allowsPictureInPictureMediaPlayback")
    }

    static let canMute = canMute(WKWebView.self)

    private static func canMute(_ view: NSObject.Type) -> Bool {
      view.instancesRespond(to: setMutedState)
        && view.instancesRespond(to: NSSelectorFromString(mutedStateKey))
    }

    /// The page stays muted when it goes to another address.
    static func setMuted(_ muted: Bool, for view: NSObject) {
      guard canMute(type(of: view)) else { return }
      let state = view.value(forKey: mutedStateKey) as? UInt ?? 0
      let set = unsafeBitCast(view.method(for: setMutedState), to: SetMutedState.self)
      set(view, setMutedState, muted ? state | audio : state & ~audio)
    }
  #endif
}
