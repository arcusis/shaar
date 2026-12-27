# Native window and tab ownership

The native bridge assigns each window a distinct identity. Each window owns tab selection, Find sessions, extension popups and close state. Live tabs bind both their profile and native window; implicit reassignment and unknown-window fallback are rejected. One shared runtime dispatcher routes events to window-specific application clients.

Profile library/download events reach every registered client using that profile; tab, popup, Find, and consent events retain their owning window. The native host restores every saved window model, including older sessions with multiple windows; no storage migration or window deletion is needed. Normal New window entry points and the “Show sidebar in new windows” setting are removed.

The stored sidebar preference remains readable for compatibility. Dock reopen is handled after engine startup: without a managed main window it attaches one full main window with its sidebar visible, and repeated reopen reuses that window. Private and mini window paths remain available. File/Edit/Tabs actions resolve the actual key browser window, its sheet parent, or an explicitly owned extension popup; unknown key windows cannot fall back to another account. Modal state disables underlying page actions. Shift-Command-W closes the owning window; Command-W closes the selected tab or an empty window.

Engine-created normal-profile windows now enter the managed native host. Page `window.open` popups use the public adoption API after insertion notification unwinds; extension `chrome.windows.create` uses a fresh empty host before Chromium attaches its browser. The pinned engine reports extension popup browsers as `app`; that category also receives a managed context. Requested profile and known opener determine account/Space placement.

Opener messaging survives page-popup adoption, background extension requests retain saved focus, and confirmed last-tab closure retires an engine-created empty window. An extension attempt to move an existing live tab into another window is returned to its original owner with its document, ordering and selection retained; user-facing cross-window tab transfer is not implemented. Declined requests use an unseen, unsaved internal host which closes immediately, avoiding Chromium's stock-window fallback.

