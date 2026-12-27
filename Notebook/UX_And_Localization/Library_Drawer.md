# Library drawer

The sidebar Library button has distinct hover and click actions. Hover shows recent downloads and preserves readable-file dragging; click opens an in-window drawer. Its rail contains Spaces, Downloads and Media. Spaces fills available window width with horizontally browsable colored cards and independently scrollable folders/tabs. Selecting a Space or existing tab closes the drawer and keeps the owning window and Profile. Edit and Add Space use existing editors.

Downloads and Media capture the active Profile. The Library scans that Profile's configured folder, or its engine-provided Downloads folder when no override is saved, and merges files with Chromium download records. Finished records whose files were deleted are omitted.

Media contains downloaded images, videos and PDFs rather than a scan of the laptop or webpage caches. File actions revalidate ownership and readiness. Thumbnail generation uses readable completed files, at most three concurrent requests and a bounded 64-image cache; stale Profile/file results are discarded. Missing previews use native file-type fallbacks.

The folder watcher waits for 225 ms without a new event before rescanning. Directory enumeration, file metadata checks and path hashing run in the background. The drawer reads the latest completed scan. Changing the folder or deleting its Profile cancels pending work and releases the watcher.

Command-T, native sheets and consent dismiss the drawer. Profile changes invalidate captured file context. Escape/outside click closes the drawer; normal sidebar visibility is retained. Space tint is confined to the sidebar, and the Space editor previews its draft color without saving before confirmation.

## Moving in the overview

Tabs move between the cards of the Spaces overview by dragging. A card is one destination: the tab goes to the end of its section, pinned or not, as with a drop on a Space in the sidebar. `BrowserStore.acceptLibraryDrop` only refuses the card the tab comes from and hands everything else to `acceptSidebarDrop`, so profiles, open sheets and private windows follow the rules of the sidebar.

A refusal is written under the search field, because the sidebar is hidden while the Library is open. The menu of a row has Move to Space for the keyboard and VoiceOver. Like the sidebar, the overview has no undo for moves. The state of the pointer lives in `LibrarySpaceDropTarget`, so a drag over the cards does not build them again.

Command-click marks a tab in the overview, Shift-click marks everything up to it in the same card, and the row menu has Select Tab. Marked tabs may stand in several Spaces. Dragging one of them, or Move to Space in its menu, moves all of them in their order, or none when one belongs to another profile (`BrowserStore.moveTabs`). A split whose tabs are all marked stays a split. Dragging a tab that is not marked moves only that tab.

Folders in the overview are dragged the same way, with their nested folders, tabs and splits, and have Move to Space in their menu.

A card is dragged by its title or by the bar with the arrows at its bottom. Dropped on one half of another card it goes before or after that card; a line shows the side. Move left and Move right in the menu of a Space do the same one place at a time, and follow the direction of the language.

A drag held at the left or right edge scrolls the strip. macOS does this by itself at up to 200 points a second, which takes 45 seconds for 30 Spaces. `LibraryEdgeScroll` adds to it within 32 points of the edge and speeds up the longer the drag stays: about one card in the first second, 30 Spaces in about five. Leaving the edge starts it again from slow. It is the same with Reduce Motion, because the user moves the strip. Both work only while something under the pointer takes the drag, so the strip is a destination too: it covers the gaps between the cards and accepts nothing.

Related: [[Download_Library]], [[Profile_Space_Isolation]], [[Profile_Favorites]], [[Keyboard_Commands]].
