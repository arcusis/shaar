# Closed-tab recovery

Reopen a closed tab with Shift-Command-T, the File menu, the New tab context menu or Command-T search. Recently Closed shows the last 25 tabs for the selected space; even spaces explicitly sharing a profile keep separate recovery lists. Entries are recorded only after confirmed native closure and saved atomically with live tabs.

Reopening restores the URL, title, pin, available folder, and position in the original profile, using a fresh native document and tab ID. A removed folder restores at the pinned root; removing a space discards its recovery entries. Clearing the list affects only that space. Back/forward history, unsaved forms, JavaScript state, and sessionStorage are not restored by this URL-based recovery path.

## Verification

Closed-tab checks wait for real engine closure, reopen pages in their owning profiles, verify cookies/local storage and fresh tab sessions, compare unrelated live documents, inspect extension-visible ordering, and restore archived entries after restart. Unit checks cover canceled/pending closure, late duplicate callbacks, stale context, consent protection, limits, clearing/removal, v1/v2 migration, and malformed v3 preservation. Native recovery-panel light/dark/empty layouts and compact launcher results are captured offscreen. Back and forward history are not part of the checks, because they are not restored.

Moving a tab to another window is not a close: `BrowserSession.transferTab` leaves the source's closed-tab list unchanged, so it never records the moved tab or evicts the oldest entry at the limit.

Clear and Close Other Tabs save once for the whole group (`BrowserStore.closeTabs`), so the page selected in between is not opened only to be closed again. A tab with an open page is removed when the engine confirms its closing, and saves then.

## The archive of closed tabs

`workspace.json` is written as a whole at every change, so it keeps only the 25 tabs that each Space closed last; a workspace of an older version opens unchanged, and an older version can still open this one. `ClosedTabArchive` keeps every closed tab with its date, Space and profile in `closed-tabs.sqlite` beside the workspace: up to 5,000 per Space, trimmed when the file is opened. A close adds one row on a background queue. Tabs closed before the archive existed have no date and stay only in Recently Closed.

A tab from the archive goes back to its old place in its Space. If the Space is gone or moved to another profile, the tab goes to the end of another Space of its profile, the selected one first. Reopening a tab in either way removes it from the archive. Clear list removes the closed tabs of the Space, Clear History and deleting a profile remove those of the profile; deleted rows are overwritten in the file. Clear Site Data leaves them alone. Private windows have no archive. Windows that could not be restored and are only temporary do not write to it. A damaged file is deleted and started again.

With an engine that keeps history as long as the app says (interface 34 or newer), closed tabs follow the same time: 3 months, 1 year or forever, one choice for every profile. Older ones are removed from the archive, from Recently Closed and from the window that was closed last, at each start, on each new day and after each change.

`workspace.json.backup` follows with the next saves. The rolling backups are not changed, because the first new backup after 24 hours deletes them. If the preferences cannot be read, nothing is removed, because the choice may have been "Forever". With an older engine nothing is removed by age.

When a whole window closes, all its tabs except the pinned ones go to the archive in one write. Reopen Last Closed Window brings back only the window that was closed last, also after a restart; its tabs then leave the archive. Popups are not recorded.

Clear History also takes the tabs of the profile out of the window that was closed last (`last-closed-window.json`), because Shift-Command-T offers that window when no closed tab is left. It takes the closed tabs of the profile out of `workspace.json.backup` and the rolling backups too. A rolling backup can be from a time when a tab was still open or showed an earlier page.

It keeps an open tab of the profile only if that tab is open now and shows the same address. So Clear History also ends the offer to restore the tabs of a crash. Deleting a time ends it only if the backup with them was made in that time. Pinned tabs and Favorites stay in the backups and in the window that was closed last, at the address that they were given. Deleting a page or a website takes its address out of the same files, whatever tab showed it.

Nobody knows when a page of a backup was visited, so after the deletion of a time only the tabs stay that are open or still among the closed ones. `workspace.json.damaged` stays as it is, as after deleting a profile: it cannot be read, so one profile cannot be taken out of it. It deletes `session.json` of the first versions as well, and the hidden `.tmp` files of these files and backups that stay if the app ends during a write.

Deleting a profile takes it out of every file beside the workspace: the window that was closed last, `workspace.json.backup`, the rolling backups and the archive. The other profiles stay in them. A backup from which it cannot be taken out is deleted, and so is `session.json` of the first versions while `workspace.json` can be read. When the Spaces move to another profile, only `workspace.json` and its backup have their tabs. Each file is tried even if another fails, and Settings then says that something is left. `workspace.json.damaged` is not changed, because it may be the only copy of what other profiles lost.

Related: [[Managed_Workspace_Persistence]], [[Renderer_Recovery]].
