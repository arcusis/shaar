# Releasing

[[Versions]] explains the Shaar version, build number, engine builds and the Mac App Store version.

Shaar updates itself with Sparkle 2 (pinned in `Package.swift`). The update feed is an appcast served by GitHub Pages for `arcusis/shaar`, and the downloads are GitHub Release assets of the same repository. Sparkle reads both without credentials. Each release has three assets: `Shaar_<version>_aarch64.dmg`, the Sparkle update `Shaar-<version>-macos.zip`, and `appcast.xml`. The Release workflow publishes the feed through a Pages Actions deployment, so it needs no branch or directory in the repository.

Versions, bundle id, feed URL, release repository and the Sparkle public key are constants in `scripts/release-config.sh`. `bundle-app.sh`, `release.sh`, `release_feed.py` and the Release workflow all read that file. `release_feed.py` validates it before any script sources it. Every value may use only letters, digits and `. _ : / + = -`.

## Development and release bundles

The executable links Sparkle, so every bundle embeds `Sparkle.framework` and Sparkle's license in `Contents/Resources/Sparkle/LICENSE`. Sparkle itself is MIT licensed. Its license file also covers bundled code under other terms: bsdiff 4.3 (BSD 2-clause), sais-lite (MIT) and orlp/ed25519 (zlib).

Only `bundle-app.sh --with-engine --with-updates` in the release configuration writes `SUFeedURL`, `SUPublicEDKey`, `SUEnableAutomaticChecks` and `SUEnableInstallerLauncherService`. `release.sh` is its only caller. The app starts Sparkle only when the bundle names an HTTPS feed and a real 32-byte Ed25519 public key (`UpdateFeed.isConfigured`). Development bundles, the shell preview, probes and tests never check for updates, and their "Check for Updates…" item in the Shaar menu stays disabled.

## Mac App Store variant

The Mac App Store forbids self-updating apps, so `SHAAR_DISTRIBUTION=appstore` builds a variant with no Sparkle at all. Unset or `developerid` is the Developer ID build above; any other value is rejected. `Package.swift` and `bundle-app.sh` read the same variable:

- `Package.swift` drops the Sparkle package and product and defines `SHAAR_APPSTORE`. That compiles out `AppUpdater`, and `DistributionChannel.current` (`BrowserCore`) reports `.appStore`, so the Shaar menu has no "Check for Updates…" item. There is no other update setting.
- `bundle-app.sh` embeds no `Sparkle.framework`, XPC services or Sparkle license, writes no `SU*` Info.plist keys and fails if the executable still links Sparkle. It rejects `--with-updates`. It builds in `build/swiftpm/appstore` and writes `build/Shaar App Store.app` (or `Shaar Shell App Store.app` without `--with-engine`), and passes `--disable-automatic-resolution` so SwiftPM does not delete `Package.resolved`, which the Developer ID build still needs. Run plain `swift build` with the variable the same way: `SHAAR_DISTRIBUTION=appstore swift build --scratch-path build/swiftpm/appstore --disable-automatic-resolution`.
- `release.sh` refuses the variable: the Developer ID release ships Sparkle and the appcast.

`bundle-app.sh` output is ad-hoc signed. `scripts/release-appstore.sh` turns it into the signed package ("Mac App Store package" below).

## Mac App Store package

`bash scripts/release-appstore.sh` builds the signed installer package for App Store Connect. It sets `SHAAR_DISTRIBUTION=appstore` itself and refuses any other value. It is the App Store counterpart of `release.sh`: same inside-out signing, hardened runtime and per-bundle verification, with App Sandbox entitlements.

The App Store release declares `ITSAppUsesNonExemptEncryption` as Boolean `false` before signing. See [[Export_Compliance]] for the declaration and encryption inventory.

Requirements, none of them in the repository:

