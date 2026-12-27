# Sidebar tab and folder organization

The sidebar supports tab and Space ordering through native drag and drop and context menus. Drop a tab before another row, into the Pinned/Tabs section, or onto a space using the same profile. Moving the selected tab follows it into its destination space; moving an inactive tab preserves the active document. Moving a live tab to a different profile is rejected. Space controls also offer Move left/right; tab menus offer Move up/down and Move to Space.

Ordering, pins, and per-space selection persist. Chromium's profile-local tab strip follows the same order and pin state, retaining existing native tab objects. Transfer payloads contain local IDs and a per-launch token, with process-only visibility. The offscreen native drag and drop probe covers every Favorites/Pinned/Today direction and verifies saved order in a second process. Mouse and trackpad input use the same AppKit drag/drop receiver path; the headless probe exercises that shared path without physical input, so device-specific hardware acceptance remains manual.

## Folder ownership

Each Space supports nested folders for pinned tabs. The sidebar offers native folder creation/editing, collapse, reordering, and moves between spaces sharing the same profile. Dropping a tab into a folder pins it; unpinning removes its folder membership. Removing a folder keeps its pages and promotes its immediate contents to its parent. Collapsing folders retains live documents and engine ordering. Command-T searches folder paths and hidden tabs; selecting a result reveals its ancestors. Folder moves reject ancestry cycles and different profiles.

## Display names

