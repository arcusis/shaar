# Protected video

Many streaming services refuse a Chromium build without a paid certification. Some of them also serve Apple's protection, which a WebKit page can play. Shaar therefore opens their players in WebKit (#4096). Whether a service accepts WebKit inside an app is its own decision and can change. The work lands in parts; this note describes what is built.

## Which engine shows an address

`PageEngineRules` in `BrowserCore` decides, and has no side effects.

- `ProtectedVideoSites` lists players by exact host, ignoring a leading `www.`, and by path where a player shares its host with a shop. A service's other hosts stay in Chromium. In particular, other sites sign people in through some of them, and those pages must finish in the engine where they started.
- No service in the list has been tried in Shaar with an account. For DAZN, Hotstar, Rakuten TV, SkyShowtime, NOW, Hulu, Peacock, Apple TV and the Amazon stores of Brazil and Mexico no report of playback in another app with WebKit was found either. The app and the release notes therefore promise no service by name.
- One switch in Settings, Privacy turns the list off for the whole app. It is on by default. While the saved preferences cannot be read, the list counts as off.
- The user's choice for a site wins over the list. A choice made on a listed player covers every player of that service; any other choice covers one host.
- A submitted form stays where it is, because what it sends cannot move.
- A popup keeps the engine of the page that opened it, so the two pages stay connected. A link that opens in a tab of its own (Command-click, Shift-Command-click, middle button) keeps it too, so the sign-in stays. WebKit leaves these clicks to the app. Shift-click alone opens the link in the same tab, where Chromium opens a window.
- A WebKit page stays in WebKit while it navigates itself, so a sign-in that passes through another site returns to the same cookies.

Only the usual port counts as a player. The address's real host decides, never the user name in front of it.

## When a tab changes its engine

`BrowserEngineChoice.swift` applies the rules in ordinary browser windows. Private windows stay in Chromium for now. The small window for links from other apps and account sign-in windows always use it: they create their `WebKitTabs` without `isEnabled`.

- **Shaar opens the address.** A new, restored, reopened, duplicated or moved tab is given its engine when `reconcile()` opens its page. An address typed or chosen in an open tab can change the engine of that tab.
- **A page goes there itself.** WebKit pages stay in WebKit, except for plain http. A Chromium page moves only as described below.
- **Changing** keeps the tab with its place, folder, split and pin, and replaces its page. A Chromium page may first ask "Leave this page?"; if the user stays, or the question runs out, nothing changes. WebKit has no such question in its public interface. At a quit these pages are therefore not asked and not counted in the time that Chromium's pages have to ask ([[BeforeUnload_Quit]]). They report to the window directly, so a cancelled quit has nothing to hand over for them.
- **Plain http** stays out of WebKit while the profile requires secure connections. Only Chromium shows Shaar's question about an insecure page; WebKit would end on an empty page. Such a profile uses WebKit's `errorOnFailure` policy: with `userMediatedFallbackToHTTP` WebKit reported no error for a secure page that could not be loaded, and the tab showed no message. When a WebKit page links, redirects or opens a popup to a plain address, that tab goes to Chromium with the address, without what a form sent. It then stays there until Shaar opens an address in it, because Chromium may turn the address into https again.
- **Back** crosses the change once: it opens the page before the change again. Anything older in the other engine is lost, and then Back is disabled.

### Links in Chromium

The engine reports a page only after it has arrived, and does not say whether a form or a link brought it. So a page moves by itself only when all of this is true:

- It is a listed player, or a site that the user chose for WebKit.
- The tab, and the tab that opened it, showed no other page of the same company since Shaar last opened an address there. A sign-in may be under way in such a tab (`ChromiumVisit`).
- The page answers within one second that it is this address, was opened by a link or redirect, and has no opener. An error page and a certificate warning show another address; a reload and a history step say so (`PageArrival`).
- The tab, the page and the user's choice are still the same when the answer arrives.
- It did not move already since Shaar last opened an address there. Two engines can therefore not send a tab back and forth.

A player page that may not move by itself stays in Chromium and gets an offer above the page: "Open in macOS Web Engine". This is the usual way from a company's ordinary site to its player, for example from a shop to its film section. Shaar cannot tell whether a sign-in happened on the way, so the user decides, and "Leave this page?" still comes first. The site's rule stays as it is. "Dismiss" hides the offer for that service in that tab.