- The archive matching `ThirdParty/ChromiumEngine/appstore-pin.json`, supplied as `SHAAR_APPSTORE_ENGINE_ARCHIVE_PATH`. See [[Engine_MAS_Build]] for the archive and checks.
- Login keychain identities `3rd Party Mac Developer Application: Arcusis LTD (F9Z784RA6D)` (Mac App Distribution) and `3rd Party Mac Developer Installer: Arcusis LTD (F9Z784RA6D)`. Override with `SHAAR_APPSTORE_SIGN_IDENTITY` and `SHAAR_APPSTORE_INSTALLER_IDENTITY`.
- A Mac App Store distribution provisioning profile for `com.arcusis.browser`, at the gitignored `Resources/Signing/Shaar-AppStore.provisionprofile` or the path in `SHAAR_APPSTORE_PROVISIONING_PROFILE`. `scripts/appstore_signing.py check` requires team `F9Z784RA6D`, application identifier `F9Z784RA6D.com.arcusis.browser` (no wildcard), a macOS profile that is neither Developer ID (`ProvisionsAllDevices`) nor development or ad hoc (`ProvisionedDevices`), no debugger entitlement and a future expiry. A profile that fails stops the script before any build.
- For `--validate` and `--upload`, an App Store Connect API key: `SHAAR_ASC_KEY_ID` (10 characters) and `SHAAR_ASC_ISSUER_ID` (UUID), with `AuthKey_<id>.p8` in `SHAAR_ASC_PRIVATE_KEYS_DIR` or one of `altool`'s default key folders (`~/.appstoreconnect/private_keys`). The script never prints these and the repository ignores `.p8`, `.p12` and `.provisionprofile` files (`scripts/sensitive_files.py` blocks them in commits).

What it does, in order:

1. Builds `bundle-app.sh --with-engine` with `SHAAR_DISTRIBUTION=appstore` and moves the bundle to `build/appstore/Shaar.app`. It adds `LSApplicationCategoryType` and fails on `ShaarUseMockKeychain`, any `SU*` Sparkle key or a build-machine path in a shipped binary.
2. Deletes `chrome_crashpad_handler`, `crashpad_handler`, `app_mode_loader` and `web_app_shortcut_copier` anywhere in the bundle, and fails if one remains. Only this flow drops them.
3. Signs nested code inside out with the Mac App Distribution identity, hardened runtime and a secure timestamp. Every Chromium helper app or executable gets `Resources/Signing/AppStoreInherit.entitlements` (`com.apple.security.app-sandbox` and `com.apple.security.inherit`). `sign_sandboxed_helper` mirrors `sign_like_upstream` in `release.sh`: it reads the pinned upstream signature (`fetch-engine.sh`) and keeps only `com.apple.security.cs.allow-jit`, falling back to the repository grant for the renderer and GPU helpers. Other upstream grants are dropped and listed in the output. Libraries and the framework are signed without entitlements.
4. Signs the app with `Resources/Signing/AppStore.entitlements` (App Sandbox, team-prefixed application group for Chromium helper IPC, `cs.allow-jit`, network client, user-selected and Downloads read-write, app-scope security-scoped bookmarks for local file tabs, Bluetooth, camera, microphone, location, print) plus `com.apple.application-identifier` and `com.apple.developer.team-identifier`, which `appstore_signing.py app-entitlements` copies from the checked profile. The profile is embedded as `Contents/embedded.provisionprofile` before signing.
5. Normalizes permissions on the signed app so installed files are readable and directories are traversable by other users, including when the build runs under `umask 077`. It preserves executability and fails if a regular file lacks other-user read permission. Then it verifies the signature and asserts team `F9Z784RA6D`, hardened runtime, and the App Sandbox on the app and every helper (`com.apple.security.inherit` on helpers only). This avoids App Store Connect error `ITMS-90255` for installer payloads that only root can read.
6. Scans the signed bundle with `check-private-api.py` and the reviewed `ThirdParty/ChromiumEngine/mas-private-api-allowlist.txt` (see [[Engine_MAS_Build]]), then runs `productbuild --component build/appstore/Shaar.app /Applications --sign <installer identity>` into `build/appstore/Shaar-<version>-<build>.pkg` and checks its signature with `pkgutil`.

Nothing goes to Apple by default. `--validate` runs `xcrun altool --validate-app` on the package. `--upload` (which requires `--validate` in the same run and a clean checkout) then runs `xcrun altool --upload-app`. `release-appstore.sh` sets the marketing version to `1.0` for the App Store Connect record. The package uses `SHAAR_BUILD_VERSION` from `release-config.sh`, which must exceed every previous upload for this marketing version.

`--diagnostic-no-profile` signs without a profile and `--diagnostic-shell-bundle` packages the shell bundle without the engine. Both only exercise signing and `productbuild`: the result cannot launch (the application identifier is not authorized) or ship, and neither may be combined with `--validate` or `--upload`. Without `--diagnostic-no-profile`, a missing profile is an error.

Limits: the engine must be App Sandbox safe before a package with the engine passes validation or runs; that work is tracked separately from this script. Release and validate in an App Store Connect record that already exists for `com.arcusis.browser`.

## One-time setup

