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
- Private Objective-C selectors and `dlsym` lookups that the patches leave in place. The scan of Shaar 1.0 (9) with engine mas.4 found 51 selectors and 3 `dlsym` names. Each is reviewed and grouped in `ThirdParty/ChromiumEngine/mas-private-api-allowlist.txt`. Shaar's own Swift code sends none. Of these, 11 call a private method without checking that it exists. The most exercised is `-[CALayer setContentsChanged]`, which `DisplayCALayerTree` calls on IOSurface frames, the path the App Store build uses. The others are `+[CATransaction addCommitHandler:forPhase:]`, `-[NSPasteboard _setExpirationDate:]`, `-[NSWindow liveResizeEdges]`, `revealAmount`, `-[NSApplication speakString:]` and the AuthenticationServices passkey SPI. Another 17 check `respondsToSelector:` first. These include the menu bar lock, `_zoomFill:`, the notification KVC keys and the Bluetooth transmit power. Three override a private method and call `super`, among them `_requestContextWithRequests:error:` for iCloud Keychain passkeys. A further `_hitTestForEvent:` is added to the private `NSNextStepFrame` class with `class_addMethod`. The rest override private methods that AppKit calls, only compare a selector, or are Chromium's own names. `HIS_XPC_GetGlobeKeyAvailability` is a private HIServices function looked up with `dlsym`.
- Method definitions in the same bundle: 15 overrides with a leading underscore on `NSWindow`, `NSView`, `NSApplication`, `NSCursor`, `NSKeyedUnarchiver` and `ASAuthorizationController` subclasses (the overrides above), and 21 methods that Chromium and WebRTC categories add to SDK classes (`cr_` menu helpers, `NSString` string bridges, the `NSWindow` occlusion flag, `shouldBecomeCrZombie`).
- String lookups the scan cannot see: `NSClassFromString(@"NSPopupMenuWindow")`, `NSNextStepFrame`, `CFPrefsManagedSource` and `_CFXPreferences`, plus the notification KVC keys above.
- Sparkle belongs to #3823, not the engine.

## Scanning a bundle

`python3 scripts/check-private-api.py <bundle>` runs `dyld_info` and `llvm-objdump --objc-meta-data` on every Mach-O file. It fails on any of the following:

- a PrivateFrameworks load command or a path literal into PrivateFrameworks
- an import, or a literal `dlsym` name, that no SDK text stub exports or no public SDK header mentions
- a selector reference with a leading underscore that no SDK header declares (`private-selector`)
- any other selector that no SDK header declares and no class, category or protocol in the bundle defines (`undeclared-selector`)
- a method with a leading underscore that no SDK header declares, defined by a bundle class under an SDK class (`private-override`)
- a method that no SDK header declares, added by a bundle category to a class outside the bundle (`sdk-category-method`); it replaces any private method of the same name

Selector references come from `llvm-objdump --macho --arch=all --objc-meta-data` (`otool -ov` reads a path ending in `Name (Alerts)` as an archive member). Class and category methods and superclasses come from `dyld_info -objc`, which also reads relative method lists. The scan stops with exit code 2 when the parsed references do not fill every `__objc_selrefs` slot that `dyld_info -segments` reports, when an allowlist entry has no kind, or when the selected Xcode's `dyld_info` lacks one of the modes it uses. The tests parse trimmed real output from the build 9 bundle in `Tests/PrivateAPIScanTests/fixtures`.

It skips imports of libraries inside the bundle, `dlsym` names that a bundle binary exports, Swift mangled names and compiler ABI symbols. It builds the declared selectors from the method and property declarations in the public SDK headers, skipping `PrivateHeaders` directories and `module.private.modulemap` files. `--json` writes the findings.

`--allowlist` takes one `kind:name` entry per finding: `selector:noop:`, `dlsym:TF_AcquireFlexDelegate`, `import:_symbol`, `override:NSWindow _canMiniaturize` or `category:NSString stdString` (the class is the SDK class). An entry accepts only findings of its kind, so a reviewed selector does not hide a `dlsym` or import of the same name. `release-appstore.sh` passes `ThirdParty/ChromiumEngine/mas-private-api-allowlist.txt`, so a new private name fails the package build.

A clean scan does not prove a bundle is free of private API. The scan cannot see a selector built from a string, a KVC key, a class looked up by name, or an override of a private method without an underscore, such as `setRevealAmount:`. A bundle method still counts as a definition for `undeclared-selector`, so such an override also hides its selector reference. Telling it apart needs the system's private method lists, which `dyld_info` cannot read from the shared cache. The tests are in `Tests/PrivateAPIScanTests`.

Related: [[Engine_Source_Build]], [[Engine_Shaar_Layer_Design]].
