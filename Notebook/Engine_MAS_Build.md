# Engine Mac App Store build flag

The `shaar_mas_build` GN argument (default `false`) builds the Chromium engine without private macOS API and without Chromium's own Seatbelt sandbox, so the engine can run inside the Mac App Store App Sandbox. Developer ID builds leave it off and are unchanged: every guard reads `BUILDFLAG(IS_MAS_BUILD)` from `build/mas_buildflags.h`, which is `0` by default. Tracked in #3828 with #3824 (App Sandbox) and #3825 (private API).

Add `shaar_mas_build = true` to `args.gn` of a separate output directory such as `out/Release_MAS_arm64`. The flag is only valid on macOS.

## Patches

Series `0168` to `0178` in `ThirdParty/ChromiumEngine/patches/`, each listed with its SHA-256 in `ThirdParty/ChromiumEngine/mas-build.json`, not in `source-build.json`, so the pinned engine and its patch receipt stay unchanged. Apply them after the pinned series with `python3 scripts/engine_patches.py --apply <src> --extra-series ThirdParty/ChromiumEngine/mas-build.json`; the receipt then lists both series. Parts are adapted from Electron's Mac App Store patches (MIT); see `ThirdParty/ChromiumEngine/notices/README.md`:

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

## Build result

`chrome_framework` with `shaar_mas_build = true` (`is_official_build`, `symbol_level = 0`, no thin LTO, arm64) compiled and linked on the engine build host in a separate output directory. `scripts/check-private-api.py` over the framework and its helper apps found one import: `proc_get_wakemon_params` in `chrome_crashpad_handler`, which stays out of the Mac App Store bundle. No private framework load command and no PrivateFrameworks path literal remained. A Developer ID build of the same flag value `false` was not rebuilt or diffed. Nothing was run: the App Sandbox entitlements (#3824), the IOSurface compositing path, tooltips, the display link fallback and the Bluetooth permission path have no runtime verification.

## Not covered by the patches

- Remove `crashpad_handler`, `app_mode_loader` and `web_app_shortcut_copier` from the bundle. `crashpad_handler` imports `proc_get_wakemon_params`.
- Private Objective-C selectors do not appear in the import table. Review by code: `hasKeyAppearance`, `_canMiniaturize`, `_handleFocusToolbarHotKey:` and similar calls are still present where Electron also keeps them.
- Sparkle belongs to #3823, not the engine.

## Scanning a bundle

`python3 scripts/check-private-api.py <bundle>` runs `dyld_info` on every Mach-O file and fails on a PrivateFrameworks load command, a path literal into PrivateFrameworks, an import that no SDK text stub exports, or an import that no public SDK header mentions. Imports of libraries inside the bundle, Swift mangled names and compiler ABI symbols are skipped. `--allowlist` takes extra symbols and `--json` writes the findings. A clean scan is necessary and not sufficient: selectors and runtime string lookups are invisible to it. The tests are in `Tests/PrivateAPIScanTests`.

Related: [[Engine_Source_Build]], [[Engine_Shaar_Layer_Design]].