1. In repository settings, set Pages → Source to **GitHub Actions**. In Environments → `github-pages`, add the deployment tag rule `v*`, because the workflow deploys from the release tag ref.
2. Create `.venv` with the hash-pinned checker dependencies: `bash scripts/bootstrap.sh` (see [[First_Run_Setup]]).
3. Build once so SwiftPM fetches Sparkle's tools. Then run `build/swiftpm/default/artifacts/sparkle/Sparkle/bin/generate_keys --account <SHAAR_SPARKLE_KEY_ACCOUNT>` and put the printed public key in `SHAAR_SPARKLE_PUBLIC_ED_KEY`. The private key stays in the login keychain. Keep a private backup of it (`generate_keys -x`): without it, installed copies can never accept another update.
4. Store notarization credentials as a `notarytool` keychain profile, and pass its name as `NOTARY_PROFILE` when the default in `release.sh` does not match.
5. The release host needs the `Developer ID Application: Arcusis LTD (F9Z784RA6D)` certificate. `release.sh` signs with the SHA-1 hash that `scripts/signing_identity.py` picks: the valid identity with that name whose certificate expires last. Renew the certificate before it expires and keep the old one until then; never revoke a Developer ID certificate that signed a shipped release, because Gatekeeper then rejects those copies. `SIGN_IDENTITY` overrides the choice.

## Release history and contract

`scripts/release-config.sh` holds the app contract: **0.3.6 (build 13)**. Published releases:

| Release | Build | Published | Engine |
| --- | --- | --- | --- |
| v0.2.0 | 2 | 2026-11-17 | `engine-157.0.8103.51-shaar.48` |
| v0.2.1 | 3 | 2026-11-22 | `engine-157.0.8103.51-shaar.50` |
| v0.3.0 | 4 | 2026-12-09 | `engine-157.0.8103.51-shaar.56` |
| v0.3.1 | 8 | 2026-12-13 | `engine-157.0.8103.51-shaar.59` |
| v0.3.2 | 9 | 2026-12-13 | `engine-157.0.8103.51-shaar.61` |
| v0.3.3 | 10 | 2026-12-17 | `engine-157.0.8103.51-shaar.63` |
| v0.3.4 | 11 | 2026-12-18 | `engine-157.0.8103.51-shaar.67` |
| v0.3.5 | 12 | 2026-12-24 | `engine-157.0.8103.51-shaar.72` |
| v0.3.6 | 13 | 2026-12-25 | `engine-157.0.8103.51-shaar.73` |

The engine tag in `ThirdParty/ChromiumEngine/pin.json` is separate from the app version. See [[Shaar_0.3_Releases]] for the 0.3 scope and limits. `website/src/content.ts` holds one version constant for the public download links and changes only after the release is public. `scripts/sparkle-fixture.json` stays on its pinned v0.1.0 update fixture. The bundle's Info.plist and appcast derive their values from `scripts/release-config.sh` rather than pinning another version.

## Cutting a release

