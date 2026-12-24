# Profile-wide Favorites

Favorites belong to a Profile and appear above the Space title in every Space using that Profile. Space pins and folders remain Space-owned. Within one window, switching between shared-Profile Spaces selects the same live Favorite page; a second window owns a separate page identity. Different Profiles never reuse that page or its account context.

Adding an ordinary or pinned tab to Favorites promotes its existing page identity, retaining its document. Closing a Favorite page follows Chromium's close decision and keeps the shared definition. Selecting the closed Favorite creates a new window-local page at its original URL. Reset navigates an existing page through the native engine API; live navigation updates its current URL while the saved original URL stays unchanged. Removing a Favorite preserves existing documents as ordinary tabs and retains peer windows' current Space/Profile focus.

Shared definitions and ordering live in the workspace catalog; live page state and selection belong to each window. Session v4 and workspace v2 retain legacy migration support and reject incomplete modern Favorite state. Grid reordering rejects foreign or stale drag payloads. The grid scrolls beyond three visible rows without limiting the number of Favorites.


Without favorites the grid is an empty strip of 8 points. While something is dragged in the sidebar, the place for the first favorite needs 44 points. It then lies over the title of the Space, which takes no drops and is hidden for that time. The list below must not move when a drag begins: a tab let go where it was taken would land on another row and make a Split View. For the same reason the place for the first pinned tab lies over the heading Pinned (`SidebarPinnedHeader`). `theListStaysInPlaceWhenADragBegins` checks both. Escape ends a drag while the mouse button is still down, but macOS does not report that end (run 51598223346), so the titles come back when the button is up. The drag state then stays for up to 0.4 seconds, because a drop on a page arrives after the button comes up.

Related: [[Favicon_Cache]], [[Profile_Space_Isolation]], [[Native_Window_Ownership]], [[Managed_Workspace_Persistence]], [[Sidebar_Tab_Organization]].
