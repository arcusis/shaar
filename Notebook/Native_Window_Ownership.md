# Native window and tab ownership

The native bridge supports distinct window identities with window-owned tab selection, Find sessions, extension popups, and close state. Live tabs bind both their profile and native window; implicit reassignment and unknown-window fallback are rejected. One shared runtime dispatcher routes events to window-specific application clients. Profile library/download events reach every registered client using that profile; tab, popup, Find, and consent events retain their owning window. The native host restores every saved window model, including older sessions with multiple windows; no storage migration or window deletion is needed. Normal New window entry points and the “Show sidebar in new windows” setting are removed (#393). The stored sidebar preference remains readable for compatibility. Dock reopen is handled after engine startup: without a managed main window it attaches one full main window with its sidebar visible, and repeated reopen reuses that window. Private and mini window paths remain available. File/Edit/Tabs actions resolve the actual key browser window, its sheet parent, or an explicitly owned extension popup; unknown key windows cannot fall back to another account. Modal state disables underlying page actions. Shift-Command-W closes the owning window; Command-W closes the selected tab or an empty window. Physical shortcut/focus and native close-cancellation acceptance remain open.

Engine-created normal-profile windows now enter the managed native host. Page `window.open` popups use the public adoption API after insertion notification unwinds; extension `chrome.windows.create` uses a fresh empty host before Chromium attaches its browser. The pinned engine reports extension popup browsers as `app`; that category also receives a managed context. Requested profile and known opener determine account/Space placement. Opener messaging survives page-popup adoption, background extension requests retain saved focus, and confirmed last-tab closure retires an engine-created empty window. An extension attempt to move an existing live tab into another window is returned to its original owner with its document, ordering and selection retained; user-facing cross-window tab transfer is not implemented. Declined requests use an unseen, unsaved internal host which closes immediately, avoiding Chromium's stock-window fallback. Private-session support, real vendor/OAuth window flows, popup-specific geometry/appearance and complete window-type coverage remain separate gates.

Engine-requested popup windows, including OAuth sign-in popups such as "Sign in with Google", are brought to the front once adopted (`makeKeyAndOrderFront`) when the host presents visible windows (#3766). Earlier they could stay invisible off screen. A hidden verification host keeps restoring the previous focus, so probes still preserve `focusedWindowID` (#3768).

## Mini window routing

External links from command-line tools, MCP servers and other apps open in a Mini window. `MiniLinkRouter` (#3766) picks the destination Space in this order and falls back to the last active Space when none applies or the match is ambiguous:

1. An account hint in the URL (`login_hint`, `email`, `user`, `username`) matched against the connected accounts of each profile.
2. A workspace domain hint: `hd`, `domain_hint` or `domain`, a Microsoft Entra tenant in the `login.microsoftonline.com` path, or the domain of a non-consumer email address.
3. A remembered manual choice for the routing host, saved when the user picks another Space in the Mini window (kept in `BrowserPreferencesStore`).
4. A Space that uniquely owns the host in Favorites, pinned or open tabs or folders. For OAuth URLs the host inside `redirect_uri` or `continue` is used instead of the identity provider's host.

`MiniLinkRouterTests` covers the ordering. Links to local hosts are never remembered.

Tab-selection changes reported by Chromium update the owning window's model and saved selection. Activating an existing tab in another Space using the current profile reveals its Space and folder without moving or duplicating the page. Stale Find/consent/popup context is canceled. Engine activation in an inactive profile does not switch the displayed account. Host-created background tabs and host profile/ordering operations retain the application's selected tab. Model selection updates during the engine notification; tab-strip reconciliation waits until that notification unwinds.

Shaar draws its own top bar, so `WindowDragView` (`WindowDragRegion.swift`) owns title bar clicks in normal and private windows: a single click drags the window, and a double-click performs the System Settings choice under Desktop & Dock (`AppleActionOnDoubleClick`: Fill and Zoom both call `zoom(_:)`, which fills the visible screen and toggles back; Minimize; Do Nothing), falling back to the older `AppleMiniaturizeOnDoubleClick` flag (#3808).

Related: [[Managed_Host_Verification]], [[Native_Window_Verification]].

## Closing secondary windows (#3847)

Reopen Last Closed Window is recorded only for a normal window that still has tabs. Engine-requested and authored popups, and windows closed after their last tab, leave the previous entry alone (`NativeBrowserHost.shouldRecordClosedWindow`). A Mini window follows its target: when the target window closes, or is rebuilt after a lost renderer, the Mini window re-targets to another window that has a Space on the same profile, and closes if none exists. An update relaunch runs `persistQuitSnapshot()` (geometry flush, pre-close backup, snapshot, saves) before `detach()`, the same as a normal quit. `WorkspaceQuitPersistenceTests` covers each path.

## Lost windows and windows closed on purpose (#3910)

`NativeBrowserHost.recoverLostWindow` rebuilds a managed window around the same store when its engine window is gone but nobody asked to close it: a window-closed event for a window whose selected tab has a failed page, or Reload finding the engine window missing (`BrowserEngine.ensureLiveWindow`). Since #3726 a window the runtime marks as closing is closed for good, even under a failed page. The bridge marks every close that way: `closeWindowID` before `window_close`, and `NSWindowWillCloseNotification` for closes Chromium starts (user, extension). So a real Chromium close never takes the recovery path; only a window-closed event without the closing mark does.

The `engine_fixture.py --reload-window` mode proves both sides in hidden windows. It simulates a lost window with `retireClosedWindowID`, which reports the close without marking it, and requires the host to rehome the failed pinned tab into a hidden replacement on Reload. It then closes the window through `closeWindowID` under a failed page and requires the window to stay closed and Reload to be refused. Before #3910 the mode used `closeWindowID` for the lost-window case, which #3726 had turned into a deliberate close, so it failed on 0.3.2 and 0.3.3 with "No replacement window". The simulated loss leaves the retired Chromium window open, hidden, until the probe quits; the mode does not prove what makes a real engine window disappear without a close.

## Floating windows (#3986)

Picture-in-picture windows are Chromium's own and match no managed window, so every page command was refused while one had the keyboard. `FloatingPageWindows` finds the browser window behind it:

1. A floating video: the window whose tab the engine reports (regular and Mini windows).
2. Otherwise the browser window that had the keyboard when the floating window appeared. A page needs a click to open one.
3. The floating document carries the title of its page. If the window from step 2 has no tab with that title and exactly one other window does, that one is the owner.

The engine does not name the owner of a floating document, hence steps 2 and 3. If several windows could be the owner, there is none and page commands stay refused: a guess could open a private window's command in a regular profile.

When a floating window closes while it has the keyboard, its owner gets it back, only if Shaar is the active app and the owner is visible in the current Space. See [[Keyboard_Commands]] for what each shortcut does.

## Returning keyboard focus after notifications and system prompts (#4016, #4025)

Chromium's outer `WebContentsViewCocoa` container does not accept first responder; its visible `RenderWidgetHostViewCocoa` child owns keyboard input. `PageFocusTarget` resolves that focusable descendant so `BrowserEngine.focusPage` and `PrivatePageSession.focusPage` move AppKit first responder directly to the page view rather than stalling on the non-focusable container.

When Chromium activates an existing tab (such as after a notification click via `window.focus()` or `clients.focus()`), view reattachment in `restoreSelectedPageAfterActivation` and window reactivation on `NSWindow.didBecomeKeyNotification` restore first responder to the selected page when no overlay (`CommandPanel`, `PageFindBar`, sheet, library drawer, save prompt, extension popup, pending space deletion, pending private HTTP confirmation) or active non-page control (such as a sidebar text field or DevTools view) owns focus (#4016).

When macOS activates Shaar with no key or modal window (`NSApplication.didBecomeActiveNotification`), `AppActivationKeyWindowRestorer` makes the most recently key eligible browser, Mini, or Private window on the active Space key, falling back to `workspace.focusedWindowID` and then any other eligible managed window. When a user approves a site's location request while macOS location authorization is `.notDetermined`, `LocationPromptWindowRestorer` observes CoreLocation's authorization transition and reactivates the requesting visible window once the system prompt completes, skipping restoration when a modal window is active and cancelling immediately if the user switches to another regular app (#4025). `WindowFocusRestorationTests` covers each path offscreen.
