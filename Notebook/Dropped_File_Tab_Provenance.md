# Dropped-file tab handling

Design and implementation note for issue [#3993](https://github.com/arcusis/shaar/issues/3993) targeting Engine 70 (ABI minor 29, patch `0192-shaar-unhandled-external-file-drop.patch`, following Engine 69 at ABI minor 28).

Related: [[File_Tabs]], [[Page_Tab_Adoption]], [[Engine_ABI_Conventions]], [[Native_Window_Ownership]].

## Overview

Dropping a local file onto the Swift window chrome goes through `BrowserExternalDrop` and opens via `shaar_tab_open_file` (added in Engine 69 via [#4009](https://github.com/arcusis/shaar/pull/4009)). Unhandled external OS file drops onto web content and new-tab links between local files in regular windows are routed through the validated `unhandled_file_drop` tab event (ABI minor 29), while `BrowserStore.nativeTabOpened` stays closed to `file:` URLs.

## Intended behaviour (ABI minor 29)

1. **Always open new tabs for unhandled drops.** Never replace the current page or discard typed text. OS file drops open new foreground tabs (`foreground: true`).
2. **Multiple files.** Open each readable regular file in its own new tab, capped at `IncomingFileOpenPolicy.maximumFiles` (`64`).
3. **One shared validator.** `shaar::navigation::IsAllowedLocalFileURL(std::string_view raw_input, const GURL& parsed)` is declared in `chrome/browser/shaar/navigation/shaar_local_file_url.h` and shared by `shaar_tab_open_file`, dropped-file handling, and local-file link routing.
4. **No blocking filesystem calls on browser UI or main thread.** The engine performs lexical validation (`net::FilePathToFileURL` + `IsAllowedLocalFileURL`) and 64-path capping without calling `stat()` or `access()` on Chromium's UI thread. Swift performs regular-file and readability checks off the main actor via `IncomingFileOpenPolicy.resolveReadableFileURLs(from:)` (`Task.detached`), then hops back to `@MainActor` and re-checks window liveness and non-private state before opening tabs.
5. **External drops only.** Accept only drags originating outside Shaar (`NSDraggingInfo.draggingSource == nil` forwarded as `DraggingInfo.is_external_drag`, plus Chromium's non-renderer pasteboard guards).
6. **Private windows.** Unhandled external file drops and local-file link opens are ignored in private windows without replacing the current page; web uploads onto `<input type="file">` and dropzones keep working normally.
7. **Single-use, widget-bound, navigation/close-invalidated browser state.** The renderer's `bool unhandled_file_drop` reply is treated as untrusted. `PendingExternalFileDropGate` (owned per `shaar_tab` in `shaar_windows_tabs_lifecycle.cc`) accepts at most one reply per external drop, only for the specific `RenderWidgetHost` that received it, and discards pending paths on consumption, primary main-frame navigation, or navigation of the local root frame owning the drop's target widget (`DidStartNavigation` / `PrimaryPageChanged`), tab discard/close (`AboutToBeDiscarded` / `WebContentsDestroyed`), or a new drag/exit/abort. Same-process subframes (which share their parent's widget) and unrelated OOPIF navigations do not clear pending drop state.
8. **No widened renderer file access.** `RenderWidgetHostImpl::DragTargetDropWithUnhandledFileDropCallback` runs the existing `GrantFileAccessFromDropData` + `DropDataToDragData` path that `WebDragDest` already invokes on every drop, adding no `ChildProcessSecurityPolicy::Grant*` calls.
9. **Clean Chromium DEPS layering.** `content/browser/web_contents/web_drag_dest_mac.mm` calls virtual methods on `content::WebContentsDelegate` (`RegisterPendingExternalFileDrop`, `CompletePendingExternalFileDrop`, `CancelPendingExternalFileDrop`), overridden in `BrowserWebContentsDelegate`. `content/` has no `#include "chrome/..."` dependencies.
10. **Local-file link routing (`file:` -> `file:` in regular windows).** In `BrowserWebContentsDelegate::OpenURLFromTab` and `AdoptPageWebContents`, regular non-OTR tabs committed to a `file:` URL allow in-tab `CURRENT_TAB` clicks and route `NEW_FOREGROUND_TAB`, `NEW_BACKGROUND_TAB` (Command-click / middle-click), and `target="_blank"` clicks targeting validated local `file:` URLs through the `unhandled_file_drop` event with the matching `foreground` flag. For local file-to-file links only, query and fragment components are stripped before `IsAllowedLocalFileURL` validation so documentation links such as `chapter2.html#section` or `chapter2.html?page=2#top` open `chapter2.html` cleanly via `shaar_tab_open_file` and `fileBookmark` without loosening external drops or `shaar_tab_open_file`. Web pages targeting `file:` URLs and private windows are refused in every disposition.
11. **`nativeTabOpened` stays closed.** `BrowserStore.nativeTabOpened` continues to accept only web URLs and `about:blank`.

## App-side wiring

- `ChromiumShaarBackend.mm` exposes `ARCUnhandledFileDropURLsFromPayload` and `ARCUnhandledFileDropForegroundFromPayload`, routing `SHAAR_EVENT_TAB` `kind == "unhandled_file_drop"` (`schemaVersion == 1`) only when ABI minor `>= 29` and `!event->session_id.size`, via `onUnhandledFileDrop`.
- `BrowserRuntimeEvents`, `BrowserRuntimeRouter`, `BrowserEngine`, `NativeBrowserHost`, `BrowserStore`, `BrowserSession`, and `IncomingFileOpenPolicy` validate tab/window ownership, filter readable regular files off the main actor, ignore private windows and sign-in windows, cancel in-flight tasks on window close, and open validated local files via `BrowserStore.openValidatedLocalFile(_:foreground:)` (minting `BrowserTab.fileBookmark` and opening via `shaar_tab_open_file`).

## Verification coverage

Covered by C++ engine layer unit tests (`shaar_navigation_unittest.cc`, `shaar_windows_tabs_handlers_unittest.cc`), Python source-build/patch tests (`Tests/ShaarEngineSourceBuildTests/test_unhandled_file_drop_patch.py`), and Swift unit tests (`Tests/BrowserAppTests/UnhandledFileDropTests.swift`). Post-build Engine 70 verification covers live Finder drops and local-file links across regular and private windows.
