# Swift and Chromium interoperability

SwiftUI and AppKit render the native interface. Web pages use the pinned Shaar Chromium framework. The [Shaar engine header](../../ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/public/shaar_engine.h) defines the C ABI. [Package.swift](../../Package.swift) gives Swift a `ChromiumBridge` module around that interface.

The adapter loads the framework, owns engine/profile/tab/window handles, returns native views, translates callbacks and validates ownership. Keep Chromium implementation details behind the adapter.

Limit Objective-C++ to the adapter. Keep feature state and UI in Swift.

The JavaScript files under `Tests/Fixtures/ProfileExtension` are authored MV3 test-extension fixtures. Media state and controls are described in [[Media_Playback]]. Swift probe code evaluates page/extension expressions for diagnostics. The application shell remains native SwiftUI/AppKit, and web pages execute their own JavaScript through Chromium.

Probe code lives in the separate `ShaarVerification` executable, and test-only engine entry points in the `ChromiumBridge.Verification` submodule that the app never imports; see [[Verification_Harness]].

Related: [[Engine_Layer]], [[Browser_Architecture]], [[Native_Window_Ownership]], [[Engine_Source_Build]], [[Source_And_Native_Verification]].
