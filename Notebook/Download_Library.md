# Profile-owned downloads

Downloads use Chromium's authenticated transfer pipeline and a native profile-scoped panel (Shift-Command-J). It shows progress, pause/resume/cancel, completed-file actions, and removal from the list. Transfers continue across space switches; engine history owns their persistence. Normal files use the engine's Downloads directory. File actions require the selected owning profile, a completed non-blocked record, and an existing regular file. A download that Chromium holds back cannot be approved in Shaar. A download goes on after its window closed and ends with the app, so quitting asks first.

The panel names its profile with the same line as Library and Extensions ("Work profile").

Download checks use real engine transfers from authenticated loopback fixtures into the marked temporary directory. They verify account-specific file bytes, pause/resume/cancel, background completion across space switches, profile-scoped actions/history, removal without deleting the file, and restart restoration. Links receive trusted in-process renderer input, without a debugging socket or permission bypass. The runner uses only disposable child processes. It does not open downloaded files, launch Finder, or display native dialogs.


## Engine side

The layer's downloads module sets the download folder of one profile through Chromium's `DownloadPrefs`. It takes only an absolute, existing folder that can be written to, not in a private session and not against a policy, and it turns off Chromium's question where to save.

A download record also names the tab it came from and whether a click or a key in the page started it (`tabId`, `userGesture`). A private session answers only two requests: how many downloads run, and `cancelAll`, both without a name or an address. The app uses them to ask before the last private window of a profile closes; patch `0219` takes out Chromium's own question, which sits in a window that nobody sees.

## The question before quitting

`QuitQuestion` asks once for the whole app when a download runs or is paused. The setting "Warn before quitting with Command-Q" uses the same question, so there are never two.

- `RunningDownloads` in `BrowserRuntimeEvents` counts what the engine reports for every profile, because the lists of the windows do not know a download whose window is closed. Downloads of WebKit pages and of private windows are added. A private window that does not answer within a second counts as none.
- Command-Q and the menu go through `NativeBrowserHost.quit`. Quit in the Dock and in other apps is the Apple event `kAEQuitApplication`; `handleQuit` takes it in place of AppKit, whose own handler goes to the engine at once. It is installed in `applicationWillFinishLaunching`: AppKit registers its handlers right before that and long after the engine said that it is ready, and the last one wins.
- No question when macOS logs out, restarts or shuts down: the event then has the attribute `kAEQuitReason`. None before an update that the user started, and none while a quit already runs.
- The alert starts in a turn of its own, because the count can arrive in the middle of an engine callback and the Dock waits until its event returns.
- The restart after a change of the language does not ask.

## Chromium's own download windows

Each Shaar window has a hidden Chromium browser window, whose toolbar would open a download bubble and a download animation of its own. Patch `0188-shaar-no-download-windows.patch` adds `download::MayOpenDownloadWindows()`, false in Shaar, and checks it where those windows are created. The controllers stay, because `chrome.downloads` and the spoken announcements use them. The bubble also started the timer that cancels a held download after an hour without an answer; the patch starts it instead. The runner `download-bubble` (`scripts/test-download-bubble.py`) checks this. Insecure downloads are held: a file of a type that Chromium does not list as safe, over plain HTTP from a host other than localhost.

## Dragging files out

The Recent Downloads popover and the Library Downloads list drag a completed file through `DownloadDragItemProvider`. It exports the real on-disk file URL (`public.file-url`, standardized) with `suggestedName` set to the file name. `NSItemProvider(contentsOf:)` is not used, because it hands the other app a temporary copy with another name. `LibraryDownloadsViewTests` checks that the provider conforms to `public.file-url` and loads back the original URL and name.

Recent-card visibility uses a scoped 0.14-second ease-out transition. Reduce Motion disables both positional and opacity animation, including inherited animation transactions; profile changes dismiss the card without animation.

Related: [[Library_Drawer]], [[Bookmark_History]], [[Project_State]].