**What remains open:** a form on another company's site that sends straight to a player page looks like a link. Such a page moves to WebKit and opens there without what the form sent. This has not been checked for every listed service.

An engine callback could close this. It would have to be asked at the start of a main-frame navigation and at each redirect, before anything is sent, and report the address, the method and whether a form started it, whether the user or a page started it, whether the page has an opener, and whether it is a reload or a history step. Without an answer the navigation has to stay in Chromium.

### The notice

The first page of a service that opens in WebKit in a profile shows a bar above the page (`PageEngineNoticeBar`). It never takes the keyboard. Its button keeps the site in Chromium from then on. The notice counts as seen when the bar is on the screen, so a tab that opened behind and closed again does not use it up. Settings lists every site with a choice.

The row of a tab in the sidebar has a small mark while its page is in WebKit. A tab in Split View and a Favorite have none.

WebKit itself pauses a video when its page is hidden and the video has no sound that can be heard: no audio track, muted by the page, or volume zero. It goes on when the tab returns. A video with sound plays on in the background. Muting the tab in Shaar is not the page's own mute. Newer WebKit also refuses sound that starts in a hidden page, except shortly after the page's last sound ended, as in a playlist (read in its source).

On macOS 27.3 the next protected title of a playlist got its licence and played on behind another tab and behind Split View. The page made a new key system for it; in a plain WebKit page a kept key system failed at the second title, also on the screen. macOS 26 is not tested: its WebKit holds back the request for the key system while the page is in no window (read in its source).

### Protected video that plays in neither engine

`WebKitProtectedVideoWatch` looks at clips that report themselves as encrypted on a page in WebKit. A clip that has an error, or that should play and stands still for 20 seconds, gets a notice above the page with "Open in Safari" instead of only a black picture. The notice goes when the clip plays after all, or with the next page. About every tenth start of a public live stream stands still in WebKit although it has data, in a plain WebKit window as well. Waiting for 60 seconds did not help, a pause did in 5 of 5 cases. So Shaar pauses and plays a clip that has data and stands still for 5 seconds, once per stream and never a clip that is paused. A clip that never reports itself as encrypted, for example because the service refused before that and shows its own message, is not noticed. In Chromium the page is offered WebKit first.

### Open This Site in macOS Web Engine

The site controls of a Chromium page offer this for every site, because protected video on a site that is not on the list fails without a word. It moves the tab and saves the choice, as "Add a website" in Settings does. The notice then shows again even if the profile has seen it, because its button is the quickest way back. The choice is saved only once the page has closed: a user who answers "Leave this page?" with Stay has changed nothing. The row is missing where WebKit may not open the address: other addresses than http and https, plain http while the profile requires secure connections, private windows and the small window for links.

## The WebKit page

`WebKitTabs` holds the WebKit pages of one window. `ChromiumPage` asks `BrowserEngine.pageView(for:)` for the view, which picks it by tab. SwiftUI asks again only when something it reads has changed, so `InspectorPage` reads whether WebKit has the tab and hands that on. Without it, a tab that changes its engine keeps an empty page.

A WebKit tab is an ordinary tab in the session, but it is never in `BrowserEngine.liveTabs`. Whatever needs a live Chromium tab is therefore off for it without a check of its own: Inspector, developer tools, site controls, sleeping and automatic floating video. Extensions, printing and saving the page are disabled while it is selected. Find says only whether a match exists, because WebKit gives no count.

