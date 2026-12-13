# Profile-owned downloads

Downloads use Chromium's authenticated transfer pipeline and a native profile-scoped panel (Shift-Command-J). It shows progress, pause/resume/cancel, completed-file actions, and removal from the list. Transfers continue across space switches; engine history owns their persistence. Normal files use the engine's Downloads directory. File actions require the selected owning profile, a completed non-blocked record, and an existing regular file. Blocked-file approval is not implemented. Closing with active downloads asks before cancellation. Interactive file opening, Finder, and close-dialog behavior still require native-window acceptance.

Download checks use real engine transfers from authenticated loopback fixtures into the marked temporary directory. They verify account-specific file bytes, pause/resume/cancel, background completion across space switches, profile-scoped actions/history, removal without deleting the file, and restart restoration. Links receive trusted in-process renderer input, without a debugging socket or permission bypass. The runner uses only disposable child processes. It does not open downloaded files, launch Finder, or display native dialogs. Native Shaar download parity, real Workspace exports/uploads, interrupted-download recovery, blocked-file approval, and native file/quit interactions remain separate acceptance checks.


## Dragging files out

The Recent Downloads popover and the Library Downloads list drag a completed file through `DownloadDragItemProvider` (#3769). It exports the real on-disk file URL (`public.file-url`, standardized) with `suggestedName` set to the file name. Earlier code used `NSItemProvider(contentsOf:)`, which makes Foundation create a hidden temporary copy named `.com.apple.Foundation.NSItemProvider.<random>.<ext>`; that copy broke previews and file names in receiving apps such as WhatsApp, Slack and Finder. `LibraryDownloadsViewTests` checks that the provider conforms to `public.file-url` and loads back the original URL and name. Physical drops into other apps are not covered by that test.

Recent-card visibility uses a scoped 0.14-second ease-out transition. This timing is a design choice, not measured Arc parity. Reduce Motion disables both positional and opacity animation, including inherited animation transactions; profile changes dismiss the card without animation. Static normal/compact previews do not establish physical hover or drag behavior.

Related: [[Library_Drawer]], [[Bookmark_History]], [[Project_State]].
