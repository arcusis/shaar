# The Shaar engine layer

The code between the app and Chromium. It lives in `ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/`, with one folder for each module, and in the numbered patches in `ThirdParty/ChromiumEngine/patches/`. In the app, `Sources/ChromiumBridge` is its only user. See [[Engine_ABI_Conventions]], [[Engine_Source_Build]] and [[Engine_Test_Strategy]].

## Why Shaar has its own layer

Shaar builds Chromium with its own layer and does not embed another browser shell.

- Every operation names the profile or the private session that it works for. There is no fallback to a default or last used profile.
- A private session has an ID of its own on every call and event, so private activity cannot be mistaken for that of the profile it came from.
- Only C crosses the boundary (`public/shaar_engine.h`). No Chromium type and no C++ exception reaches the app, so the two sides can change apart from each other and the ABI version says what fits together.

## One process for app and browser

The app loads the engine framework itself, and `shaar_engine_run` runs the AppKit loop of the app. Chromium's browser process is therefore the app process, and a page is an `NSView` that the app places in its own windows. Renderer, GPU, network and the other Chromium helpers stay separate processes. The app borrows these views and never releases them.

## Ownership

- A window of a normal Space can hold tabs of several profiles. A private window belongs to one private session for its whole life.
- One private session exists for each profile at a time, and its private windows share it.
- Windows, tabs and requests are checked against the scope of each call, before the work and again when an answer arrives later.
- Events go through one stream in order, after the change they report. A final close event comes before a handle ends.

## Page views

- Attaching moves the view of a tab into the window of Shaar. Only a selected tab, or a tab in a pane, is visible.
- A popup waits until the app has given it a window and a tab. When it is refused, times out or loses its opener, it is closed once.
- HTML fullscreen keeps the same window and view, see [[HTML5_Fullscreen_Video]].

## Page visibility

One place decides whether a page is visible, covered or hidden: `windows_tabs/shaar_page_visibility.{h,mm}`. A page that draws nothing while it is in front was marked covered or hidden by somebody else, so do not add another writer.

- `PageVisibility` belongs to one page and is its only writer. Shaar takes a page over when the app asks for its view, attaches or activates it, or accepts it as a popup. Patch `0198` makes Chromium report the place of such a page instead of writing. A docked DevTools frontend is taken over while it is docked.
- `WindowVisibility` belongs to one window and reads it again at every change.

The first match wins:

| State | Page |
| --- | --- |
| A hold, such as a capture of a hidden page | visible |
| Not selected and in no pane, or its view is hidden | hidden |
| Window minimized or not ordered in | hidden |
| Accepted popup whose window is about to be shown, for at most 2 s | visible |
| Displays asleep | covered |
| macOS has not reported the window visible since it was last shown, for at most 2 s | visible |
| macOS reports the window covered, or another Shaar window covers it | covered |
| Everything else | visible |

macOS reports a new window as covered until it has drawn it, so its answer counts only after it has once said "visible". macOS does not report a window covered by another of the same size, because the rounded corners show through; `windows_tabs/shaar_window_cover.{h,mm}` adds that case after one second, never for the key or main window. A view without a parent keeps its page as it was for 0.1 s, because the app moves views between containers. Extension popups and other views that are not tabs are outside this rule. Patch `0204` renews the mouse tracking area of a view at each new place.

## Page size while a tab is selected

Selecting a tab moves its view twice, and Chromium sends a page one size at a time. A size that is meant only for that moment could therefore stay. So nobody gives the page a size on the way: `PageViewHost::Attach` lets a page that is already in the window wait at the place of its container, and `ScopedPageSize` keeps Chromium's contents view invisible during the selection. A page from elsewhere, or a changed window size, fills the window.

## Behavior of single modules

- Printing: `shaar_tab_print` starts Chromium's print for the frame that is in use, so a PDF prints itself and not the page around it. Patch `0189` sends the Print button of the PDF viewer the same way. Patch `0203` looks up only the printers set up on this Mac, so saving a PDF needs no network.
- Sound: a tab is muted with the reason `kAudioIndicator`, because Chromium takes back a mute without it at the next page. A tab that sleeps keeps its mute (`CarryMuteOver`).
- Camera and microphone: the answer to a permission question can name the two devices. The engine puts them first in Chromium's ranking while it chooses and then restores the ranking. Device names and IDs are not logged.
- Clearing cache or site data: the engine answers when Chromium has finished. The app waits up to 60 seconds and then says that it could not confirm it.
- Downloads: [[Download_Library]]. History: [[Engine_Module_history]]. Storage of extensions that are in all profiles: [[Shared_Extension_Home]].