1. **Freeze source.** Fetch `origin/production` and record the 40-character commit and the engine pin. Inspect open blockers and the last release with `gh release view <tag>`. Do not release while source still changes.
2. **Bump the version.** Raise `SHAAR_BUNDLE_VERSION` (Major.Minor.Patch, which also sets the tag `v<version>`) and `SHAAR_BUILD_VERSION` in a separate pull request. Sparkle orders updates by the build number. Confirm `scripts/release_feed.py describe` yields the expected tag and asset names and `check-newer` finds a lower live build. Do not use the engine tag as an app version.
3. **Production CI.** Wait for Source checks and Swift security on that exact production commit. The full native Source checks run once per merge, in the merge queue; the gate accepts that merge-queue run when its head commit is the tag commit (see [[CI_Pipeline]]). Run Swift security on the production commit if it did not run on push (`gh workflow run swift-security.yml --ref production`). Then run `.venv/bin/python scripts/check-release-ci.py --repository arcusis/shaar --revision <40-char-sha>`. Release CI enforces a successful merge-queue Source checks run for that exact commit (or a production push run that ran the full native pipeline), a successful Swift security run on the production commit, and blocks any open code-scanning alert at any severity. A pull-request run, a reduced production push run alone or an older production run does not satisfy this gate.
4. **Shipping QA.** Build the exact shipping bundle with the pinned engine and complete [[Chromium_157_Release_QA]]. Inspect new `Shaar*.crash` and `.ips` reports before and after. Record the commit, engine pin, evidence and failures. A fixture result does not prove the signed bundle. On the probe host, from a clean checkout of the release commit, run `bash scripts/prove-shipping-isolation.sh` and keep its receipt ([[Shipping_Isolation_Proof]]). Run all real window tests for the release commit once its Source checks run on `production` is green: `gh workflow run real-window.yml --ref production -f release=true -f candidate_run=<Source checks run id>`. Then `bash scripts/release.sh --real-window-run <run id> --check-only` shows whether that run allows the release, and which known failures stay in it ([[Real_Window_Tests]], "Release gate").
5. **Notes and credential preflight.** Write the release notes as `<li>` lines in an HTML file (see "Release notes"). On the release host, check the Developer ID identity, the `notarytool` profile and the Sparkle key without printing key material. Confirm `.venv` has the hash-pinned `scripts/release-requirements.txt`, SwiftPM's Sparkle tools exist, `gh` can access `arcusis/shaar`, Pages uses GitHub Actions and the `github-pages` environment permits `v*` tags.
6. **Dry run:** `bash scripts/release.sh --notes notes.html`. Add `--allow-unsigned-update` when the EdDSA key is not on the host; that flag is diagnostic only and cannot ship. It builds, signs, verifies, and makes the DMG, ZIP and appcast locally without notarizing or uploading. Check hashes, bundle version, signatures, Gatekeeper's expected pre-notary result, and that no shipped binary contains a build-machine path. `scripts/builder-paths.sh` checks the last point in every file of the app. The debug symbols of the linker name the folder of each object file, so `bundle-app.sh` strips them.
7. **Tag.** Tag `v<version>` at the verified production commit and push the tag.
8. **Notarize and upload**, from a clean checkout of the tag: `bash scripts/release.sh --notes notes.html --notarize --upload --isolation-receipt <receipt.json> --real-window-run <run id>`. It checks the tag, the live feed, the isolation receipt from step 4 (same commit, engine pin and embedded engine, version and build, every part passed) and the real window run from step 4, builds again, compares the engine and the toolchain with the tested bundle, notarizes and staples the app and the DMG, and creates a **draft** release on the existing tag with all three assets. Set `NOTARY_PROFILE` when the keychain profile name differs from the default, and `SHAAR_BUNDLE_SWIFT_JOBS=<n>` to limit the nested Swift build on small hosts. `release.sh` removes `build/release` before building, so keep authored notes and QA records elsewhere.
9. **Engine archive check.** The engine archive embeds its patch receipt. Fetch and bundle verification reject a missing or incomplete patch series (see [[Engine_Source_Build]]). Confirm the archive in the signed app is the pinned one before publishing. Then test the three files of the draft in a real window ("The signed files before they are published" in [[Real_Window_Tests]]). Run that test a second time with `-f update_from=v<release before the last>`, for people who skipped a release.
10. **Publish the draft.** That runs the Release workflow:
    1. It requires a tag ref in `v<Major.Minor.Patch>` form, a published release that is not a prerelease, and all three exact assets.
    2. It downloads `appcast.xml` and the ZIP without credentials, exactly as Sparkle clients do, and checks them against the tagged `release-config.sh`. The checks cover the title, versions, minimum system, enclosure URL and length, the ZIP's bundle id, versions, feed and key, and the Ed25519 signature over the ZIP bytes, verified with `SUPublicEDKey`.
    3. It requires a build number above the live feed's. Only an HTTP 404 (no feed yet) passes without one, so re-running an older tag cannot roll the feed back.
    4. It checks that Pages serves the configured feed URL, then deploys that `appcast.xml`.

    The feed therefore changes only after its download is public. Never write the Pages appcast by hand.
11. **Public site.** Update `website/src/content.ts` to the published release, verify the changelog and download links, and deploy through the normal website workflow. Confirm the public feed and a Sparkle update from the previous release (`public_update` in [[Real_Window_Tests]]). Then make the new release the baseline of the window tests ("The baseline after a release" there). Remove engine pre-releases only after no branch, pin or release candidate references them.

To re-validate or re-deploy by hand, dispatch the workflow on the tag ref: `gh workflow run release.yml --ref v<version>`. A run on a branch fails.

Only `--notarize` contacts Apple, and only `--upload` writes to GitHub. `--upload` requires `--notarize`, a signed update, an isolation receipt and a real window run.

## Release notes

English `<li>` lines are the input to `release.sh --notes`; the same text goes on the GitHub release and in Sparkle. Derive every claim from pull requests merged since the previous release, not from `git log` alone. Keep a provenance list of the pull requests behind each claim outside the notes.

