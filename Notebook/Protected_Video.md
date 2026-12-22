# Protected video

Large streaming services refuse a Chromium build without a paid certification, but serve Apple's protection to any WebKit page. Shaar therefore opens their players in WebKit (#4096). The work lands in parts; this note describes what is built.

## Which engine shows an address

`PageEngineRules` in `BrowserCore` decides, and has no side effects.

- `ProtectedVideoSites` lists players by exact host, ignoring a leading `www.`, and by path where a player shares its host with a shop. A service's other hosts stay in Chromium. In particular, other sites sign people in through some of them, and those pages must finish in the engine where they started.
- One switch in Settings, Privacy turns the list off for the whole app. It is on by default. While the saved preferences cannot be read, the list counts as off.
- The user's choice for a site wins over the list. A choice made on a listed player covers every player of that service; any other choice covers one host.
- A submitted form stays where it is, because what it sends cannot move.
- A popup keeps the engine of the page that opened it, so the two pages stay connected.
- A WebKit page stays in WebKit while it navigates itself, so a sign-in that passes through another site returns to the same cookies.

Only the usual port counts as a player. The address's real host decides, never the user name in front of it.

## When a tab changes its engine

`BrowserEngineChoice.swift` applies the rules in ordinary browser windows. Private windows stay in Chromium for now. The small window for links from other apps and account sign-in windows always use it: they create their `WebKitTabs` without `isEnabled`.

- **Shaar opens the address.** A new, restored, reopened, duplicated or moved tab is given its engine when `reconcile()` opens its page. An address typed or chosen in an open tab can change the engine of that tab.
- **A page goes there itself.** WebKit pages stay in WebKit, except for plain http. A Chromium page moves only as described below.
- **Changing** keeps the tab with its place, folder, split and pin, and replaces its page. A Chromium page may first ask "Leave this page?"; if the user stays, nothing changes. WebKit has no such question in its public interface.
- **Plain http** stays out of WebKit while the profile requires secure connections. Only Chromium shows Shaar's question about an insecure page; WebKit would end on an empty page. Such a profile uses WebKit's `errorOnFailure` policy: with `userMediatedFallbackToHTTP` WebKit reported no error for a secure page that could not be loaded, and the tab showed no message. When a WebKit page links, redirects or opens a popup to a plain address, that tab goes to Chromium with the address, without what a form sent. It then stays there until Shaar opens an address in it, because Chromium may turn the address into https again.
- **Back** crosses the change once: it opens the page before the change again. Anything older in the other engine is lost, and then Back is disabled.

### Links in Chromium

The engine reports a page only after it has arrived, and does not say whether a form or a link brought it. So a page moves by itself only when all of this is true:

- It is a listed player, or a site that the user chose for WebKit.
- The tab, and the tab that opened it, showed no other page of the same company since Shaar last opened an address there. A sign-in may be under way in such a tab (`ChromiumVisit`).
- The page answers within one second that it is this address, was opened by a link or redirect, and has no opener. An error page and a certificate warning show another address; a reload and a history step say so (`PageArrival`).
- The tab, the page and the user's choice are still the same when the answer arrives.
- It did not move already since Shaar last opened an address there. Two engines can therefore not send a tab back and forth.

**What remains open:** a form on another company's site that sends straight to a player page looks like a link. Such a page moves to WebKit and opens there without what the form sent. This has not been checked for every listed service.

An engine callback could close this. It would have to be asked at the start of a main-frame navigation and at each redirect, before anything is sent, and report the address, the method and whether a form started it, whether the user or a page started it, whether the page has an opener, and whether it is a reload or a history step. Without an answer the navigation has to stay in Chromium.

### The notice

The first page of a service that opens in WebKit in a profile shows a bar above the page (`PageEngineNoticeBar`). It never takes the keyboard. Its button keeps the site in Chromium from then on. Settings lists every site with a choice.

## The WebKit page

