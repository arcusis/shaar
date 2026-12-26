# Native keyboard commands

Shaar leaves Command-N unassigned. The standard New Window command is absent from menus, launcher Actions and Settings > Shortcuts. Shift-Command-N still opens a private window; Option-Command-N still opens a mini window. Shift-Command-W closes the focused window.

## Launcher focus

Command-T or Command-L opens the launcher, creates a new `commandFocusRequest`, and uses the shared `WindowTextFieldFocusAnchor` to reclaim AppKit first responder from Chromium's page view (including after sheets or app switches) and select the full address on Command-L (#4026).

SwiftUI text fields in all windows share one field editor, so a field that takes the keyboard in one window leaves another window as its own first responder. The anchor observes `firstResponder` and takes the keyboard back only in the key window, or when its window becomes key again, and stops once another view in the window has the keyboard (#4101).

## Browser shortcuts

Command-S toggles the sidebar; Control-Command-S is Save Page As ([[Save_Page]]). Command-R reloads the page and Shift-Command-R reloads it bypassing the cache ([[Site_Control_Center]]). Control-Option-[ / ] switches spaces. Arrow keys select launcher results, Return executes, and Escape dismisses. Opening or dismissing the launcher creates no tab. Its opaque adaptive surface stays centered within the page area, including with the sidebar hidden. Rows show existing site icons where available, action labels and Profile context; no support/contact row is added.

Without a selected page Command-W closes the window, so its entry in the File menu says Close window. The entry for Shift-Command-W is hidden then, because the menu would list the same words twice. Its shortcut keeps working.

Shift-Command-C copies the page URL with tracking parameters removed and shows a transient confirmation toast. `CleanLink` removes ad-click, analytics, email-campaign and affiliate parameters on every site, plus share parameters on the sites that add them (YouTube, Spotify, X, Facebook, LinkedIn, TikTok, Reddit, AliExpress, Google Search and Maps, and Amazon storefronts but not AWS or other Amazon subdomains), and keeps parameters a page needs, such as an Instagram carousel slide (#3807); Option-Shift-Command-C copies the locked Inspector element for an AI agent. See [[Shaar_Inspector_AI_Copy]].

Command-Comma opens the reusable native Settings window. It also works in a private window unless a sheet is open there; Settings then receives nothing from that window and keeps the profile it last showed, if any (#4084). When Settings owns focus, Command-W and Shift-Command-W close Settings; page commands remain disabled. In the window for connecting an account both do what Cancel does. In a window that the sign-in page opened they close only that window. Settings profile selection changes only the preference target, never the active browser account.

Shift-Command-Delete opens Settings at Privacy & Security to clear browsing history whether a web page or browser chrome has the keyboard (#4033). The History menu item declares `U+0008` (`NSBackspaceCharacter`) so AppKit renders `⌫`, while macOS key events for Delete (keyCode 51) send `U+007F` (`NSDeleteCharacter`); `KeyboardLayoutKey` normalizes `U+007F` to `U+0008` so `ShortcutPageRouting` matches AppKit's equivalence while keeping Forward Delete (`U+F728`, keyCode 117) distinct.

Edit > Paste and Match Style (`Option-Shift-Command-V`) keeps the standard AppKit `pasteAsPlainText:` action with a `nil` target so native `NSTextView` fields (such as the address bar) handle it directly. `ChromiumPageContainerView` and `ExtensionPopupContainerView` bridge `pasteAsPlainText:` (and `validateMenuItem:`) to Chromium's `pasteAndMatchStyle:` responder action on the focused descendant view, and `ShortcutPageRouting` validates auto-enabled responder-chain items live instead of relying on stale `NSMenuItem.isEnabled` state from an earlier menu update (#4034).

With an empty query the launcher suggests, in order: Open Tabs (unpinned tabs in this Space), Favorites & Pinned, Recently Closed (this Space) and Most Visited (profile history by visit count, skipping pages already open). Filter chips Tabs, History, Bookmarks and Actions narrow results to one kind; Tab / Shift-Tab cycle through the chips and no filter, and selecting the active chip clears it.

Actions are the app's menu commands (New space, Settings, Split View…) with their menu shortcuts, minus the launcher, window-chrome and repeat commands; only commands the launcher's own window can run right now are listed, under their current menu title (Close tab reads Close window when no page is open); choosing one closes the launcher, then runs the command in that window even if another window became key.

The UI-only shell has no host, so it lists no Actions. Rows show the site icon, title and grey domain; only the selected row shows its action hint. Up/Down selection spans sections and follows its row by identity, so history or bookmarks loading underneath cannot move Enter onto another row; if the row disappears the selection clamps to the nearest row. Favorites and pinned tabs are capped separately in Favorites & Pinned, and the Tabs chip lists up to 20 open and 20 recently closed tabs.

Search asks about each tab, history entry and bookmark once per typed character and stops at the row limit (`firstMatches`). A lazy filter with a prefix looks the same but asks again each time its result is counted or copied; that made the Tabs chip four times slower with 3,000 tabs. Folder names are compared once per folder, not once per tab.

Opening and closing use a ~180 ms spring scale-and-fade anchored on the panel, the results height animates as rows change, and one selection highlight slides between rows. With Reduce Motion none of these animate. `--render-preview <png> --command [--command-query <text>] [--command-filter tabs|history|bookmarks|actions]` renders the launcher with sample tabs, history, bookmarks and Actions.

Keys kept by `EarlyKeys` reach the command panel in order. The field editor can accept letters before SwiftUI can route an exit command. The window host handles plain Escape on replay and during ordinary typing when the panel owns the keyboard. A marked composition gets Escape first. A page loading behind the panel keeps loading.

A click outside the open launcher closes it and also reaches what is under it: a page, link or button works on the first click (#4097). The dimming takes no clicks. `CommandPanelClickMonitor` sits behind the panel, closes it on any mouse button pressed elsewhere in the same window and passes the original event on, never a copy. It selects the clicked split pane itself, because the pane ignores clicks while the launcher is open and AppKit does not promise the order of event monitors.

Scrolling reaches the page and leaves the launcher open. Clicks inside the panel stay there, and nothing closes while a sheet or modal panel is in front. A click that brings the window forward leaves the launcher and its text alone: the window must have had the keyboard when the button went down. After a switch of apps macOS can give the window the keyboard before it delivers that click, so the monitor compares the time of the click with the time the window became key.

The page still gets that click and takes the keyboard from it, so the monitor tells `WindowTextFieldFocusAnchor` beforehand and the field takes the keyboard back, with the cursor after the typed text. The window buttons, the window's edges and every empty area that drags the window leave it open too, including the space around a short address. Controls in the sidebar and toolbar work on the first click too, so a click on the address opens the launcher again. If the click went to developer tools docked beside the page, they keep the keyboard.

A typed query with no chip returns at most ten results, always keeping one slot for Open when input can navigate. Return runs the first row, so the first row is chosen deliberately (issue #351). A typed address (`google.com`, `https://…`, `localhost:3000`) puts Open first, unless a tab, Favorite, bookmark or history entry is already at that exact address; then that row leads and switches to it. "Exact" ignores scheme and host case, default ports, a root slash and the fragment (`example.com/doc` matches an open `example.com/doc#intro`), but not the query.

`CommandText.pageKey` is the one normaliser; Most Visited uses it too to skip open pages. Typed text puts Search first, unless a result's site (host without `www.`) or title starts with the text, as `gith` does for an open GitHub tab; then that result leads, up to three matching Actions (word-prefix match) follow the hits, and Open comes last. A URL-substring match alone never leads, so `google.com` no longer opens a `mail.google.com` Favorite.

Typed search and the chips share one field-matching and one domain helper. Candidate traversal stops when that prefix is full; selected-Space priority, query matching and profile-scoped bookmark/history behavior remain unchanged. Space sorting and the current Space's ordered-tab array still occur before traversal; this does not establish constant-time search or a measured latency guarantee.

## Control-Tab (#4086)

Control-Tab goes to the last used tab. `NativeBrowserHost`'s shortcut monitor is the only reader of the key (`ControlTabRouting`), so the result does not depend on the order in which AppKit calls event monitors. The tab switcher of the window only ends the switch, when Control is released or Escape is pressed. Command-Option-arrows and Shift-Command-brackets still walk the sidebar order.

- Press and release Control-Tab: the last used tab. Pressing it again returns.
- Hold Control and press Tab again: one tab further back in the order of use, then around to the start. The tab changes when Control is released. Escape cancels.
- Control-Shift-Tab moves the other way. As the first press it starts from the tab that was used longest ago.
- A closed tab leaves the order. The order covers the tabs and open Favorites of the current Space.
- Every window has its own order, and only the window with the keyboard reacts. For a floating window it is the window that owns it.
- The order is not saved. After a restart it is the restored tab, then the other tabs in sidebar order.
- Nothing switches while the launcher, the library drawer, a sheet or a modal panel is open.

## While a floating window has the keyboard (#3986)

A picture-in-picture document or video is a window of Chromium. It can be the key window but has no tabs, so a command pressed there acts on the browser window that owns it, and that window gets the keyboard. This covers new tab, address bar, tab switching, reload and Settings, and it follows the rules of the owner: a private window opens Settings but refuses History, a Mini window still ignores Command-T. Copy, paste, select all and typing stay in the floating window.

Command-W and Shift-Command-W close only the floating window, as in Chrome. They never close the tab or window behind it. A video keeps playing in its tab, except in a private window, where the engine closes the window itself and pauses it.

`ShortcutPageRouting` asks the target of a menu item whether it is available. `NSMenuItem.isEnabled` dates from AppKit's last look at the menu, and AppKit does not get a second chance here, because Chromium keeps the events of its floating windows.

`FloatingPageWindows` decides which window is the owner; [[Native_Window_Ownership]] has the rules.

## While a modal panel is open (#4017)

`NativeBrowserHost`'s local key-down shortcut monitor and `ShortcutPageRouting.route` yield while an AppKit modal window (`NSApp.modalWindow != nil`, such as `NSPrintPanel`, `NSOpenPanel`, `NSSavePanel`, or `NSAlert`) is open. Once a modal panel closes, AppKit can leave cached `NSMenuItem.isEnabled` flags set to `false` until the next `NSMenu.update()`; `ShortcutPageRouting.route` therefore validates auto-enabled menu items directly through `NSMenuItemValidation` (and standard responder-chain items through the active responder target) instead of skipping them on a stale `isEnabled == false`.

Related: [[Find_In_Page]], [[Library_Drawer]], [[Native_Window_Ownership]].
