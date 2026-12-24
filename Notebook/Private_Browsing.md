# Private browsing

Private windows use the pinned engine's primary off-the-record (OTR) profile for their source profile. They share temporary cookies and storage with other private windows for that profile. Regular windows retain their persistent profiles. Closing the last private window releases its OTR profile. Private tabs and cookie allowances are not written to Shaar's workspace or preferences. Private views and their editable bindings keep weak store references; the native host owns the store. The page adapter carries immutable window/context IDs instead of retaining the model, so cached SwiftUI actions and editors cannot extend private-store lifetime. Confirmed closure ends field editing and retires the optional SwiftUI root before clearing the store; see [[Private_Fixture_Readiness]].

New private tabs show a native start page with the shared browser search command and live protection status. `about:blank` remains an internal engine placeholder; it is not the presented start page or address-field text. If a security interstitial's "Back to safety" action has no earlier page and Chromium navigates the tab to its internal New Tab page (`chrome://newtab/`), `PrivatePageSession` redirects the tab to `about:blank` so the native private start page returns instead of Chromium's New Tab page. The Privacy & Security settings pane lists the private-window controls. These are engine defaults, not user preference switches. The private site controls retain the exact-origin cookie allowance.

## Cookies and data of websites

**Settings > Privacy & Security > Private Windows** decides whether websites may save cookies and data in private windows (`PrivateWindowPreferences`). They may until the user chooses **Block for every site**. The choice counts for every profile. It is read when the first private window of a profile opens and holds until the last one of that profile closed, so an open page never loses its data.

This needs an engine with `shaar_private_session_site_data`, from interface 1.34 on. With an older one Settings offers no choice, and private windows block what websites save.

- A session always opens with the rule that nothing may be saved. `createPrivateContextID` calls the function once, right after that. If the engine refuses, the session keeps the strict rule and the window opens with it.
- `ARCPrivateProtectionsAreActive` compares the status of the engine with the rule that the session was given. Where websites may save, the engine also has to say that cookies of other companies are blocked. Without that no window opens.
- The start page and the site controls show what the engine reports, not what the setting asks for.
- Where websites may save, the bridge writes no rule before a navigation. **Allow cookies for this site** is on, and turning it off blocks the site until the last private window of the profile closes.

All of it is in the memory of the engine's off-the-record profile and ends with it. Trackers, cookies of other companies, HTTPS-only browsing, referrers and permissions are the same with both choices. The next section describes the strict rule.

## Shaar private-session defaults (#364)

The Shaar bridge opens a private session for an already loaded regular profile and installs the bundled tracker rules. Before creating a private window, it reads `shaar_private_session_privacy_status` and `shaar_private_session_tracker_status` from that session. Creation fails unless the readback confirms an OTR profile, a global cookie block, HTTPS-Only Mode, disabled referrers, `disable_non_proxied_udp` WebRTC policy without IP exceptions, disabled extensions, and an installed nonempty tracker ruleset. The bridge uses `dlsym` for the new ABI symbol so a missing engine capability fails closed rather than silently claiming protection. It never writes these defaults to a regular profile.

Chromium's cookie content setting governs cookies and site storage. The exact-origin **Allow cookies for this site** control remains temporary for the OTR session. It is scoped to the selected private tab and the granting window; closing that window revokes its allowance.

The hidden Shaar preview probe records the live policy JSON and evaluates each field separately. The hosted Shaar first-tab job also opens an OTR context and requires every policy readback to pass before releasing it. With the shaar.10 test pin, local first-tab policy readback and the broader hidden preview each passed 3/3 runs: all seven OTR checks were active, the preview opened a private window, and every window remained hidden. These reports establish native configuration readback and hidden private-window creation. The existing private privacy fixture exercises cookie and storage blocking, per-site allow/revoke, tracker requests, and normal-window controls through the Ardia path; it does not establish Shaar native behavior. Shaar initial/restart loopback behavior remains a separate verification boundary.

The earlier sections below describe the pinned Ardia path and its limits. They remain relevant while Ardia is the shipping default.

## Supported protections

Before host-requested navigation, `ChromiumPrivatePrivacy.mm` applies `ac_site_settings_set` using the loaded source profile's path and `offTheRecord: true`. This selects its existing OTR profile without binding an OTR identity as a regular service profile.

- Cookies and site storage are blocked for the destination origin. Camera, microphone, location, and notifications are also blocked there, overriding inherited regular-profile exceptions. Private permission requests reaching Shaar's engine delegate are denied without presenting native prompts.
- `credentials_enable_service`, `autofill.profile_enabled`, and `autofill.credit_card_enabled` are disabled on the OTR profile before private window creation. Creation fails if the values do not read back as disabled. Regular profile preferences are unchanged.
- Native address/search submission prefers HTTPS. An explicit HTTP address requires a warning with **Try HTTPS**, **Continue with HTTP**, and **Cancel**. HTTPS failures never silently fall back. This is a native navigation guard; the engine cannot enforce it for all page links and redirects.

A content-setting failure prevents the requested navigation and reports failure. The bridge checks transient ownership before loading the page.

## Per-site cookie allowance

The private site control center reads the actual OTR cookie setting. **Allow cookies for this site** permits cookies and storage for the exact selected origin. The bridge checks tab, window, context, selected tab, and origin; stale controls cannot change a different page. **Reload after changing the switch:** Chromium caches storage access decisions in existing documents.

Private windows for the same source profile share this setting. Turning it off blocks the origin across those private windows. Closing the window that granted an allowance revokes it even if other private windows remain open. Revocation blocks access after reload but does not delete existing data; the OTR profile erases data after its last private window closes. This does not claim independent per-window cookie jars.