`BrowserTab.givenName` stores a user-defined name separately from the page title (#4348). **Rename Tab…** in the menu of a pinned tab, or of an ordinary one that still has a name, turns the row into the same field that names a folder (`SidebarNameDraft`): Return keeps the name, Escape leaves the tab as it was, and an empty name brings back the title of the page. In a Split View the field takes the whole row.

Return without a change does not turn the title into a name. The page continues to update `title`; the sidebar, the tab switcher, the Library, Command-T and the list of tabs that use the camera show `displayName`. The tooltip and VoiceOver say the name and the title, and search finds both.

Window titles, printing, saving, the list of tabs to share and AI agents get the title only, because a name is private. A Favorite made from a tab takes the name as its own title, and the tab has its name again when it is taken out. A duplicate has no name. All windows share the name of a pinned tab; see [[Managed_Workspace_Persistence]].

## Scroll position and virtualization

The tab list hides its scrollbar regardless of the system "Show scroll bars" preference (`.scrollIndicators(.never)` removes the vertical `NSScroller` even when the system is set to Always). `sidebarScrollFade` (`SidebarScrollFade.swift`) replaces it with a 20 pt soft fade on the top and bottom edges, shown only while content continues past that edge.

`SidebarScrollEdges` derives the two flags from the scroll offset, content height and viewport, with a 1 pt tolerance so rubber-banding and sub-point remainders never fade. A list that fits shows no fade. Reduce Motion removes the fade animation; Reduce Transparency removes the fade, leaving a plain clipped edge.

The mask is alpha-only, so hit testing, wheel, keyboard, VoiceOver and drag-and-drop autoscroll are unchanged, and the selected-tab reveal still scrolls with `ScrollViewProxy`. AppKit draws legacy scrollers outside offscreen bitmaps, so captures cannot show the old bar; `SidebarScrollFadeTests` asserts it is absent under Always instead, and `SidebarScrollFadeVisualTests` captures long and short lists at the top, middle and bottom in light and dark (#3884).

Compute the exact tab list height (#4143). `SidebarRowGroup` splits the rows into runs of ordinary tabs, 38 pt each with their gap, and single folder and split rows, whose heights differ. Only a run is a `LazyVStack`, and it has a fixed frame; everything around it is a plain `VStack`. Nested lazy stacks estimated height from realized rows.

With 200 tabs, selecting a distant row reduced the estimate to 7265 pt for 7756 pt of content, making the last 13 tabs unreachable by scrolling. Plain stacks for all rows are exact too, but opened a sidebar with three Spaces of 200 tabs about eight times slower. Do not add rows of another height to a run, and do not give the list an `id` that changes with its tabs: Reduce Motion did that, and every opened or closed tab took the list back to its start.

`SidebarScrollTracker` decides when the list may move on its own. A selected tab is shown only when its row is not in full view, by the smallest distance, and clear of the 20 pt fades. The reveal waits until the person has not scrolled for 600 ms, and scrolling that starts after the selection drops it. Each Space has a list of its own that follows only the selected tab of that Space, so a change of the Space is no new selection and the list keeps its place.

`BrowserStore.tabArrival` is the exception: a tab chosen from another Space is shown, also when it was the selected one there already. `SpaceSwipeWindowMonitor` takes a gesture for a Space swipe only after 4 pt of movement; before, a first point slightly to the side kept a whole vertical gesture from the list. Wheel events and animations need a screen that is on, so `SidebarTabScrollTests` moves the offscreen list directly.

## Invalidation

Limit sidebar updates to changed rows. `SidebarTabList` (one per Space) and the rows get values and are `Equatable`; their bodies never read `store.session`, because each row that does is built again after every change. Menus are views of their own and read the session when they open. `SidebarWork` counts the lists and rows that are built, and `SidebarWorkTests` holds the numbers.

Only the list in front, its two neighbours and the Spaces that a long swipe passes are built (`SpacePagerRow`). A click on a far Space puts that list right beside the one in front, so the slide is one step long. The list it came from stays until the next swipe or switch. `SidebarScrollPlaces` keeps where each list stands, so that a list that is built again comes back to the same place, and shows its selected tab only when the selection is new.

## Row transitions

Insertions, removals and moves share the `SidebarMotion.rows` spring to synchronize adjacent rows. Pointer and selection highlights fade with `SidebarMotion.highlight`. Reduce Motion (`sidebarReduceMotion`) disables both animations.

SwiftUI moves the rows that stay. A row that comes or goes asks `SidebarRowChanges`, which compares the rows before and after the last change of its list:

- Groups that come or go side by side are one block, for example the contents of a folder with several rows. `SidebarGroupTransition` uncovers a block from the top, as far as the rows below have moved, so the block is never drawn over them.
- Pinning, moving or deleting a parent folder relocates a tab. `matchedGeometryEffect` animates the destination from the original position while fading the source immediately to avoid duplicate rows.
- A single row that opens or closes, such as a tab, a folder without its contents or the field for a name, fades while there is room for it.

Remove departing rows from the accessibility tree immediately, before the exit animation completes.

A run of tabs is named after the folder it stands in, or the split above it there, and not after the row above it. With a name from the row above, the tabs of a folder were built again each time a folder over them opened, closed or came in. Each group also has a `geometryGroup()`: without it, a row that the lazy stack builds during the movement stands in its last place at once, while the others are still on their way. A transition counts only on the element of the lazy stack itself. Further inside the row it does nothing, and the row fades by default.

The field for the name of a new folder has a row of its own. It gets the keyboard at once, and the list scrolls to it only when it is not in full view (`SidebarScrollTracker.revealNewFolder`). A field that stands in for the row that it names appears without an animation. While a field goes it still shows the name that was typed (`SidebarNameDrafts`).

A row takes the pointer in all of its height (`SidebarRowAreaTests`). Before, only the line of the title did: the plate went out between two rows, and a right click there opened the menu of the list.

The arrow of a folder is drawn as in English and mirrored as a whole. SwiftUI mirrors `rotationEffect` in Hebrew by itself, so an angle of its own for Hebrew makes the arrow point up. `SidebarDisclosureChevronTests` reads the direction from the picture and not from the angle.

During a drag, the row beside the insertion line makes room for it, and a row with an offer in words over it fades behind them. Only the picture of the row moves. The place that takes the drop stays where it is, or a pointer at its edge would go in and out.

When the fingers let go after a swipe between Spaces, the lists go on with the speed they have (`SpacePagerDecision.settling`). A spring that starts from rest held them back for a moment.

## Speed

`SIDEBAR_BENCHMARK_TABS=3000 swift test --no-parallel --filter SidebarWorkBenchmark` prints the processor time of each change. Add `-Xswiftc -O` for numbers that say something about frames. Keep these times independent of the number of tabs and Spaces.

## Verification

The ordering probe moves live tabs between Spaces that share a profile and rejects moves to another profile. It compares tab IDs, documents, cookies and storage before and after, reads order, pins and the active tab through `chrome.tabs` of a test extension, and checks the saved order after a restart. The folder probe runs the drop handlers on real tabs: nesting, collapse, search by path, subtree moves, rejected cycles, removal without closing pages and restore. Unit tests cover migration, damaged data, stale editors and deep trees. Pointer drags, context menus and dialogs are tried by hand.

Related: [[Profile_Space_Isolation]].
