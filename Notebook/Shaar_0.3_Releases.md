# Shaar 0.3 releases

Shaar 0.3.0 (build 4) was published on 2026-12-09 and Shaar 0.3.1 (build 8) on 2026-12-13. Both run on Chromium 157.0.8103.51 with the Shaar engine layer. This note covers those two releases. The table in [[Releasing]] lists the later ones, and their notes are on [GitHub Releases](https://github.com/arcusis/shaar/releases). The release process is in [[Releasing]]; the engine build is in [[Engine_Source_Build]].

## Engine tags

| Tag (`engine-157.0.8103.51-`) | Published | Role |
| --- | --- | --- |
| `shaar.54` | 2026-12-07 | Five engine fixes for extensions and Bitwarden (#3765). Rebuilt as `.55`. |
| `shaar.55` | 2026-12-08 | `.54` rebuilt with probe exports for CI. Production pin from #3765. |
| `shaar.56` | 2026-12-09 | HTML5 fullscreen event bridge, immediate Global Extensions update, Cmd+Click background tabs (#3767). Shipped in 0.3.0. |
| `shaar.57` | 2026-12-09 | Direct CRX download for Global Extensions (#3772, closed unmerged). Never pinned by production. |
| `shaar.58` | 2026-12-12 | Page context menu support, embedded fullscreen handling, media session updates, private browsing and sign-in fixes (#3775). ABI minor 19. |
| `shaar.59` | 2026-12-12 | Picture in Picture polling decoupled from stalled browser threads (#3787). Shipped in 0.3.1. |

Production pins `.52` (#3760), `.53` (#3761), `.55`, `.56`, `.58` and `.59` over this period. The Chromium-side layer and patch series in `ThirdParty/ChromiumEngine` carry each change.

## Shaar 0.3.0

Scope, from the release notes and the merged pull requests (#3760 to #3769):

- **Extensions.** Extension popups dock in a right-hand side drawer that stays open when switching apps. Clicks, visibility, `activeTab` and permission prompts from extension popups were fixed, and a crash when an extension closes its own popup was fixed. See [[Bitwarden_Compatibility]] and [[Shared_Extension_Home]].
- **Password managers and sign-in.** Bitwarden's own passkey prompts open directly. Chromium's built-in password prompts are off. Microsoft Business profile sign-in completes. Double typing in sign-in fields was fixed (#3761).
- **Keyboard.** Copy, paste, cut, select-all and undo work on pages, DevTools, extension drawers and sign-in sheets. Hebrew keyboard layouts, Zoom In, Stop Loading (Command-.) and Command-click background tabs were fixed. See [[Keyboard_Commands]].
- **Mini windows.** External links choose a Space from account and domain hints; see [[Native_Window_Ownership]].
- **Media.** Authenticated Widevine playback, HTML5 fullscreen video ([[HTML5_Fullscreen_Video]]), automatic Picture in Picture for calls and multi-display setups ([[Automatic_Picture_In_Picture]]), and no repeated Allow prompt for the camera and microphone ([[Media_Consent]]).
- **Sidebar and Spaces.** Stronger selected-tab contrast, new Faith and Flags icons ([[Space_Icon_Picker]]), site alert sheets with favicons, and OAuth popups that open on screen.
- **Downloads.** Dragging a downloaded file into other apps keeps its name and preview ([[Download_Library]]).
- **Inspector and stability.** Copy for AI works on large and form-heavy pages ([[Shaar_Inspector_AI_Copy]]), the full-screen launch animation ([[Launch_Experience]]), cleaner profile deletion, and fixes for hidden windows appearing on screen or blocking Quit.
- **Hardening (#3760).** Swift ABI and Objective-C++ bridge safety (once-only replies, teardown, locking), import security (no-follow file reads, bounded SQLite and bookmark parsing), state synchronization, signing entitlements and unique helper bundle identifiers, release script fail-closed behavior, and the Chromium 157 layer (exit-time teardown, private-session isolation, removal of dead patches).
- **Website.** A handbook page and 0.3.0 download links (#3767); see [[Public_Website_Design]].

## Shaar 0.3.1

Scope, from the release notes and the merged pull requests (#3773 to #3787):

- **Page actions.** Right-click selected text for plain text, Markdown or a quote with its source. Right-click an image for Copy Image or Download Image. Command-Shift-C copies the page address without common tracking parameters; Copy for AI moved to Option-Shift-Command-C. See [[Page_Context_Actions]] and [[Keyboard_Commands]].
- **Fullscreen.** Nested fullscreen and quick exits are more reliable, and video expands on its own display when displays share a Space ([[HTML5_Fullscreen_Video]]).
- **Media.** Music controls follow the active player across tabs. Automatic Picture in Picture windows close when you return to the video tab, and windows you opened yourself stay open ([[Automatic_Picture_In_Picture]]).
- **Tabs.** Restored tabs show cached icons before they load ([[Favicon_Cache]]).
- **Inspector.** Language and reduced-motion simulations survive closing Chromium Developer Tools ([[Shaar_Inspector_Page_Tools]]). The Space icon grid shows six columns ([[Space_Icon_Picker]]).
- **Verification.** The 0.3.1 verification stages are deterministic: Command-Shift-C routes, private-window defaults, Inspector picking and DevTools splitter checks were rewritten to avoid timing races (#3777, #3781, #3784). Pinned engine: `shaar.59`.
- **Website.** The public download, installer, update ZIP and release notes point to 0.3.1 from one version constant, with the playback limit next to the download (#3788).

## Known limits in 0.3.1

- **No Google Widevine.** Shaar 0.3.1 does not include the Widevine CDM, so some protected audio and video that played in 0.3.0 can fail. The release script can stage the CDM with the opt-in `--with-widevine-cdm` flag; the 0.3.1 build ships without it. See [[Releasing]].
- **FedCM is off.** Shaar disables FedCM sign-in prompts to prevent a crash, so some sites ask you to sign in another way. Engine 58 disables FedCM at startup and guards detached widgets; the app seeds the setting for older engines.
- **No iCloud Keychain passkeys.** This build cannot use passkeys from iCloud Keychain ([issue #296](https://github.com/arcusis/shaar/issues/296)). Bitwarden's own passkey prompts are a separate feature that works; see [[Bitwarden_Compatibility]].
- **Verification boundaries.** The hidden fixtures use controlled pages. Physical multi-display transitions, a visible system Picture in Picture panel and signed-in streaming or meeting services are not covered.

Related: [[Project_State]], [[Shaar_State]], [[Chromium_157_Release_QA]].
