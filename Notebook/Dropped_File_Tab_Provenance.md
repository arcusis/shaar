# Dropped-file tab handling

Design note for issue [#3993](https://github.com/arcusis/shaar/issues/3993) targeting Engine 70 (ABI minor 29, following Engine 69 at ABI minor 28). This note is design only: it adds no engine patch, no ABI change, and no app code change.

Related: [[File_Tabs]], [[Page_Tab_Adoption]], [[Engine_ABI_Conventions]], [[Native_Window_Ownership]].

## Problem statement

Dropping a local file onto the Swift window chrome goes through `BrowserExternalDrop` and opens via `shaar_tab_open_file` (added in Engine 69 via [#4009](https://github.com/arcusis/shaar/pull/4009)). Dropping a local file directly onto the web content area bypasses Swift and enters Chromium's `WebDragDest`. Today `BrowserStore.nativeTabOpened` accepts only web URLs and `about:blank`, so the resulting `file:` tab is rejected.

## Why both pre-drop checking and `AdoptPageWebContents` tokens fail in Chromium 157

Direct inspection of the Chromium 157 macOS drag-and-drop implementation rules out both earlier approaches:

### 1. Pre-drop `document_is_handling_drag` short-circuit is unreliable

Chromium itself uses `document_is_handling_drag` only for enterprise content-analysis/DLP scanning, never to decide whether to deliver a drop to the renderer. At drop time in `web_drag_dest_mac.mm`:

- **Slow pages and quick drops fail in both directions.** `draggingEntered:` optimistically sets `document_is_handling_drag = true` (`content/browser/web_contents/web_drag_dest_mac.mm:289-294`) before any hit-test or renderer reply returns. An optimistic `true` misses unhandled drops; a stale `false` from dragging across a non-handling margin hijacks legitimate web upload dropzones.
- **Cross-origin iframes (OOPIFs) race.** `WebContentsViewMac::UpdateDragOperation` (`content/browser/web_contents/web_contents_view_mac.mm:344-349`) ignores `source_rwh`, and `dropHitTestDidCompleteForView:` (`web_drag_dest_mac.mm:640-660`) switches target RWH synchronously while `_dropDataFiltered->document_is_handling_drag` still holds the previous frame's stale value.
- **Answer changes and editable elements read `true` pre-drop.** `<input type="text">`, `<textarea>`, and `contenteditable` set `document_is_handling_drag = true` during `dragover` (`third_party/blink/renderer/core/page/drag_controller.cc:513-553, 848`), yet fail `ConcludeEditDrag` on drop and fall through to `OperationForLoad`. Pages that call `preventDefault()` in `dragover` and decline `drop` behave the same way.
- **Rejected multi-file drops read `false`.** Dropping 2+ files onto a single-file `<input type="file">` sets `operation = kNone` and `document_is_handling_drag = false` (`drag_controller.cc:546-548`, `web_frame_widget_impl.cc:1510-1513`), so checking only `!document_is_handling_drag` would open tabs for a rejected drop.
- **`draggingSource` is stripped before `WebDragDest`.** `WebContentsViewCocoa::populateDraggingInfo:fromNSDraggingInfo:` (`content/app_shim_remote_cocoa/web_contents_view_cocoa.mm:173-197`) drops `draggingSource` when serializing `remote_cocoa::mojom::DraggingInfo`, even in-process.
- **Drop-only `preventDefault()` (verified per spec).** When neither `dragenter` nor `dragover` calls `preventDefault()` on non-editable content, `document_is_handling_drag_` is `false` and Blink does not dispatch DOM `drop` at all (`drag_controller.cc:290-291`).

### 2. Tokens in `AdoptPageWebContents` never run for dropped files

Unhandled file drops in Chromium 157 do **not** call `AddNewContents` / `AdoptPageWebContents`. Blink routes them via `local_root.Navigate` (`kNavigationPolicyNewForegroundTab`) -> `RenderFrameImpl::OpenURL` -> `BrowserWebContentsDelegate::OpenURLFromTab` -> `Navigate()` -> `TabStripModel::AddTab` -> `AdoptEngineCreatedTab`.

## Chosen design: post-drop `"unhandled_file_drop"` event (ABI minor 29)

This keeps the simple event model (no tokens, no expiry, no replay, and `nativeTabOpened` stays 100% closed to `file:` URLs) while letting Blink resolve every OOPIF, slow-page, `<input type="file">`, editable-element, `operation == kNone`, and `drop`-time `preventDefault()` case authoritatively on the FIFO `FrameWidget` Mojo pipe.

### Product rules

1. **Always open new foreground tabs.** Never replace the current page or discard typed text.
2. **Multiple files.** Open each file in its own new foreground tab, capped at `IncomingFileOpenPolicy.maximumFiles` (`64`).
3. **One shared validator.** Move `IsAllowedLocalFileURL(std::string_view raw_input, const GURL& parsed)` into a shared internal header under `chrome/browser/shaar/navigation/` used by both `shaar_tab_open_file` and dropped-file handling.
4. **External drops only.** Accept only drags originating outside Shaar (`draggingSource == nil` plus Chromium's renderer-drag pasteboard guards).
5. **Private windows.** Unhandled file drops must neither open a tab nor replace the current page (web uploads onto `<input type="file">` / dropzones keep working normally).

### Chromium 157 changes (Engine 70, ABI minor 29)

1. **`content/common/web_contents_ns_view_bridge.mojom`:** add `bool is_external_drag = false;` to `DraggingInfo`.
2. **`content/app_shim_remote_cocoa/web_contents_view_cocoa.mm`:** in `populateDraggingInfo:fromNSDraggingInfo:`, set `info->is_external_drag = ([nsInfo draggingSource] == nil);`.
3. **`third_party/blink/public/mojom/page/widget.mojom`:** change `FrameWidget::DragTargetDrop` reply from `=> ();` to `=> (bool unhandled_file_drop);`.
4. **`third_party/blink/renderer/core/page/drag_controller.{h,cc}`:** change `PerformDrop` to return `bool unhandled_file_drop`. When `OperationForLoad(...) != kNone` and the drop contains files without non-filename URLs, skip `local_root.Navigate`, clear `document_under_mouse_`, and return `true`. Non-file URL drops keep navigating as before.
5. **`third_party/blink/renderer/core/frame/web_frame_widget_impl.{h,cc}`:** return `unhandled_file_drop` through `DragTargetDrop`'s callback (`false` on early returns including `operation == kNone`).
6. **`content/browser/renderer_host/render_widget_host_impl.{h,cc}`:** add a `DragTargetDrop` overload taking `base::OnceCallback<void(bool)>` while preserving the existing `base::OnceClosure` overload.
7. **`content/browser/web_contents/web_drag_dest_mac.{h,mm}`:** capture up to `64` browser-owned file paths from `_dropDataUnfiltered->filenames` in `DropContext` only when:
   - `info->is_external_drag` (`draggingSource == nil`),
   - `!did_originate_from_renderer && !is_from_privileged && !drag_id.has_value()`,
   - `![self didInitiateDrag]`,
   - `url_infos.empty() && !filenames.empty()`.

   When the `DragTargetDrop` reply reports `unhandled_file_drop == true` and the `WebContents` is still alive, call `shaar::windows_tabs::HandleUnhandledExternalFileDrop(web_contents, external_dropped_files)`.
8. **`chrome/browser/ui/browser_web_contents_delegate/browser_web_contents_delegate.cc` (`OpenURLFromTab`):** defense-in-depth — on Shaar-owned tabs, reject `params.url.SchemeIsFile()` when the window/context is private (OTR), or `params.disposition != WindowOpenDisposition::CURRENT_TAB`, or the source tab's committed URL is not already `file:`. This keeps private windows and non-file origins closed to local file URLs while preserving in-tab links between local files inside an existing regular file tab.

### Shaar engine layer (`ABI minor 29`)

In `shaar::windows_tabs::HandleUnhandledExternalFileDrop`:

- Look up the owning `shaar_tab`. Return silently if missing, window is not live, `window->kind != SHAAR_WINDOW_REGULAR`, or `web_contents->GetBrowserContext()->IsOffTheRecord()`.
- Cap to `64` paths, verify each target is a readable regular file (reject directories, FIFOs, sockets, devices), convert via `net::FilePathToFileURL`, and validate with the shared `shaar::navigation::IsAllowedLocalFileURL`.
- If at least one valid URL remains, emit one `SHAAR_EVENT_TAB` event scoped to the tab's `profile_id`, `window_id`, and `tab_id`:

```json
{
  "kind": "unhandled_file_drop",
  "schemaVersion": 1,
  "urls": ["file:///path/to/document.html"]
}
```

Compatibility: older apps ignore `"unhandled_file_drop"` and remain fail-closed; newer apps gate handling on negotiated engine ABI minor `>= 29` and empty `session_id`.

### App-side wiring

- `ChromiumShaarBackend.mm` parses `kind == "unhandled_file_drop"` only when ABI minor `>= 29` and `!event->session_id.size`, and forwards the URL list via `onUnhandledFileDrop`.
- `BrowserEngine.swift` / `NativeBrowserHost.swift` ignore private windows, cap at `IncomingFileOpenPolicy.maximumFiles` (`64`), validate each URL with `IncomingFileOpenPolicy.readableFileURL`, and open each in a new foreground tab via `store.perform(.open(fileURL))` (which uses `shaar_tab_open_file` and mints `BrowserTab.fileBookmark`).
- `onNewTab` and `BrowserStore.nativeTabOpened` remain unchanged and reject all `file:` URLs.

## Threat model and mitigations

| Attack / failure mode | Mitigation |
| --- | --- |
| Web page calls `window.open("file:///...")` or clicks `<a target="_blank" href="file:///...">` | `nativeTabOpened` still rejects all `file:` URLs; `OpenURLFromTab` blocks non-`CURRENT_TAB` and non-file-origin `file:` opens on Shaar tabs. |
| Compromised renderer lies and returns `unhandled_file_drop = true` | Browser emits **only** paths captured from `NSDraggingInfo` in `DropContext` when `is_external_drag` and non-renderer checks passed; renderer never supplies URLs. |
| Renderer-initiated drag (same tab, another tab, DevTools, Shaar chrome, another Chromium instance) | Requires `draggingSource == nil`, `!did_originate_from_renderer`, `!is_from_privileged`, `!drag_id.has_value()`, and `![self didInitiateDrag]`. |
| Synthetic JS `DragEvent` / `DataTransfer` | Cannot create a browser-process `DropContext` with `is_external_drag == true` and real pasteboard filenames. |
| Slow page upload dropzone | `DragTargetDrop` always runs in Blink first; only unhandled drops return `true`. |
| OOPIF drag crossing frames | Blink resolves `DragTargetDragEnter` and `DragTargetDrop` in FIFO order on the target `FrameWidget` pipe. |
| Page handles `dragover` then declines `drop`, or editable element receives file | Blink runs `PerformDragAndDrop` and `ConcludeEditDrag` before returning `true`. |
| 2+ files dropped on single-file `<input type="file">` | `DragTargetDrop` sees `operation == kNone` and returns `false`. |
| Dropped directory, FIFO, device, traversal, or encoded bytes | Checked with regular-file metadata and shared `IsAllowedLocalFileURL` in engine, plus `IncomingFileOpenPolicy.readableFileURL` in Swift. |
| Private window drop | `HandleUnhandledExternalFileDrop` returns silently for OTR / non-regular windows; `OpenURLFromTab` rejects `file:` opens on OTR tabs. |
| Mixed engine/app versions | Bridge gates `"unhandled_file_drop"` on ABI minor `>= 29`. |

## Verification plan (for Engine 70 implementation)

1. **Engine unit tests and patch checks:** `IsAllowedLocalFileURL` shared header tests; `HandleUnhandledExternalFileDrop` positive (regular window, multi-file, capped at 64) and negative (private/OTR window, directories, invalid/traversal URLs, empty list) tests; Python patch-structure test asserting `0192` hunks and `SHAAR_ENGINE_ABI_MINOR 29u`.
2. **Swift unit tests:** regular-window multi-file open preserves current tab, opens new foreground tabs, caps at 64, filters directories/non-file URLs; private window rejection; ABI minor `< 29` ignored; `nativeTabOpened` still rejects `file:`.
3. **Real-window / hidden verification after Engine 70 build:** unhandled Finder drop opens new foreground `file:` tab(s) with working bookmarks after relaunch; web dropzone and `<input type="file">` still receive drops; single-file `<input type="file">` with 2 files does not open tabs; private window unhandled drop opens nothing and does not replace the page; `window.open("file:///...")` produces no tab.
