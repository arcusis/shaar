# Profile-owned downloads

Downloads use Chromium's authenticated transfer pipeline and a native profile-scoped panel (Shift-Command-J). It shows progress, pause/resume/cancel, completed-file actions, and removal from the list. Transfers continue across space switches; engine history owns their persistence. Normal files use the engine's Downloads directory. File actions require the selected owning profile, a completed non-blocked record, and an existing regular file. Blocked-file approval is not implemented. Closing with active downloads asks before cancellation. Interactive file opening, Finder, and close-dialog behavior still require native-window acceptance.

The panel names its profile with the same line as Library and Extensions ("Work profile").

Download checks use real engine transfers from authenticated loopback fixtures into the marked temporary directory. They verify account-specific file bytes, pause/resume/cancel, background completion across space switches, profile-scoped actions/history, removal without deleting the file, and restart restoration. Links receive trusted in-process renderer input, without a debugging socket or permission bypass. The runner uses only disposable child processes. It does not open downloaded files, launch Finder, or display native dialogs. Native Shaar download parity, real Workspace exports/uploads, interrupted-download recovery, blocked-file approval, and native file/quit interactions remain separate acceptance checks.


## Chromium's own download windows (#3948)

Each Shaar window is backed by a hidden Chromium browser window, and that window's toolbar still runs Chromium's download button. Through engine 67 each download made it create two windows of its own:

- the download bubble, a 320x68 Views widget titled "Recent Download History", anchored to the hidden toolbar;
- the download-started animation, a small Views widget over the page. It asks to come on screen when the page counts as visible: its parent is the page view, which lives in Shaar's own window, so Chromium finds no Views parent for it and orders it in directly.

Patch `0188-shaar-no-download-windows.patch` adds `download::MayOpenDownloadWindows()`, which is false under the `shaar-embedder` switch, and checks it in the two functions of `DownloadToolbarUIController` that create these windows (`ShowBubble` and `ShowPendingDownloadStartedAnimation`). The controllers themselves stay: `Browser` features, `chrome.downloads`, the spoken announcements and the update service use them. `ShouldShowDownloadBubble` was not reused, because it also turns off the announcements and misses the security page and the toolbar action.

The bubble had one duty beyond display. When it first listed a held download (insecure or dangerous) it started the timer that cancels the download after one hour without an answer. The patch starts that timer when the download is ready, so an ignored held download still does not stay on disk until the next launch.

`scripts/test-download-bubble.py` (runner `download-bubble`) checks this in hidden windows. On engine 67 it fails on the two Chromium windows while every download check passes. It records what Chromium asks for; nobody has seen either window on a real screen. In these runs only the animation asked to come on screen, and only when the page window was ordered in. The bubble was created but held back: `NativeWidgetNSWindowBridge::SetVisibilityState` does not order in a child of a hidden Views window. Chromium orders the animation directly below the app's main window when both are on the same display, so Shaar's window may cover it.

This engine is built without Safe Browsing, so Chromium never holds a file for its type. Only insecure downloads are held: a file of a type Chromium does not list as safe that arrives over plain HTTP from a host other than localhost.

## Dragging files out

The Recent Downloads popover and the Library Downloads list drag a completed file through `DownloadDragItemProvider` (#3769). It exports the real on-disk file URL (`public.file-url`, standardized) with `suggestedName` set to the file name. Earlier code used `NSItemProvider(contentsOf:)`, which makes Foundation create a hidden temporary copy named `.com.apple.Foundation.NSItemProvider.<random>.<ext>`; that copy broke previews and file names in receiving apps such as WhatsApp, Slack and Finder. `LibraryDownloadsViewTests` checks that the provider conforms to `public.file-url` and loads back the original URL and name. Physical drops into other apps are not covered by that test.

Recent-card visibility uses a scoped 0.14-second ease-out transition. This timing is a design choice, not measured Arc parity. Reduce Motion disables both positional and opacity animation, including inherited animation transactions; profile changes dismiss the card without animation. Static normal/compact previews do not establish physical hover or drag behavior.

Related: [[Library_Drawer]], [[Bookmark_History]], [[Project_State]].
