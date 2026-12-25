# Managed workspace, window and host verification

All of these checks use hidden windows. None of them verifies physical key dispatch, focus, pointer input or real external accounts.

## Workspace

Two application clients are restored from one workspace across two runner launches. The checks verify unchanged legacy bytes, stable model ownership, per-window selection and recovery, lazy pin materialization, per-window pin navigation with a shared original address, shared and separate accounts, catalog changes without document replacement and folder collapse per window. Unit checks cover migration and round trips, malformed, future and aliased data, conflicts, failed writes and retired stores.

## Native host

The checks use the production host class. Real `NSMenu` target actions search, find, reopen and close in the owning context, with an injected key window. The fixture restores saved models and geometry, captures layouts and leaves windows open for the engine quit. After the engine loop ends, an audit requires unchanged retained models, and a separate process verifies that the workspace lock cannot be taken. A Dock reopen with no managed window has to make exactly one window with its sidebar.

Popups that a page requests are checked for the opener's `postMessage`, script closure, extension-created windows and their IDs, background focus and the refusal to move an existing tab. No in-process native window may be visible.

## Windows and runtime clients

A second hidden engine window has tabs of a shared and of a separate profile. The checks verify distinct Chromium window IDs, window-owned views, refused implicit moves, simultaneous Find tokens, separate extension popups and closing one window without touching the other's selection or closed tabs. Two application stores on one runtime dispatcher verify event routing, shared bookmark, history and download updates and refusal of duplicate, retired or foreign clients. Activation through `chrome.tabs.update` checks selection in the right window, Space and folder without moving an account.

Related: [[Native_Window_Ownership]], [[Managed_Workspace_Persistence]].
