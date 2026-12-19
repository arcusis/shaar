# Project overview and verification boundaries

Shaar ([[Product_Identity]]) is an early public beta macOS browser built with SwiftUI/AppKit and a pinned Chromium engine. Its architecture includes Profiles for isolated browser data, Spaces for tab organization, native and private windows, a command launcher, bookmarks/history, downloads, a sidebar media player and automatic picture-in-picture.

A Profile owns browser accounts, persistent engine data, and Profile preferences. A Space references a Profile and owns its tab organization and theme. Explicitly shared Profiles allow multiple Spaces to use the same website account data. Each native window owns its live tab identities and selection.

Source builds and authored fixtures establish only their stated code and integration boundaries. They do not by themselves establish physical input behavior, compatibility with external services, release provenance, signing, notarization or distribution. See [[Source_And_Native_Verification]] and [[Build_And_Run]].

[[Versions]] explains the version numbers. The current Shaar version and build are in `scripts/release-config.sh`, the pinned engine is in `ThirdParty/ChromiumEngine/pin.json`, and [[Releasing]] lists every release. Shaar `v0.3.0` (build 4, engine `shaar.56`) shipped on 2026-12-09, following `v0.2.1` on 2026-11-22. Shaar `v0.3.1` (build 8, engine `shaar.59`) shipped on 2026-12-13. The 0.3 line adds authenticated Widevine playback (0.3.0 only), docked extension side drawers, immediate Global Extensions sync, Bitwarden passkey, popup and `window.close()` fixes, Edit and Hebrew keyboard shortcuts, native HTML5 fullscreen video, smart Mini window routing, page context actions and Inspector Copy for AI, while the SwiftUI DevTools panels remain retired. See [[Shaar_0.3_Releases]] for scope, engine tags and limits, and [[Releasing]] for the release process.

Shaar 0.3.4 has three user-visible limits. It does not include Google Widevine, so some protected audio and video may not play. It disables FedCM sign-in prompts to prevent a crash. It cannot use passkeys from iCloud Keychain ([issue #296](https://github.com/arcusis/shaar/issues/296)); Bitwarden's own passkey prompts are separate and work. See [[Bitwarden_Compatibility]].

Production work between `v0.2.1` and `v0.3.1` (merged pull requests #3760 to #3788):

- Hardening of the Swift and Objective-C++ engine boundary, importers, signing and the Chromium 157 layer (#3760); see [[Engine_Interop_Boundary]], [[Engine_Module_lifecycle]] and [[Engine_Source_Build]].
- Sign-in typing, Profile Color layout and launch reveal fixes (#3761); the full-screen launch animation (#3765); see [[Launch_Experience]].
- Extensions, Bitwarden passkeys and Copy for AI (#3765); see [[Bitwarden_Compatibility]], [[Shared_Extension_Home]] and [[Shaar_Inspector_AI_Copy]].
- Sidebar polish, Faith and Flags Space icons, Meet and Teams permissions, automatic Picture in Picture triggers, OAuth popups and Mini routing (#3766); see [[Space_Icon_Picker]], [[Media_Consent]], [[Automatic_Picture_In_Picture]] and [[Native_Window_Ownership]].
- HTML5 fullscreen video, immediate Global Extensions sync, Command-click background tabs, the handbook (#3767); see [[HTML5_Fullscreen_Video]] and [[Public_Website_Design]].
- Private privacy probe defaults and hidden popup focus (#3768); real file URLs for download drags (#3769); see [[Download_Library]].
- Favicon persistence for all non-private tabs with a host fallback (#3773); see [[Favicon_Cache]].
- Page context actions, engine 58, fullscreen and Space fixes, the 0.3.1 version bump (#3775); the Space icon grid and deterministic verification (#3777); see [[Page_Context_Actions]].
- Inspector simulations that survive Chromium Developer Tools closing (#3781); see [[Shaar_Inspector_Page_Tools]].
- Automatic Picture in Picture ownership on quick switches (#3784) and delayed close on engine 59 (#3787).
- Public download links and playback limits for 0.3.1 (#3788).

The current production source is the authority for implementation state. Source and authored fixtures establish only their stated code and integration boundaries, not shipping-engine behavior or release provenance. See [[Shaar_State]] for the module map and [[Source_And_Native_Verification]] for proof boundaries. The Chromium 157 source-build runner exists, but normal bundles use the pinned prebuilt engine; see [[Engine_Source_Build]].

Related: [[Product_Identity]], [[Arc_Settings_Design]], [[Profile_Space_Isolation]], [[Notebook_Maintenance]].