- In Split View, Chromium has to show one of its pages even while the selected half is in WebKit. Without that, Chromium shows the page in a window of its own that nobody sees, and the half beside the WebKit page stays empty although its page reports that it is visible. `chromiumPageToShow` picks the page, `reconcile()` asks for it, and `applyNativeActivation` does not select a page because of the answer to that request.
- A split that changes its panes can leave a page in a container that shows another tab by now. Chromium's pages return to their place after each activation. A WebKit page is never activated, so the container itself hands it to the pane that shows its tab.
- WebKit makes its own window when a page goes fullscreen. The hidden setting for "a window of its own" ([[HTML5_Fullscreen_Video]]) therefore changes nothing for these pages.
- Each profile has one lasting `WKWebsiteDataStore`, identified by the profile. Private windows get a store in memory, and `open` refuses them until they are connected.
- "Clear Site Data" and "Clear Cache" for a profile, and the same actions for one site, also clear WebKit's data of that kind. They cover all time, as they do in Chromium. WebKit ignores a request to remove only the cookies of one site's record, so those are deleted one by one.
- Deleting a profile deletes its store. WebKit refuses while it still holds the store, so `WebKitProfileData` tries for a few seconds and then again after the next start. The store of a profile that exists is never touched.
- WebKit reports the next page's address while the current page still shows. Another site's address reaches the window only when its page arrives, so a site cannot show its own content under that address. A popup starts as `about:blank` for the same reason.
- WebKit requires an answer to every dialog and permission question. Questions that are open when a page navigates, fails or closes get a refusal.
- WebKit ends a page only when its view is freed, and AppKit may hold the view longer than the tab. Closing a tab therefore loads an empty page into it, which ends the scripts and the video at once.
- During fullscreen WebKit moves the view into a window of its own and leaves a placeholder. Taking the view away then can crash. So a closed tab stops its sound at once, asks WebKit to leave fullscreen, and ends its page only when the view is back. It asks only once WebKit is in fullscreen: a request during the way in left the window on screen without a tab. The window has the keyboard, so `NativeBrowserHost` looks up the browser window behind it, and commands that show something there leave fullscreen first. No container takes the view during fullscreen either.
- Downloads use the profile's download folder, carry the `.part` extension until they finish, and are marked as coming from the web. They belong to the window that started them, so closing the window cancels them.
- Chromium keeps the history of both engines. `WebKitVisitLog` gives each new document one visit with the time it arrived, and saves it a second after the page has loaded. WebKit reports the title just after the end of the load, and scripts often change it then. A visit that still waits is saved at once when its tab or window closes and when Shaar quits, and it is dropped when the history of its profile is cleared. A reload adds nothing, and a move inside the page (`pushState`) adds nothing either, so the parts of a service that never load a new document are missing from History.
- The sidebar player for a page that is not on screen has only the title, Pause or Play, and mute (`WebKitBackgroundPlayback`). WebKit does not report when playback starts or stops, so a page is asked when it leaves the screen, when its title or address changes or a load ends, and then every three seconds while it plays and for one more minute. The minute lets the player come back by itself after a gap between two episodes or tracks. An answer counts only for the document that was asked: one that comes after the page went on to the next document is dropped, and the new document is asked. The question is a script that reads the page's media session and its clips. `requestMediaPlaybackState` says playing for a clip that never played, and paused as soon as one of several clips is. A silent video counts as playing. Not found are a video inside a frame of the page, and a clip outside the document when another one stopped after it started. A video that starts later than that without any such change is not noticed. Pause suspends all playback of the page. The suspension ends when the tab is on screen again, and then the video stays paused and the site's own button works.
- WebKit has no public interface for muting a page or for allowing Picture in Picture. `WebKitPrivateInterface` holds the two private calls, looks each one up before use, and is empty in the App Store build (`SHAAR_APPSTORE`). Outside the App Store the sidebar player can mute the page, a muted tab stays muted in either engine, and the page's own Picture in Picture button works. Shaar does not float the video by itself when its tab is left. A macOS update can remove these calls. Nothing crashes then: Shaar does not make a call that is missing, the page's Picture in Picture button is gone, and mute works as in the App Store build.
- In the App Store build no sound starts by itself in a tab that the user muted: the page is created with `mediaTypesRequiringUserActionForPlayback = .audio`, so a clip with sound waits for a press in the page, and a silent one plays. The notice says so each time such a tab opens in WebKit. After the press the page is audible although the tab was muted in Chromium. In both builds the tab remembers that it was muted (`BrowserTab.soundNeedsPress`), so that it stays silent after a restart, and it is muted again when it returns to Chromium.
- WebKit has no public interface for a page's icon. Loading the icon separately would mean decoding a file from the web outside the page's process, so the tab shows the icon that Chromium loaded for the site before, or the placeholder.
- A tab that a page opened only for a file closes when the download starts.
- A site that asks for a sign-in of the server itself (HTTP authentication) shows its error page. Chromium asks for the name and password.
- A page that cannot be loaded and a page whose process ended use the same recovery view, with different words.

Related: [[Media_Playback]], [[Browser_Architecture]], [[Download_Library]], [[Find_In_Page]].