## Pinned engine limitations

These are unsupported defaults, not completed guarantees. The start page discloses them.

1. **No global OTR cookie/storage default.** `ac_site_settings_*` accepts HTTP(S) origins, rejects a wildcard origin, and writes primary/secondary patterns scoped to that site. There is no exposed default-content-setting setter. Guards do not cover every redirect, page link, cross-origin frame, worker, or alternate storage partition. No JavaScript replacement of storage APIs is used.
2. **CDP network settings do not survive idle detach.** The pinned `DevToolsCaller::MaybeDetachSoon` schedules `DetachIfIdle` before delivering a completed command's reply. Network-domain state disappears when the client detaches. Both `Network.setBlockedURLs` forms and `Network.setCookieControls` can acknowledge success without protecting subsequent traffic. Paired loopback probes observed an explicitly blocked tracker hostname and HTTP URL still loading after acknowledgement. Production therefore does not issue these ineffective commands or claim tracker blocking, forced third-party cookie restrictions, blanket third-party request blocking, or engine-wide HTTPS-only behavior. A bundled filter list cannot be applied through this session API. Keeping a synthetic page promise pending or polling commands would not provide a reliable persistent privacy policy.
3. **Request interception events unavailable.** The native CDP adapter consumes command replies and drops events, so `Fetch.requestPaused` cannot be handled through this public API.
4. **Referrer trimming and WebRTC local-IP limits unavailable through private-only preferences.** The host boolean allowlist excludes `enable_referrers`, `webrtc.ip_handling_policy`, and cookie-policy preferences. No string/integer preference setter is exposed. Process-wide command-line switches such as `--force-webrtc-ip-handling-policy=disable_non_proxied_udp` would also change regular browsing and are not used.
5. **Previously permitted private extensions cannot be disabled per OTR session.** Shaar does not enable extensions for private browsing or expose extension controls there. The API has no OTR-only extension-disable operation; hiding extension UI would not stop engine execution.
6. **Permission scope remains bounded.** Per-origin content settings and denied delegate requests do not establish a universal denial across every inherited permission, frame, and redirect. Browser-domain CDP permission overrides are session state, not a durable substitute for a private profile policy.

Source evidence: [pinned Ardia revision](https://github.com/mantrakp04/ardia/tree/91e17a5655519d2dc385ec8452432469232ff9af), specifically `ac_engine.cc` (`Call` and the `offTheRecord` selector), `ac_site_settings.cc` (`SiteOf`, `kTypes`, and `SetContentSettingDefaultScope`), `ardiacore_api.mm` (`IsHostPreference`, boolean setters, and primary OTR creation), and `ac_devtools_call.mm` (idle detach and reply-only dispatch). Vendored headers remain unchanged. No private engine symbols or modified engine build are used.

## Tabs, folders and Spaces

A private window has tabs, folders, Split View and Spaces, all in memory. It has no pinned tabs and no Favorites, because all its pages end with it: `BrowserStore.keepsPages` is false there. The menus, the menu bar, the drop places and the calls of the store all ask this one property. A new folder stands among the tabs (`newFolderSection`), and a tab that is held over another tab makes a folder of both (`makesFolder(from:)`); in other windows that works over a pinned tab. The menu of a Space is the same as in other windows, without **Set Profile**: a private window belongs to one profile.

## Verification

`bash scripts/test-engine.sh --private-window` runs normal/OTR loopback checks in initial and restart phases. `*-private-privacy.json` separates supported behavior from observed unsupported controls: document and network cookies, local/session storage, IndexedDB, allow/revoke after reload, denied permission states, normal/OTR preference isolation, wildcard rejection, and ineffective CDP network commands. Negative capability checks do not mean tracker or HTTPS-only enforcement passed.

An authored `tracker.localhost` surrogate and the normal fixture use the owned loopback listener. No tracker endpoint is contacted and no macOS DNS setting is changed. Normal positive controls distinguish unavailable services and CSP failures from privacy behavior. The lifecycle fixture also checks allowance revocation when its granting window closes, profile isolation, cleanup, and private-history exclusion against a nonempty normal-history control.

The live private site-control model also supplies offscreen light/dark panel captures and a stale-origin rejection check. The real hidden product host saves `start-<phase>-light.png` and `start-<phase>-dark.png`. These view-only captures do not order windows or capture the desktop. Source tests cover selected-engine search, HTTP consent, tab-selection invalidation, and transient cleanup. The runner prints its owned process PID before launch observation or exact-PID cleanup signals.

Private windows leave no trace outside the window. They never advertise the current page through Handoff: `BrowserHandoff.publishedURL(_:isPrivate:)` returns nil for private stores, so the `NSUserActivity` is inactive and other devices see nothing. The Inspector's Copy for AI does not write its element screenshot to `~/Library/Caches/<app>/Inspector` in a private window; the image goes to the pasteboard only (see [[Shaar_Inspector_AI_Copy]]). Tests: `BrowserHandoffTests`, `PrivateInspectorTests`.

Physical focus, real-site compatibility, global cookie denial, tracker blocking, WebRTC behavior, referrer trimming, extension-disable enforcement, and signed release behavior are not established by these probes.

`PrivatePageSession.liveTabs` is observable so confirming an HTTP navigation prompt updates `PrivateInspectorPage` and attaches the native view to `PrivateBrowserPage` immediately (`isLive` passed explicitly), and `confirmHTTP` gates `selectedTabID` on `selectPrivateTabID` returning `true` before restoring the selected page (#3988).

Related: [[Site_Control_Center]], [[Engine_Interop_Boundary]], [[Source_And_Native_Verification]].
