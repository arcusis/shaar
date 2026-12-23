# SwiftUI DevTools retirement

The SwiftUI DevTools shell and panels are retired. The grouped removals shipped in PRs #1592, #1595, and #1599. Shaar Inspector remains available from the browser, and F12 / Option-Command-I open Chromium's docked DevTools.

## Feature destinations

- Viewports emulation and network rules are provided by the Chromium DevTools overlay.
- Copy for agent is provided by the Chromium DevTools overlay.
- The server log tap is the Server log panel in the overlay. Its lines appear in the Chromium Console; see [[Shaar_DevTools_Server_Log]].
- Framework inspection is provided by the React, Vue, and Angular extensions in the overlay.
- Chromium's built-in panels provide Console, Network, Application, Sources, Performance, Memory, Coverage, and the standard Elements and diagnostics tools.
- The Shaar-only repro capture and export flow, WebKit comparison, custom panel shell and layout preferences, and other SwiftUI-only panel workflows are retired without a replacement.
- Shaar Inspector remains separate, including its DOM and style inspection, source actions, and agent assistance.

Keep hidden verification in `ShaarVerification`, outside the shipping target. The F12 route smoke must prove that the hidden Chromium DevTools dock opens while all windows stay hidden. Inspector probes continue to cover Shaar Inspector. Test the shipping bundle before claiming runtime support; fixtures and transport tests alone are insufficient.

## Native overlay boundaries

The Chromium overlay owns the DevTools UI and panel interactions. The app keeps only its F12 / Option-Command-I routing and Shaar Inspector integration. Do not restore SwiftUI panel routes, settings, or persisted panel layout defaults. Native Chromium behavior stays in the pinned engine patches; app-side code must not recreate web APIs with injected page scripts or page-visible signaling.

## Dead code removed

The retired panels left unused code in `Sources/ArcusisBrowser`, removed with their tests in #3850: the local console HTTP client and log reader, the source map, source formatter and source resolver, the Inspector source loader, `ShaarElementVisibility`, and the route performance budget store, registry and badge. The `.shaar/budgets.json` format and its note are gone with them; nothing wrote a budget result, so the badge never showed. The unused verification entry points `grantProbeGeolocationInTabID`, `probePrivateNetworkControlsForTabID` and `privatePrivacyStatusForProbeTabID` are gone from `ChromiumBridgeVerification`.

Helpers that only tests called are gone or now used by the live path. `BrowserHistoryEntry.init` and the first-run default-browser failure now call the tested helpers. `WebsitePermissionPersistence` and the Microsoft sign-in page predicates and email script are deleted; the sign-in watcher reads accounts only from signed-in pages.

The second pass of #3850 removed the unused half of the Swift ABI client. `Sources/ShaarEngineABI` now holds only the extensions adapter and the shared extension home; the app reaches every other engine operation through `ChromiumBridge`. Gone with their tests: the library loader and event dispatcher, the reply registry, the bookmarks, downloads, find, history, media, navigation, private session, profile, site data, storage and keychain, window and tab adapters, the DevTools adapters, and both C shims. The bridge no longer has `panelRequest` (a smaller `pageRecordRequest` for the console and the requests came back later, see [[Shaar_DevTools_Panel_Stream]]), `viewportRequest`, the `siteCookies`, `setSiteCookie` and `deleteSiteCookie` calls, or the `get` action of page zoom. The engine operations behind them stay in the series, because patches in the series are never edited here. Three `ShaarElementsShortcut` cases (`focusSearch`, `toggleVisibility`, `editAsHTML`) had no handler and are gone; only the length nudge remains.

Patch files in no manifest are no longer kept at the top of `ThirdParty/ChromiumEngine/patches`. Eighteen unreferenced ones moved to `patches/legacy/`; eleven that only tests or notes named were deleted together with the assertions on their text, since the layer carries the same change. `Tests/EnginePatchTests/test_patch_manifests.py` fails when a patch file is in no manifest. Six scripts that nothing ran were deleted: `capture-marketing-screenshots.py`, `package-shaar-engine-test.sh`, and the `test-shaar-` fullscreen, https-only, page-context and system-quit scripts.

Related: [[Shaar_DevTools_Frontend_Panel]], [[Shaar_Inspector]], [[Engine_Module_devtools]].
