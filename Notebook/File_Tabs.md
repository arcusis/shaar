# File tabs

File > Open File, Finder Open With and dropping a file on a window open the file as a `file:` tab and restore it after relaunch ([#3857](https://github.com/arcusis/shaar/issues/3857)). All three end in `BrowserStore.perform(.open(url))`, which calls `BrowserSession.open(_:fileBookmark:)`. File > Open File configures its `NSOpenPanel` through `NativeBrowserHost.configureOpenFilePanel` with localized `"Open File"` / `"Open"` copy instead of upload wording ([#3998](https://github.com/arcusis/shaar/issues/3998)). `scripts/bundle-app.sh` registers `Web Page` (`public.html`, `public.xhtml`, `com.apple.web-internet-location`) and `PDF Document` (`com.adobe.pdf`) in `CFBundleDocumentTypes` with role `Viewer` and `LSHandlerRank` `Alternate`, so Finder Open With offers Shaar without taking over default document ownership ([#4060](https://github.com/arcusis/shaar/issues/4060)).

For Finder and Launch Services document opens (`kAEOpenDocuments`), `NativeBrowserHost` installs itself as `NSApp.delegate` in `runtime.onReady`—after Chromium instantiates `NSApp` and before `[NSApp run]` / `finishLaunching` replaces `kCoreEventClass` Apple-event handlers—and implements `application(_:open:)` plus `applicationShouldOpenUntitledFile(_:)` / `applicationShouldHandleReopen(_:hasVisibleWindows:)`. Because `CFBundleDocumentTypes` declares `public.html` without an `NSDocumentClass`, leaving `NSApp.delegate` unset caused AppKit's core-event handler to fall through to `NSDocumentController` and show a "cannot open files in the 'Web Page' format" alert both on launch and while running ([#4030](https://github.com/arcusis/shaar/issues/4030)). When `applicationShouldHandleReopen(_:hasVisibleWindows:)` fires with visible windows and neither first-run setup nor the launch splash is active, it returns `true` so Dock clicks do not pull the main browser window over update, Mini, or Private windows; while first-run setup or launch presentation is active, reopen raises only the setup window (when visible) and returns `false` without revealing hidden browser windows.

## What counts as a file URL

`NavigationInput.isLocalFileURL` accepts `file:` with an empty or `localhost` host, no credentials, port, query or fragment, and a path that names a file (no trailing slash, not the root). Everything else keeps the old rule: `NavigationInput.isWebURL` for `open`, and `BrowserSession.isPersistableURL` (web, DevTools frontend, `about:blank`) for favorites and native popups. Ordinary tabs and closed tabs validate with `isPersistableTabURL`, which adds local files. `updateTab` accepts a file URL only for a tab that is already a file tab, so a web page cannot move a tab onto the local disk.

## Persistence

`BrowserTab.fileBookmark` holds security-scoped bookmark data, encoded only when present and dropped on decode for a non-file URL. It travels with the tab through reopen-closed-tab, window transfer, duplicate and shared pin definitions. Navigating a file tab to another file clears it, and `BrowserStore.nativeTabChanged` mints a fresh one while the old scope is still open. The tab title falls back to the file name instead of the full path.

`FileTabAccess` (ArcusisBrowser) owns bookmark creation, resolution and the held access scope per tab. When the engine opens a restored tab, `BrowserStore.launchURL(for:)` resolves the bookmark, starts access and returns the current location, which follows a moved file. A stale bookmark is recreated on the next navigation event. Scopes are released when the tab leaves the session. `FileBookmarking` is injected, so tests need no sandbox.

## Engine boundary

Default `shaar_tab_open` keeps calling `shaar::navigation::ValidateURL` and `Navigate`, so `file:` URLs remain rejected for ordinary callers. Starting in engine ABI minor 26, a separate optional `shaar_tab_open_file` export uses `ValidateOpenTabURL` and `OpenTabURL` so only explicit host-initiated local file opens (empty or `localhost` host, no credentials, port, query, fragment, traversal segments, or encoded `%00`/`%2e`/`%2f`/`%5c` bytes, non-directory path) can open as tabs ([#3993](https://github.com/arcusis/shaar/issues/3993)). `SHAAR_OP_TAB_NAVIGATE` continues to reject `file:`. This layer change takes effect once a new engine archive is built and pinned.

## Private windows

Private windows reject `file:` URLs at the bridge boundary (`ChromiumPrivateBrowsing.mm`) and in `SHAAR_OP_TAB_NAVIGATE`, so local files are never opened inside private windows.

## Tests

`FileTabSessionTests` (BrowserCore) covers validation, rejected schemes, the session file round trip, pins, closed tabs and transfer. `FileTabStoreTests` (BrowserApp) routes each entry point to an open tab, checks the private window, resolution, release and refresh. `test_bundle_app.py` (BundleScriptTests) checks the `CFBundleDocumentTypes` entries for web pages and PDF documents.

Tab open/transfer failure notices in `BrowserEngine` are scoped to the failing tab ID (`setTabNotice`/`clearTabNotice`) so they clear when switching away, closing, or opening the tab while window-level notices persist (#3993). Mid-load normal reload only restarts pending navigations for web URLs and `about:blank`, falling back to `reloadTabID` for local `file:` tabs (#3993).

## Engine ABI and bridge routing

Regular-window local file tabs open through `ARCShaarRuntime.openFileTabID:profileID:windowID:url:error:`, which calls the optional `shaar_tab_open_file` export (ABI minor 26+, Engine 69) after validating the URL with `ARCIsAllowedLocalFileURL` and rejecting private identities. Older engines (`abi_minor < 26` or symbol absent) fail with `SHAAR_UNSUPPORTED_CAPABILITY` with no fallback to `shaar_tab_open`. `BrowserEngine.openNativeTab(id:profile:url:)` shares this routing across regular tab materialization, window transfers, reopen-closed-tab, duplicate, profile reassignment, and failed/restarted reloads. External file drops are disabled in private windows (`BrowserExternalDrop`, `BrowserWindow`), and `ChromiumPrivateBrowsing.mm` rejects `file:` URLs. `LocalFileTabProbe` (`scripts/test-local-file-tabs.py`) verifies HTML, PDF, Unicode filenames, reload, duplicate, reopen, sleeping-tab wake, and private-window rejection against Engine 69+.

Related: [[Dropped_File_Tab_Provenance]], [[Engine_MAS_Build]], [[Session_Durability]].
