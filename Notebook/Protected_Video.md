# Protected video

Large streaming services refuse a Chromium build without a paid certification, but serve Apple's protection to any WebKit page. Shaar therefore opens their players in WebKit (#4096). The work lands in parts; this note describes what is built.

## Which engine shows an address

`PageEngineRules` in `BrowserCore` decides, and has no side effects.

- `ProtectedVideoSites` lists players by exact host, ignoring a leading `www.`, and by path where a player shares its host with a shop. A service's other hosts stay in Chromium. In particular, other sites sign people in through some of them, and those pages must finish in the engine where they started.
- The user's choice for a site wins over the list. A choice made on a listed player covers every player of that service; any other choice covers one host.
- A submitted form stays where it is, because what it sends cannot move.
- A popup keeps the engine of the page that opened it, so the two pages stay connected.
- A WebKit page stays in WebKit while it navigates itself, so a sign-in that passes through another site returns to the same cookies.

Only the usual port counts as a player. The address's real host decides, never the user name in front of it.

## The WebKit page

`WebKitTabs` holds the WebKit pages of one window. Its switch, `isEnabled`, is off and nothing in the app opens a page yet. `ChromiumPage` asks `BrowserEngine.pageView(for:)` for the view, which picks it by tab.

A WebKit tab is an ordinary tab in the session, but it is never in `BrowserEngine.liveTabs`. Whatever needs a live Chromium tab is therefore off for it without a check of its own: Inspector, developer tools, site controls, sleeping, automatic floating video and the media controls with mute. Extensions, printing and saving the page are disabled while it is selected. Find says only whether a match exists, because WebKit gives no count.

- Each profile has one lasting `WKWebsiteDataStore`, identified by the profile. `WebKitStores.removeStore(forProfile:)` deletes it; deleting a profile does not call it yet. Private windows get a store in memory, and `open` refuses them until they are connected.
- WebKit reports the next page's address while the current page still shows. Another site's address reaches the window only when its page arrives, so a site cannot show its own content under that address. A popup starts as `about:blank` for the same reason.
- WebKit requires an answer to every dialog and permission question. Questions that are open when a page navigates, fails or closes get a refusal.
- Downloads use the profile's download folder, carry the `.part` extension until they finish, and are marked as coming from the web. They belong to the window that started them, so closing the window cancels them.
- A page that cannot be loaded and a page whose process ended use the same recovery view, with different words.

Related: [[Media_Playback]], [[Browser_Architecture]], [[Download_Library]], [[Find_In_Page]].