`WebKitTabs` holds the WebKit pages of one window. `ChromiumPage` asks `BrowserEngine.pageView(for:)` for the view, which picks it by tab. SwiftUI asks again only when something it reads has changed, so `InspectorPage` reads whether WebKit has the tab and hands that on. Without it, a tab that changes its engine keeps an empty page.

A WebKit tab is an ordinary tab in the session, but it is never in `BrowserEngine.liveTabs`. Whatever needs a live Chromium tab is therefore off for it without a check of its own: Inspector, developer tools, site controls, sleeping and automatic floating video. Extensions, printing and saving the page are disabled while it is selected. Find says only whether a match exists, because WebKit gives no count.

- In Split View, Chromium has to show one of its pages even while the selected half is in WebKit. Without that, Chromium shows the page in a window of its own that nobody sees, and the half beside the WebKit page stays empty although its page reports that it is visible. `chromiumPageToShow` picks the page, `reconcile()` asks for it, and `applyNativeActivation` does not select a page because of the answer to that request.
- A split that changes its panes can leave a page in a container that shows another tab by now. Chromium's pages return to their place after each activation. A WebKit page is never activated, so the container itself hands it to the pane that shows its tab.
- Each profile has one lasting `WKWebsiteDataStore`, identified by the profile. Private windows get a store in memory, and `open` refuses them until they are connected.
- "Clear Site Data" and "Clear Cache" for a profile, and the same actions for one site, also clear WebKit's data of that kind. They cover all time, as they do in Chromium. WebKit ignores a request to remove only the cookies of one site's record, so those are deleted one by one.
- Deleting a profile deletes its store. WebKit refuses while it still holds the store, so `WebKitProfileData` tries for a few seconds and then again after the next start. The store of a profile that exists is never touched.
- WebKit reports the next page's address while the current page still shows. Another site's address reaches the window only when its page arrives, so a site cannot show its own content under that address. A popup starts as `about:blank` for the same reason.
- WebKit requires an answer to every dialog and permission question. Questions that are open when a page navigates, fails or closes get a refusal.
- WebKit ends a page only when its view is freed, and AppKit may hold the view longer than the tab. Closing a tab therefore loads an empty page into it, which ends the scripts and the video at once.
- Downloads use the profile's download folder, carry the `.part` extension until they finish, and are marked as coming from the web. They belong to the window that started them, so closing the window cancels them.
- Chromium keeps the history of both engines. `WebKitVisitLog` gives each new document one visit with the time it arrived, and saves it a second after the page has loaded. WebKit reports the title just after the end of the load, and scripts often change it then. A visit that still waits is saved at once when its tab or window closes and when Shaar quits, and it is dropped when the history of its profile is cleared. A reload adds nothing, and a move inside the page (`pushState`) adds nothing either, so the parts of a service that never load a new document are missing from History.
- The sidebar player for a page that is not on screen has only the title and Pause or Play (`WebKitBackgroundPlayback`). WebKit does not report when playback starts or stops, so a page is asked when it leaves the screen, when its title or address changes or a load ends, and then every three seconds while it plays and for one more minute. The minute lets the player come back by itself after a gap between two episodes or tracks. The question is a script that reads the page's media session and its clips. `requestMediaPlaybackState` says playing for a clip that never played, and paused as soon as one of several clips is. A silent video counts as playing. Not found are a video inside a frame of the page, and a clip outside the document when another one stopped after it started. A video that starts later than that without any such change is not noticed. Pause suspends all playback of the page. The suspension ends when the tab is on screen again, and then the video stays paused and the site's own button works.
- WebKit has no public interface for a page's icon or for muting a page. Loading the icon separately would mean decoding a file from the web outside the page's process, so the tab shows the icon that Chromium loaded for the site before, or the placeholder.
- A page that cannot be loaded and a page whose process ended use the same recovery view, with different words.

Related: [[Media_Playback]], [[Browser_Architecture]], [[Download_Library]], [[Find_In_Page]].