Engine-requested popup windows, including OAuth sign-in popups such as "Sign in with Google", are brought to the front once adopted (`makeKeyAndOrderFront`) when the host presents visible windows (#3766). A hidden verification host keeps restoring the previous focus, so probes still preserve `focusedWindowID` (#3768).

## Popup size and position (#3949)

A `window.open` popup that names a size opens with a page of exactly that size.

- The engine passes the bounds Chromium already checked through `shaar_config.on_bounded_window_request`. An engine or app that only knows `on_window_request` still opens the popup, without a size. `popup` without a size, and extension windows, also arrive without one.
- `BrowserChromeLayout.popupChromeSize` is the space Shaar draws around the page, and `NativeWindowPlacement.popupFrame` adds it, converts the corner the page named from Chromium's top-left origin, and keeps the whole window on one screen. Without a position the popup opens 22 points right of and below its opener, as in Chromium. The engine tells the two apart by the page's own `has_x` and `has_y` flags: Chromium has already moved an unnamed corner below the menu bar when tab adoption sees the bounds, so a corner other than (0, 0) proves nothing.
- A sized popup opens with its sidebar hidden, because Chromium's popup has no tab strip. Below `compactTitlebarRowWidth` (600 points, narrower than any normal window) the titlebar row shows only the address, capture state and site controls, so the address stays readable. Neither the row nor the sidebar may widen the page.
- The size of a popup below 760 by 520 is not saved, because Shaar does not restore windows that small.

`scripts/test-popup-windows.py` proves this and [[Automatic_Picture_In_Picture]]'s document window on a real engine, in hidden windows. Popups and new-window links from private windows open as a tab of the same window (patch 0201), and account sign-in popups keep their own fixed size.

## New-window links (#4113)

Shift-click on a link and Open Link in New Window reach Chromium's navigator as `NEW_WINDOW`, not through tab adoption. The app keeps Chromium's own tabbed windows off the screen (`InstallHiddenBrowserWindowSuppressionGuard`), so these clicks have to take the way of a requested window.

- Patch `0202-shaar-new-window-links.patch` marks that request `engine_requested`, so it takes the same way as `chrome.windows.create`: `CreateEngineRequestedBrowser` asks the app for a "normal" window, which has the usual size and comes to the front. Without a user gesture or without a window from the app nothing opens and no page is loaded.
- These clicks give the page no `window.opener`, as in Chromium. `FindOpenerContents` therefore also asks the tab strip which tab the link was in, and the new window opens in that tab's Space.
- The window closes with its last page, like every window the engine requests, and Reopen Last Closed Window does not offer it.

Open Link in Incognito Window in a regular window: if the profile has an open private window, Chromium opens a tab in it. If not, `DispositionForNavigation` stops the navigation and sends `openURLRequested` with the disposition `newPrivateWindow`. The app opens the window with `PrivateBrowserHost.openWindow(from:showing:)`, because setting up a private context is asynchronous. The page is then loaded like a typed address, so an `http` link asks first.

Behind it, `LifecycleObserver::OnBrowserCreated` looks at every browser window Chromium makes. If it is of a kind the app keeps off the screen (tabbed or web app) and no Shaar window owns it, it is closed with its pages and one log line, without the address. It waits two tasks, because Chromium's asynchronous `CreateBrowserWindow` hands the window to its caller in a task posted after its creation. Popup windows, such as an extension's `chrome.identity` sign-in, undocked developer tools and floating documents do appear on screen and stay.

## Mini window routing

External links from command-line tools, MCP servers and other apps open in a Mini window. `MiniLinkRouter` (#3766) picks the destination Space in this order and falls back to the last active Space when none applies or the match is ambiguous:

1. An account hint in the URL (`login_hint`, `email`, `user`, `username`) matched against the connected accounts of each profile.
2. A workspace domain hint: `hd`, `domain_hint` or `domain`, a Microsoft Entra tenant in the `login.microsoftonline.com` path, or the domain of a non-consumer email address.
3. A remembered manual choice for the routing host, saved when the user picks another Space in the Mini window (kept in `BrowserPreferencesStore`).
4. A Space that uniquely owns the host in Favorites, pinned or open tabs or folders. For OAuth URLs the host inside `redirect_uri` or `continue` is used instead of the identity provider's host.

`MiniLinkRouterTests` covers the ordering. Links to local hosts are never remembered.

Tab-selection changes reported by Chromium update the owning window's model and saved selection. Activating an existing tab in another Space using the current profile reveals its Space and folder without moving or duplicating the page. Stale Find/consent/popup context is canceled. Engine activation in an inactive profile does not switch the displayed account. Host-created background tabs and host profile/ordering operations retain the application's selected tab. Model selection updates during the engine notification; tab-strip reconciliation waits until that notification unwinds.

Shaar draws its own top bar, so `WindowDragView` (`WindowDragRegion.swift`) owns title bar clicks in normal and private windows: a single click drags the window, and a double-click performs the System Settings choice under Desktop & Dock (`AppleActionOnDoubleClick`: Fill and Zoom both call `zoom(_:)`, which fills the visible screen and toggles back; Minimize; Do Nothing), falling back to the older `AppleMiniaturizeOnDoubleClick` flag (#3808).

Related: [[Managed_Host_Verification]].

## Closing secondary windows (#3847)

Reopen Last Closed Window is recorded only for a normal window that still has tabs. Engine-requested and authored popups, and windows closed after their last tab, leave the previous entry alone (`NativeBrowserHost.shouldRecordClosedWindow`).

A Mini window follows its target: when the target window closes, or is rebuilt after a lost renderer, the Mini window re-targets to another window that has a Space on the same profile, and closes if none exists. An update relaunch runs `persistQuitSnapshot()` (geometry flush, pre-close backup, snapshot, saves) before `detach()`, the same as a normal quit. `WorkspaceQuitPersistenceTests` covers each path.

## Lost windows and windows closed on purpose (#3910)

`NativeBrowserHost.recoverLostWindow` rebuilds a managed window around the same store when its engine window is gone but nobody asked to close it: a window-closed event for a window whose selected tab has a failed page, or Reload finding the engine window missing (`BrowserEngine.ensureLiveWindow`). Since #3726 a window the runtime marks as closing is closed for good, even under a failed page.

The bridge marks every close that way: `closeWindowID` before `window_close`, and `NSWindowWillCloseNotification` for host-window closes. Since #4032, `NSWindowWillCloseNotification` also calls `closeWindowID` before `finishWindowID:` whenever the window was not already closing through `closeWindowID` and the engine is not quitting, so closing a Mini or regular window with the red close button tears down its hidden Chromium `Browser` and ends its pages instead of leaving them running hidden (`_shaarClosingWindowIDs` prevents re-entering `window_close` when `FinalizeWindow` closes the host `NSWindow`; covered by `HostWindowCloseTests`).

Private windows mirror this via `observePrivateHostWindowClose:windowID:contextID:`, guarding re-entrancy with `window[@"closing"]` and `!self.isQuitting`, calling `shaar_window_close`, and calling `finishPrivateWindowID:` (which removes `closeObserver`; `ARCClearPrivateShaarState` removes it on teardown as well). Both observer installers copy the string keys and remove any existing observer before storing a replacement. So a real Chromium or red-button close never takes the recovery path; only a window-closed event without the closing mark does.

The `engine_fixture.py --reload-window` mode proves both sides in hidden windows. It simulates a lost window with `retireClosedWindowID`, which reports the close without marking it, and requires the host to rehome the failed pinned tab into a hidden replacement on Reload. It then closes the window through `closeWindowID` under a failed page and requires the window to stay closed and Reload to be refused. The simulated loss leaves the retired Chromium window open, hidden, until the probe quits; the mode does not prove what makes a real engine window disappear without a close.

## Floating windows (#3986)

Picture-in-picture windows are Chromium's own and match no managed window, so every page command was refused while one had the keyboard. `FloatingPageWindows` finds the browser window behind it:

1. A floating video: the window whose tab the engine reports (regular and Mini windows).
2. Otherwise the browser window that had the keyboard when the floating window appeared. A page needs a click to open one.
3. The floating document carries the title of its page. If the window from step 2 has no tab with that title and exactly one other window does, that one is the owner.

The engine does not name the owner of a floating document, hence steps 2 and 3. If several windows could be the owner, there is none and page commands stay refused: a guess could open a private window's command in a regular profile.

When a floating window closes while it has the keyboard, its owner gets it back, only if Shaar is the active app and the owner is visible in the current Space. See [[Keyboard_Commands]] for what each shortcut does.

## Keyboard focus ownership (#4016, #4063)

`BrowserStore.keyboardHolder` (`PageKeyboard.swift`) is the one rule: a sheet, the side panel, the command panel, the find field, then the page. The command panel, the find field and the page all read it. `PageKeyboard.focusPage` gives the page the keyboard after a panel closed or a tab was chosen.

It does nothing when the page has it already, because the engine first gives it to the outer view of the page, and the page would see a `blur` and a `focus`. `takeFreeKeyboard` does so only when nothing else has it, and is asked by `ChromiumPageContainerView` when its window comes into use or the page enters it, after a page is restored, and on the main queue after a new document commits. A cross-origin sign-in can replace the inner renderer without changing either the window or the page container. A hidden responder inside the page gives way only when the replacement is visible. A field or the developer tools keep the keyboard.

- `makeFirstResponder` accepts the outer view of a page and returns true, but no key arrives there. `keyView` finds the inner view that takes keys.
- AppKit passes the keyboard on to the next control, often one in the sidebar, when the page that has it is hidden. A tab chosen while its window is not in use therefore releases it, and the page takes it once the window comes into use.
- A window opened without a user gesture comes to the front without the keyboard (`mayTakeKeyboard`).

In runs 51958217953 and 51968843432, Accessibility showed the SwiftUI host around the page as focused on windows 94 and 104. No letter reached the field. Accessibility alone cannot identify AppKit's first responder. In the window tests an ancestor that accepts first responder prevents the usual free-keyboard check from helping. For the first document of a popup opened by a click, a view around the page now hands the keyboard on to the page. A control beside the page keeps it.

In run 51950528667, sign-in window 70 reported focus on load and a blur by its first resize. AppKit still sent every letter to the field while `document.hasFocus()` remained false. Shaar checks that one bit 100 ms after the first committed document has a view in its own key window. If Chromium takes the view away during native activation, the check waits for the view to return. Only an explicit loss of focus calls for another handoff to Chromium. The reply must still belong to the same document, page view and key window, with the keyboard still inside that page and no sheet in front. Other tabs and later navigations do not run this check.

`LocationQuestion` (#4025) brings Shaar back after the macOS question about location. The question leaves Shaar active until the user clicks it; then `CoreLocationAgent` becomes the active app and stays so after the answer. `locationManagerDidChangeAuthorization` reports Allow and Don't Allow alike. It, Shaar's `didResignActive` and the workspace's `didActivateApplication` arrive within milliseconds in no fixed order, so each of them checks.

Shaar returns once for an answer, to the window that had the keyboard, and only when the user came to the question from Shaar and went nowhere else. `NSApplication.activate` promises nothing: in one recorded run the window came to the front and the app stayed inactive. So Shaar asks up to three more times within two seconds.

It stops when it is active, when another app comes forward, after any click or modifier key, when its window is closed or on another Space, and when macOS asks again. A plain key does not stop it: somebody who types right after the answer is waiting for the keyboard. The macOS question about the microphone needs none of this, because macOS makes Shaar active again itself.

## A page that brings itself forward

`window.focus()` lets a page bring its tab forward for five seconds after a click. Chromium then shows and activates its own window of that tab. In Shaar that window is hidden, but `NativeWidgetNSWindowBridge::SetVisibilityState` calls `activateIgnoringOtherApps:` before it orders the window. So Shaar came over the app that the person had gone to meanwhile.

`ARCActivationGuard` stops this. For five seconds after the person left Shaar, the hidden window answers `activationIndependence` with yes, and Chromium leaves the app alone. The tab still comes forward inside its own window. A window that a page opens in this time does not bring Shaar forward either.

- A click on a website's notification uses the same call. Chromium asks macOS not to activate the app for it, so this is the only thing that brings Shaar forward. The guard therefore steps aside for five seconds after the notification delegate reports a click, and while Notification Center is in front.
- A notification that stays until it is answered (`requireInteraction`) belongs to a helper process, whose delegate Shaar does not see. If it is clicked within five seconds after leaving Shaar and Notification Center does not become the front app, Shaar stays behind. The tab is chosen all the same.
- A link from another app, the Dock and Back to Tab do not depend on this call. macOS activates Shaar for the first two, and `showRequestedTab` for the last.
- For a private tab the engine sends `activationRequested` for every such call, because it cannot tell Back to Tab from `window.focus()`. The app selects the tab each time. It brings the private window and Shaar forward only while the user is using a floating window (`FloatingPageWindows.isInUse`): the click or key that the app is handling went to one, or one has the keyboard.
