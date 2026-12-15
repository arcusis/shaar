# Engine Mac App Store build flag

The `shaar_mas_build` GN argument (default `false`) builds the Chromium engine without private macOS API and without Chromium's own Seatbelt sandbox, so the engine can run inside the Mac App Store App Sandbox. Developer ID builds leave it off and are unchanged: every guard reads `BUILDFLAG(IS_MAS_BUILD)` from `build/mas_buildflags.h`, which is `0` by default. Tracked in #3828 with #3824 (App Sandbox) and #3825 (private API).

Add `shaar_mas_build = true` to `args.gn` of a separate output directory such as `out/Release_MAS_arm64`. The flag is only valid on macOS.

## Patches

Series `0168` to `0181` in `ThirdParty/ChromiumEngine/patches/`, each listed with its SHA-256 in `ThirdParty/ChromiumEngine/mas-build.json`, not in `source-build.json`, so the pinned engine and its patch receipt stay unchanged. Apply them after the pinned series with `python3 scripts/engine_patches.py --apply <src> --extra-series ThirdParty/ChromiumEngine/mas-build.json`; the receipt then lists both series. `--verify-tree <src> --extra-series ...` verifies such a tree. The payload verifier rejects a symlink chain that climbs above the framework root instead of clamping it there. Parts are adapted from Electron's Mac App Store patches (MIT); see `ThirdParty/ChromiumEngine/notices/README.md`:

- `0168` declares the argument and the `mas_buildflags` header and adds it to the `//base` public deps.
- `0169` remote CoreAnimation layers (`CAContext`, `CALayerHost`). `RemoteLayerAPISupported()` returns false, so the GPU process uses the IOSurface path that upstream already has. Shaar patch 0008 only uses `DisplayCALayerTree`, but the combination has no runtime verification.
- `0170` window server calls: `SLSGetDisplayLink` and the SkyLight link in `ui/display/BUILD.gn` (the display link falls back to `CVDisplayLink`), `CGDisplayUsesForceToGray`, the `CGS` capture exclusion, `CGSSetWindowAlpha`, `Transform` and `Warp` in the constrained window animation.
- `0171` kill ring, font smoothing, `CTFontCopyVariationAxesInternal`, `CTFontDescriptorIsSystemUIFont`, `NSTextInputReplacementRangeAttributeName` and `CFStringGetRangeOfCharacterClusterAtIndex`.
- `0172` remote accessibility (`NSAccessibilityRemoteUIElement` and the token plumbing).
- `0173` private AppKit: `NSToolbar` and `NSThemeFrame` categories, private `NSWindow` selectors, menu and tooltip tracking-rect selectors.
- `0174` process and system calls: `responsibility_*` (including the dlsym in Shaar patch 0068), `abort_report_np`, `_kCFBundleNumericVersionKey`, the Bluetooth power toggle, `_dirhelper`, `csr_get_active_config`.
- `0175` Launch Services and OS integration: `_setAdditionalLSOpenOptions:`, `_CFURL*PropertyListRepresentation` (Dock), `MDItemSetAttribute` (replaced by the `kMDItemWhereFroms` extended attribute), `SecCodeSigner*` for web app shims, the `login.framework` and `ViewBridge.framework` literals.
- `0176` libc++ uses the public `os_sync` wait API instead of `__ulock_wait`.
- `0177` Seatbelt: `sandbox_*` calls become no-ops that report success, `sandbox_extension_*` issue no tokens, and the post-sandbox `CGSSetDenyWindowServerConnections` and Launch Services shutdown are skipped. The App Sandbox replaces the profiles.
- `0178` `os_unfair_lock_lock_with_options` (PartitionAlloc), `AudioDeviceDuck`, and Crashpad's `_CFCopySystemVersionDictionary` (a sysctl replacement).
- `0179` removes the undocumented AMFI query. The App Store startup had trapped in `SetSystemPolicyCrashKeys` after the SIP query returned `ENOTSUP` and the crash-key code read the error from a successful AMFI query. The patch also resolves bundle paths for the background-only verification host and enables stderr logging in the mock-keychain harness.
- `0180` skips Crashpad initialization for the App Store build because the package omits its handler. It also exempts the background-only verification host from the helper process type check in `InitMacCrashReporter`.
- `0181` uses the Shaar application group as the namespace for registering and looking up Chromium's Mach rendezvous service. An unscoped service name failed at `bootstrap_check_in` with `Permission denied (1100)` when Chromium launched its first helper. A sandboxed diagnostic under LLDB successfully registered the group-prefixed name using the App Store entitlements. [Apple's App Groups entitlement](https://developer.apple.com/documentation/BundleResources/Entitlements/com.apple.security.application-groups)

## Build result

`chrome_framework` with `shaar_mas_build = true` (`is_official_build`, `symbol_level = 0`, no thin LTO, arm64) compiled and linked in a separate output directory. The initial framework scan found one import, `proc_get_wakemon_params` in `chrome_crashpad_handler`, which the release script removes. There were no private framework load commands or path literals. The Developer ID build was not rebuilt for comparison.

## App Store archive

`ThirdParty/ChromiumEngine/appstore-pin.json` pins the App Store archive separately. Stage that archive locally and set `SHAAR_APPSTORE_ENGINE_ARCHIVE_PATH` to its absolute path. `fetch-engine.sh` checks its SHA-256, the full pinned series followed by `mas-build.json`, and the extracted framework payload before bundling. The Developer ID and test engine pins still use their original manifests.

Packaging trims locales, rebrands the framework, signs it ad hoc and stores `applied-patches.json` at the archive root. The packaging receipt records the GN args, linked framework, packaged framework and archive digests. The patch replay checks each MAS-touched path against the recorded engine 61 baseline plus the MAS series. The build host's old Git object alternate is unavailable, so a fresh independent replay of the full Chromium checkout was outside that check.

Run sandbox probes using a verification bundle with `LSBackgroundOnly` and `LSUIElement` set. Apply the App Sandbox entitlements and sign the test executable with `com.apple.security.get-task-allow` for LLDB. Launch it with `lldb --batch -o run -k bt -k quit -- <binary> <args>` so traps stop at the debugger and produce a backtrace. The shipping app keeps its distribution entitlements and activation behavior.

The arm64 App Store archive passed the offscreen basic browsing and silent media fixtures in an ad-hoc signed sandbox. The fixtures observed live, non-black renderer captures, playback controls, blocked Picture in Picture and clean quits. Renderer, GPU, network, storage, notifications and audio utility processes ran, and Chromium wrote profile preferences inside the verification app's container.

The App Sandbox puts the App Store installation's application support and caches under its container. Its profile store starts separately from an existing Developer ID installation. Automatic migration of Chromium profile data is pending under #3824.

## App Sandbox entitlements

`Resources/Signing/AppStore.entitlements` grants the sandboxed app network client, user-selected and Downloads read-write, app-scope security-scoped bookmarks for local file tabs (see below), print, location, camera, microphone and Bluetooth (`com.apple.security.device.bluetooth`), plus the application group and `cs.allow-jit`. Without the Bluetooth entitlement the App Sandbox denies Web Bluetooth and the device chooser finds nothing (#3872). The Bluetooth usage string (`NSBluetoothAlwaysUsageDescription`) already ships in English and Hebrew in `Resources/Localizations/InfoPlist.xcstrings` and in the bundle `Info.plist` written by `bundle-app.sh`, which the App Store build shares. `Tests/ReleaseFeedTests/test_appstore_signing.py` pins the exact entitlement set. The Chromium helpers inherit the sandbox only and carry no device entitlements.

## Local file tabs and the sandbox

`Resources/Signing/AppStore.entitlements` carries `com.apple.security.files.user-selected.read-write` and `com.apple.security.files.bookmarks.app-scope`. Open File, Open With and a dropped file grant the app access to that file for the current run only. The bookmark entitlement lets `FileTabAccess` store a security-scoped bookmark in the tab record (see [[File_Tabs]]) and resolve it after relaunch, so a restored file tab can read its document inside the App Sandbox. Without it `bookmarkData(options: .withSecurityScope)` fails and the tab would restore into an access error.

Not verified: the engine's renderer reading a file whose scope the browser process holds. The Developer ID build is not sandboxed and needs neither entitlement. A sandboxed probe with a real App Store archive is still open.

## Not covered by the patches

- The release script removes `chrome_crashpad_handler`, `crashpad_handler`, `app_mode_loader` and `web_app_shortcut_copier` before signing. `chrome_crashpad_handler` imports `proc_get_wakemon_params`.
- Private Objective-C selectors do not appear in the import table. Review by code: `hasKeyAppearance`, `_canMiniaturize`, `_handleFocusToolbarHotKey:` and similar calls are still present where Electron also keeps them.
- Sparkle belongs to #3823, not the engine.

## Scanning a bundle

`python3 scripts/check-private-api.py <bundle>` runs `dyld_info` on every Mach-O file and fails on a PrivateFrameworks load command, a path literal into PrivateFrameworks, an import that no SDK text stub exports, or an import that no public SDK header mentions. Imports of libraries inside the bundle, Swift mangled names and compiler ABI symbols are skipped. `--allowlist` takes extra symbols and `--json` writes the findings. A clean scan is necessary and not sufficient: selectors and runtime string lookups are invisible to it. The tests are in `Tests/PrivateAPIScanTests`.

Related: [[Engine_Source_Build]], [[Engine_Shaar_Layer_Design]].
