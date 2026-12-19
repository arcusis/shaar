# File tabs

File > Open File, Finder Open With and dropping a file on a window open the file as a `file:` tab and restore it after relaunch ([#3857](https://github.com/arcusis/shaar/issues/3857)). All three end in `BrowserStore.perform(.open(url))`, which calls `BrowserSession.open(_:fileBookmark:)`.

## What counts as a file URL

`NavigationInput.isLocalFileURL` accepts `file:` with an empty or `localhost` host, no credentials, port, query or fragment, and a path that names a file (no trailing slash, not the root). Everything else keeps the old rule: `NavigationInput.isWebURL` for `open`, and `BrowserSession.isPersistableURL` (web, DevTools frontend, `about:blank`) for favorites and native popups. Ordinary tabs and closed tabs validate with `isPersistableTabURL`, which adds local files. `updateTab` accepts a file URL only for a tab that is already a file tab, so a web page cannot move a tab onto the local disk.

## Persistence

`BrowserTab.fileBookmark` holds security-scoped bookmark data, encoded only when present and dropped on decode for a non-file URL. It travels with the tab through reopen-closed-tab, window transfer, duplicate and shared pin definitions. Navigating a file tab to another file clears it, and `BrowserStore.nativeTabChanged` mints a fresh one while the old scope is still open. The tab title falls back to the file name instead of the full path.

`FileTabAccess` (ArcusisBrowser) owns bookmark creation, resolution and the held access scope per tab. When the engine opens a restored tab, `BrowserStore.launchURL(for:)` resolves the bookmark, starts access and returns the current location, which follows a moved file. A stale bookmark is recreated on the next navigation event. Scopes are released when the tab leaves the session. `FileBookmarking` is injected, so tests need no sandbox.

## Private windows

A private window opens the file in a tab but never creates a bookmark, and private sessions are never written to a `SessionFile`, so the file is not remembered after the window closes.

## External file drops

`.externalBrowserDrop(store:)` is attached to non-page surfaces (chrome, empty Spaces, loading and failure views, sidebars, notices and the find bar), never over a live web page card, so Finder drags reach Chromium's own file-input and drag handlers. `SpacePager` sets `EnvironmentValues.isSpacePagerPageActive` so inactive Spaces omit sidebar drop destinations (`SidebarDropDestinationModifier`) instead of registering off-screen AppKit drag receivers that overlap the left edge of the live page.

## Tests

`FileTabSessionTests` (BrowserCore) covers validation, rejected schemes, the session file round trip, pins, closed tabs and transfer. `FileTabStoreTests` (BrowserApp) routes each entry point to an open tab, checks the private window, resolution, release and refresh. `BrowserExternalDropTests` checks URL filtering (including trailing NUL/whitespace trimming) and verifies that live pages have no overlapping external file drop receiver while empty Spaces keep one.

Related: [[Engine_MAS_Build]], [[Session_Durability]].