- Leave out probe-only, CI, security and documentation changes, which add no user-facing claim.
- Leave out any feature that lacks feature-specific proof on the final signed bundle (for example screen sharing or print when only a fixture passed).
- State known limits at the top of the notes. The 0.3.1 notes open with the missing Widevine playback and note that iCloud Keychain passkeys are unsupported (see [[Shaar_0.3_Releases]]).
- Keep the Hebrew copy in step with the English lines for the user-facing announcement. [[Chromium_157_Release_Notes]] holds the first 0.2.0 draft.

## Release host prerequisites

| Need | Why |
| --- | --- |
| Developer ID Application certificate for team `F9Z784RA6D` in the release host's keychain | Release signing and hardened-runtime timestamp. Never place the certificate or private key in Git. |
| `notarytool` keychain profile (`shaar-notary`, or `NOTARY_PROFILE`) | `--notarize` contacts Apple and staples the app and DMG. `shaar-notary` is unreadable while the screen is locked ("No Keychain password item found"). `NOTARY_PROFILE=shaar-notary-api` is stored in the login keychain from the App Store Connect team API key and works when the screen is locked. |
| Sparkle EdDSA private key in the login keychain, matching `SHAAR_SPARKLE_PUBLIC_ED_KEY` | Installed copies accept only updates signed by this key. Retrieve the backup if the key is missing. Never generate a replacement key for a release. |
| GitHub release permissions and Pages configuration for `arcusis/shaar` | `gh` creates and uploads a draft and later publishes it. Actions' built-in `GITHUB_TOKEN` validates assets and Pages deploys under the `github-pages` tag rule `v*`. The workflow needs no custom signing secret. |

Keep credentials out of pull requests, release notes, shell history and logs. Run app and QA windows hidden or offscreen on the release host.

## Optional bundle contents

`release.sh --with-widevine-cdm` passes `--with-widevine-cdm` to `bundle-app.sh`, which runs `scripts/stage-widevine-cdm.py`. That script installs Google's signed mac-arm64 Widevine component at package time. The component is never stored in the source tree, and its library keeps Google's code signature (team `EQHXZ8M8AV`), which `release.sh` accepts for the CDM path only. Shaar 0.3.1 (build 8) was published without the CDM, so some protected playback that worked in 0.3.0 can fail.

## Signing

`release.sh` stops before building when `SHAAR_MOCK_KEYCHAIN` is set, and stops again if the built `Info.plist` contains `ShaarUseMockKeychain`. The Developer ID app uses the login keychain. See [[Build_And_Run]].

`release.sh` builds with `bundle-app.sh --with-engine --with-updates` and moves the bundle to `build/release/Shaar.app`, so no ad hoc bundle with a live feed stays behind. It fails if a shipped binary contains a path under the builder's home folder. It then re-signs inside out with Developer ID, the hardened runtime and a secure timestamp. The signing functions live in `scripts/release-signing.sh`, which `prove-shipping-isolation.sh` shares:

