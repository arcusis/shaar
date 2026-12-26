# Site control center

The page toolbar's site controls button opens a native popover for the selected page and its owning profile. It never opens Chromium settings pages.

- **Extensions:** the profile's pinned extensions run on the selected page; the add button opens the Chrome Web Store catalog.
- **Permissions:** microphone, camera, location, notifications, pop-ups and sound are Chromium content-setting exceptions read and written through the pinned `ac_site_settings_get` / `ac_site_settings_set` services for the site's origin in that profile. On means allow, off means block; a setting still at Chromium's ask default reads off with "Asks first". Below the camera and microphone rows, a picker chooses which device the site uses when the computer has more than one; it is saved per profile and site in Shaar preferences, not in Chromium (see [[Media_Consent]]).
- **Security:** Chromium's security level for the visible entry. HTTPS pages open the macOS certificate viewer (`SFCertificatePanel`). The pinned engine reports only a summary of the page's leaf certificate (Chromium has no CDP `Network.getCertificate` any more, and the engine's DevTools calls do not deliver events), so Shaar reads the chain from a Network.framework TLS handshake with the site, sending no request, and shows it only when the leaf's SHA-256 matches the fingerprint Chromium reports for the page.
- **Actions:** Reload (Command-R); Hard Reload (Shift-Command-R, bypasses the cache); Clear Cache and Reload (empties the profile's HTTP cache, as Chromium's Empty Cache and Hard Reload does, then reloads bypassing the cache); Clear Cookies and Reload (deletes every cookie CDP `Network.getCookies` reports for the page URL, including partitioned ones); Clear All Site Data (`ac_site_data_clear`: cookies and storage for the registrable domain); Restart Page (discards the tab in place, releasing its renderer, then reloads it in a new process).

Reloads go through the store's reload path, so renderer-failure state and stale-target checks are shared with the toolbar and menu.

## Site permission questions

Bind a sheet or confirmation that shows a value to that value. Use SwiftUI’s `sheet(item:)` or `confirmationDialog(..., presenting:)` so the message and action receive the same selection. In Privacy & Security the reset question takes the full site origin, including the port. Dismissing it clears the selection. The real-window permissions scenario reads the origin from the question, confirms the reset and checks that the site must ask again.

The site’s notification switch records the profile choice. When that switch is on and macOS denies Shaar access, a note below the switch opens Shaar’s notification settings. The page also shows a dismissible note after Allow. Both check for a change while visible and hide the note once macOS grants access. See [[Media_Consent]] for the separate decisions.

## Private windows

Private windows have a separate native site panel with **Allow cookies for this site**, including site storage. It reads and writes the exact origin in the owning OTR profile; the granting window owns its lifetime. Shared OTR state and engine limitations are documented in [[Private_Browsing]]. Normal permission and extension controls keep their existing profile scope.

## Hover help and accessibility

The toolbar's site controls button and every interactive control in the popover use native macOS hover help with the system tooltip delay. Permission switches describe the site setting they change; certificate and action buttons describe their operation, including Reload and Hard Reload shortcuts. VoiceOver labels match the tooltip text.

Pinned extension buttons in both the toolbar and the popover show the extension name and a distinct, nonempty action title from Chromium's selected-tab action state. Missing, blank or duplicate titles fall back to the extension name. The title lookup reads only the selected native tab in its owning profile.

## Automatic picture-in-picture

The toggle reads and writes the playback feature's per-site setting ([[Media_Playback]]): `BrowserStore.automaticPictureInPictureAllowed(for:profileID:)` and `setAutomaticPictureInPicture(_:for:profileID:)`, keyed by the page's site in its profile. Saving notifies the window engines, which apply the choice to that profile's open pages. The pinned engine has no per-site content setting for it.

## Verification

`SiteControlsProbe` runs in both engine fixture phases on an authored page at `site-controls.localhost`, a site no other probe uses. It checks permission round trips and persistence across restart, the automatic picture-in-picture toggle saving for one site only, each action's effect on cookies and storage, Restart Page without a renderer failure, and offscreen light and dark captures with live engine state. HTTPS certificate retrieval and the certificate sheet are not exercised by the fixture; the handshake and fingerprint match were checked once against a public HTTPS site.

Clear All Site Data clears cookies first, then page storage. The cookie clear is asynchronous, so the page storage step checks the target again, and its script compares `location.origin` with the target's origin before touching localStorage, sessionStorage or IndexedDB. If the tab navigated meanwhile, the script returns `false` without clearing and the action reports a failure instead of wiping another site's storage. Tests: `BrowserEngineSiteControlsTests`.

`ExtensionManagementTests` covers action-title formatting and fallback. `ExtensionProbe` checks default and runtime-updated per-tab action titles through the pinned engine. Offscreen captures establish layout only; they do not exercise physical hover timing or VoiceOver speech.

Related: [[Automatic_Picture_In_Picture]], [[Media_Consent]], [[Renderer_Recovery]], [[Keyboard_Commands]], [[Engine_Interop_Boundary]].
