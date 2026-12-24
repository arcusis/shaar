# Closed-tab recovery

Closed tabs can be reopened with Shift-Command-T, the File menu, the New tab context menu, or Command-T search. Recently Closed shows the last 25 tabs for the selected space; even spaces explicitly sharing a profile keep separate recovery lists. Entries are recorded only after confirmed native closure and saved atomically with live tabs. Reopening restores the URL, title, pin, available folder, and position in the original profile, using a fresh native document and tab ID. A removed folder restores at the pinned root; removing a space discards its recovery entries. Clearing the list affects only that space. Back/forward history, unsaved forms, JavaScript state, and sessionStorage are not restored by this URL-based recovery path.

Closed-tab checks wait for real engine closure, reopen pages in their owning profiles, verify cookies/local storage and fresh tab sessions, compare unrelated live documents, inspect extension-visible ordering, and restore archived entries after restart. Unit checks cover canceled/pending closure, late duplicate callbacks, stale context, consent protection, limits, clearing/removal, v1/v2 migration, and malformed v3 preservation. Native recovery-panel light/dark/empty layouts and compact launcher results are captured offscreen. Actual shortcut/menu input, native beforeunload dialogs, back-stack restoration, and abrupt-process recovery remain separate acceptance checks.

Moving a tab to another window is not a close: `BrowserSession.transferTab` leaves the source's closed-tab list unchanged, so it never records the moved tab or evicts the oldest entry at the limit (#3847).

Clear and Close Other Tabs save once for the whole group (`BrowserStore.closeTabs`), so the page selected in between is not opened only to be closed again. A tab with an open page is removed when the engine confirms its closing, and saves then.

## The archive of closed tabs

`workspace.json` is written as a whole at every change, so it keeps only the 25 tabs that each Space closed last; a workspace of an older version opens unchanged, and an older version can still open this one. `ClosedTabArchive` keeps every closed tab with its date, Space and profile in `closed-tabs.sqlite` beside the workspace: up to 5,000 per Space, trimmed when the file is opened. A close adds one row on a background queue. Tabs closed before the archive existed have no date and stay only in Recently Closed.

A tab from the archive goes back to its old place in its Space. If the Space is gone or moved to another profile, the tab goes to the end of another Space of its profile, the selected one first. Reopening a tab in either way removes it from the archive. Clear list removes the closed tabs of the Space, Clear History and deleting a profile remove those of the profile; deleted rows are overwritten in the file. Clear Site Data leaves them alone. Private windows have no archive. Windows that could not be restored and are only temporary do not write to it. A damaged file is deleted and started again.

With an engine that keeps history as long as the app says (interface 34 or newer), closed tabs follow the same time: 3 months, 1 year or forever, one choice for every profile. Older ones are removed from the archive and from Recently Closed at each start and after each change. `workspace.json.backup` and the rolling backups follow with the next saves. If the preferences cannot be read, nothing is removed, because the choice may have been "Forever". With an older engine nothing is removed by age.

When a whole window closes, all its tabs except the pinned ones go to the archive in one write. Reopen Last Closed Window brings back only the window that was closed last, also after a restart; its tabs then leave the archive. Popups are not recorded.

Clear History also takes the tabs of the profile out of the window that was closed last (`last-closed-window.json`), because Shift-Command-T offers that window when no closed tab is left. It takes the closed tabs of the profile out of `workspace.json.backup` and the rolling backups too; the tabs that were open stay there for Restore Previous Session. It deletes `session.json` of the first versions as well.

Deleting a profile takes it out of every file beside the workspace: the window that was closed last, `workspace.json.backup`, the rolling backups and the archive. The other profiles stay in them. A backup from which it cannot be taken out is deleted, and so is `session.json` of the first versions while `workspace.json` can be read. When the Spaces move to another profile, only `workspace.json` and its backup have their tabs. Each file is tried even if another fails, and Settings then says that something is left. `workspace.json.damaged` is not changed, because it may be the only copy of what other profiles lost.

Related: [[Managed_Workspace_Persistence]], [[Renderer_Recovery]].