- Chromium libraries, helpers, then the framework, in the same order as development bundles (`scripts/engine-signing.sh`). Each helper gets exactly the entitlements of the pinned upstream signature. The GPU and Renderer helpers carry `com.apple.security.cs.allow-jit`. No helper carries `allow-unsigned-executable-memory`. A helper may not carry an entitlement that needs a provisioning profile, because only the app has one.
- Sparkle in the order of its documentation: Installer.xpc, Downloader.xpc (keeps its entitlements), Autoupdate, Updater.app, then the framework.
- The app gets `Resources/Signing/Shaar.entitlements`: camera, microphone and location. The hardened runtime blocks these for website requests without the entitlements. Bluetooth has no hardened runtime entitlement; its Info.plist usage string is enough. The App Store sandbox is different and needs `com.apple.security.device.bluetooth` (see [[Engine_MAS_Build]]).
- Chromium helper bundles are built as `Shaar Helper*.app` (leaving `Chromium Framework.framework` unchanged for the loader) so macOS LaunchServices and TCC prompts name Shaar rather than Chromium. After the general Chromium helper rebrand, `bundle-app.sh` gives exactly the two Alerts notification-service helpers the product display/bundle name `Shaar` (in both `Info.plist` and every `*.lproj/InfoPlist.strings`) and `app.icns`. `verify_engine_bundle.py` accepts a consistent `Shaar Helper*.app` set (or legacy `Chromium Helper*.app` set for older pinned archives) matching the runtime helper path compiled into `Chromium Framework`, accepts the `Shaar` / `app.icns` override only for `Shaar Helper (Alerts).app` and `Shaar Helper (Aperitif Alerts).app` (or `Chromium Helper (Alerts).app` and `Chromium Helper (Aperitif Alerts).app`) with identifiers `com.arcusis.shaar.helper.alerts` and `com.arcusis.shaar.helper.aperitif.alerts`, checking both `Info.plist` and `*.lproj/InfoPlist.strings`; GPU, Renderer, Aperitif GPU, and Aperitif Renderer helpers still require their individual `Shaar Helper (…)` display names and `Shaar.icns`. The verifier also checks the alert icon bytes against `Resources/Branding/Shaar.icns`.
- `rebrand-engine-framework.py` gives the plain Aperitif helper (`Chromium Helper (Aperitif).app` or `Shaar Helper (Aperitif).app`) the display/bundle name `Shaar Helper` in `Info.plist` and every `*.lproj/InfoPlist.strings` while leaving `CFBundleIdentifier` and `CFBundleExecutable` unchanged, writes matching English and Hebrew `NSLocalNetworkUsageDescription` strings into its `en.lproj/InfoPlist.strings` and `he.lproj/InfoPlist.strings`, and (together with `engine_payload.py`) rewords any existing `NSLocalNetworkUsageDescription` across Chromium helper plists so it names Shaar instead of Chromium without removing the key (keeping out-of-process network/printer access intact); `verify_engine_bundle.py` enforces these identities for both `Chromium Helper*.app` and `Shaar Helper*.app` sets and rejects any helper carrying unbranded copy, while `bundle-app.sh` / `Resources/Localizations/InfoPlist.xcstrings` declare localized Shaar copy on the main app bundle (#3997).
- `rebrand-engine-framework.py` also puts Shaar into the engine texts of `ENGINE_TEXTS` (English and Hebrew `locale.pak`), which the windows for passkeys show. If a new engine no longer has one of these texts, the build stops: look for the new wording and change the table. `verify_engine_bundle.py` makes the same change to the pinned archive and compares the result. The step can run twice: when an engine is packed and when it goes into an app. A text that names Shaar already stays as it is.
- `release.sh` requires a Developer ID provisioning profile (`Resources/Signing/Shaar.provisionprofile` or `SHAAR_PROVISIONING_PROFILE`) and stops before building when it is missing, unless `--allow-no-passkeys` is given. With a profile, the script checks it (`scripts/passkey_signing.py check`), merges `Resources/Signing/Passkeys.entitlements`, and embeds the profile at `Contents/embedded.provisionprofile`. The merged signature adds the Web Browser Public Key Credential entitlement, application identifier `F9Z784RA6D.com.arcusis.browser`, team identifier `F9Z784RA6D`, and keychain access group `F9Z784RA6D.com.arcusis.shaar.engine.webauthn`. That group matches an engine built with `MAC_TEAM_ID=F9Z784RA6D` (patch 0007). Patch 0063 points iCloud Keychain discovery at Shaar's hosting window. The profile is not committed. With `--allow-no-passkeys` and no profile, the script signs the camera, microphone and location entitlements and says iCloud Keychain passkeys are absent from the signature. Shaar 0.3.1 cannot use passkeys from iCloud Keychain ([issue #296](https://github.com/arcusis/shaar/issues/296)). Bitwarden's own passkey prompts are a separate extension feature and work without it; see [[Bitwarden_Compatibility]]. Development bundles stay ad hoc and do not receive the passkey entitlements.

Next, `codesign --verify --deep --strict` runs. A check that every bundle and Mach-O file carries team `F9Z784RA6D` with the runtime flag follows, because an ad hoc nested signature still passes `--deep --strict`. Then `assert_replaces_release` checks the app against `Resources/Signing/Published.requirement`, the designated requirement of the published release. macOS binds the screen, camera, microphone and keychain decisions of a person to it, so an update that does not meet it loses them; the release stops there, also in a dry run. Every real window run of a published release checks that the file still says what that release has. The script then builds the DMG and the ditto ZIP. The branded DMG helper rejects a symlinked output path before invoking disk-image tools. It confirms the keychain key matches `SHAAR_SPARKLE_PUBLIC_ED_KEY` and signs the ZIP with `sign_update`. Last, it writes the single-item appcast and runs the workflow's appcast, ZIP and signature checks on it.

Related: [[Build_And_Run]], [[Product_Identity]], [[CI_Run_Time]], [[Chromium_157_Release_QA]], [[Shaar_0.3_Releases]].
