# Private browsing

Each private window belongs to an off-the-record session scoped to its source Profile. Private windows of one profile share its temporary cookies and storage, and closing the last of them releases the session. Regular windows keep their persistent profiles. Private tabs and cookie allowances are not written to Shaar's workspace or preferences.

The native host owns the store of a private window. Views and editable bindings keep weak references to it, and the page adapter carries window and context IDs instead of the model, so cached SwiftUI actions cannot extend its lifetime. Confirmed closure ends field editing, removes the hosting view's SwiftUI root and only then clears the store. The host hears of a confirmed close synchronously; native teardown stays queued.

New tabs show a native start page with the search command and the protection status that the engine reports. `about:blank` is an internal placeholder. When an interstitial's "Back to safety" has no earlier page and Chromium goes to its New Tab page, `PrivatePageSession` redirects the tab to `about:blank`, so the start page returns.

## Protections

The engine opens every session with these rules, and `ARCPrivateProtectionsAreActive` compares its status with them before a window opens. A missing engine function or a failed readback means no window.

- cookies and site storage blocked, or third-party cookies blocked where websites may save;
- HTTPS-only mode, and a warning with **Try HTTPS**, **Continue with HTTP** and **Cancel** for an address typed with `http`;
- no referrer to other sites;
- WebRTC limited to `disable_non_proxied_udp`, without exceptions;
- no extensions;
- the bundled tracker list (`Privacy/tracker-domains.json`) installed and not empty.

Before Shaar opens an address, it also blocks camera, microphone, location and notifications for that origin.

## Cookies and data of websites

**Settings > Privacy & Security > Private Windows** decides whether websites may save cookies and data in private windows (`PrivateWindowPreferences`). They may until the user chooses **Block for every site**. The choice counts for every profile. It is read when the first private window of a profile opens and holds until the last one of that profile closed, so an open page does not lose its data.

This needs an engine with `shaar_private_session_site_data` (ABI 1.34). With an older one Settings offers no choice, and private windows block what websites save.

- A session opens with the strict rule. `createPrivateContextID` calls the function once, right after that. If the engine refuses, the strict rule stays.
- Where websites may save, **Allow cookies for this site** is on, and turning it off blocks the site until the last private window of the profile closes.
- Under the strict rule, **Allow cookies for this site** allows the exact selected origin. Private windows of the same profile share the setting, and closing the window that granted it takes it back. Reload after changing it, because Chromium caches storage decisions in open documents. Taking it back blocks access but does not delete data, which goes with the session.

## Tabs, folders and Spaces

A private window has tabs, folders, Split View and Spaces, all in memory. It has no pinned tabs and no Favorites, because all its pages end with it: `BrowserStore.keepsPages` is false there. A new folder stands among the tabs, and a tab held over another tab makes a folder of both. The menu of a Space has no **Set Profile**: a private window belongs to one profile.

## Outside the window

A private page is not offered to Handoff (`BrowserHandoff.publishedURL`). The Inspector's Copy for AI puts its element screenshot on the pasteboard only and writes no file in the cache.

## Verification

`bash scripts/test-engine.sh --private-window` runs ordinary and private loopback checks in an initial and a restart run, with every window hidden. It covers cookies and storage, allow and revoke, denied permissions, a tracker request, separation from the ordinary profile and private history. CI repeats it at least three times, and every repetition has to pass. The window scenario `private_site_data` ([[Real_Window_Tests]]) searches the files of the data folder for what a private page saved.

These checks do not establish behavior on real sites, physical input or the signed release.

Related: [[Site_Control_Center]], [[Engine_Interop_Boundary]], [[Source_And_Native_Verification]].
