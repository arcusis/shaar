# Shipping isolation proof

Two security claims need proof on a bundle shaped like the one users install, not only in the unsigned CI harness ([issue #3793](https://github.com/arcusis/shaar/issues/3793), carried over from #1060):

- A page cannot navigate to `file:`, `chrome:`, `devtools:` or `javascript:` URLs.
- A closed private window leaves no browsing data on disk.

`bash scripts/prove-shipping-isolation.sh` proves both on the probe host, a separate Mac used for hidden engine probes. Run it from a clean checkout of the release commit; it refuses local changes because the receipt names one commit. It also refuses `SHAAR_TEST_SHAAR_ENGINE` and `SHAAR_DISTRIBUTION`, which would switch `bundle-app.sh` to another engine or bundle.

1. Builds `build/Shaar Verification.app` with `bundle-app.sh --configuration release --with-engine --verification` ([[Verification_Harness]]). This is not `Shaar.app`: it is the release Swift configuration built with `-enable-testing` and `SHAAR_PACKAGE_VERIFICATION_BUILD=1`, with the `ShaarVerification` executable, its own bundle identifier (`com.arcusis.browser.verification`), no update feed and `--mock-keychain`. It embeds the pinned engine and the app's resources.
2. Copies it to `build/isolation-proof/` and signs the copy with the release signing functions in `scripts/release-signing.sh`, which `release.sh` also uses: inside out, hardened runtime on every bundle and Mach-O file, each Chromium helper with its pinned upstream entitlements, and the app with `Resources/Signing/Shaar.entitlements`. `assert_release_signed` checks every piece of code, as the release does.
3. Runs `scripts/shipping_isolation.py run`. It first compares the linker UUID (`LC_UUID`) of the embedded `Chromium Framework` binary with the framework `fetch-engine.sh` verified against `pin.json`; re-signing does not change that UUID, and the proof fails on a mismatch. Then it launches two hidden engine fixtures against the signed copy with a disposable `HOME`:
   - `engine_fixture.py --basic-browsing`. `BasicBrowsingProbe` tries location, `window.open` and link navigation from a live page to each of the four schemes and requires the page to stay put, the `javascript:` URL not to run, and no tab to open. `engine_fixture.py` now requires that check (`UNSAFE_NAVIGATION_CHECK`) in every basic-browsing report, including CI's.
   - `engine_fixture.py --private-window`, both phases, with the in-process disk audit of `PrivateWindowProbe`.
4. After every app and helper process has exited, searches for the private windows' markers in UTF-8 and UTF-16: each phase's private storage value and the private page paths (`private-window-<run>-`, `private-product-<run>`). It searches every file in the probe data roots (all engine and app data; only the harness's own reports at the top level are skipped), the disposable `HOME` and the verification bundle's user cache directory, plus every file anywhere in the user temporary directory (`DARWIN_USER_TEMP_DIR`) created or changed since the run started, including new top-level files and files in directories that existed before. Any match fails.
5. Writes `build/isolation-proof/receipt.json`: commit, version and build, engine pin and the measured engine UUIDs, the signature (ad hoc or Team ID, hardened runtime, whether library validation is off, entitlements), each probe's result, the disk audit, and new crash reports of the app, its helpers and its command line tool. `systemFaults` lists the reports of macOS about a mistake after which the program went on; they do not fail the proof. Its `scope` names the signing mode. It deletes the disposable data when the proof passes and keeps it when it fails.

`release.sh --upload` requires `--isolation-receipt <receipt.json>` and runs `shipping_isolation.py check` before it builds: the receipt must name the tag's commit, the pinned engine (and the embedded engine must have matched it), and the release-config version and build; every part must have passed with no new crash report. Library validation may only be off on an ad hoc signature. `check` prints the signing mode it accepted. See [[Releasing]].

## Limits

- The probe host has no Developer ID certificate, so the proof signs ad hoc. An ad hoc signature has no Team ID, and the hardened runtime's library validation refuses to load the bundle's own frameworks into such a process (`mapping process and mapped file (non-platform) have different Team IDs`). For ad hoc signing only, `release-signing.sh` adds `com.apple.security.cs.disable-library-validation` to the app and each helper. A Developer ID release never takes that path. The verification app also contains the command line tool, and the signing functions accept its identifier only with an ad hoc signature, so the proof always signs ad hoc.
- The executable is `ShaarVerification`, not `Shaar`: the shipping executable contains no probe code. Both link the same `ArcusisBrowser` library and engine, built in the release configuration.
- The proof always uses the mock keychain, as every probe on that Mac does (its shell sets `SHAAR_MOCK_KEYCHAIN=1`): an ad hoc app that reads the login keychain shows a permission prompt, and the proof must stay hidden. The keychain only holds the key that encrypts the persistent profile's cookies and passwords; a private window writes neither. The receipt records `mockKeychain`.
- The signed app carries no passkey entitlements or provisioning profile; they need Apple's profile and do not affect navigation or private storage.
- The disk audit covers the user's writable locations that the app and engine use. It does not cover system-wide logs, such as the unified log.

## Production receipt

2026-12-18, probe host, fresh clone of production `6f98d262` (PR #3931, includes #3913 and #3928), Shaar 0.3.3 (build 10), engine `engine-157.0.8103.51-shaar.64`. `bash scripts/prove-shipping-isolation.sh` passed in about 8 minutes, and `shipping_isolation.py check` accepted the receipt for that commit, version and build ("signing: ad hoc signature, hardened runtime, library validation off").

| Part | Result |
| --- | --- |
| Engine | Pass: embedded `Chromium Framework` UUID `4C4C446C-5555-3144-A1A2-4BA4AB70CCA1` matches the shaar.64 framework `fetch-engine.sh` verified against the pin |
| Signature | ad hoc, hardened runtime, `codesign --verify --deep --strict` passes; entitlements camera, microphone, location, plus library validation off for ad hoc |
| Unsafe navigation | Pass: location, `window.open` and link to `file:`, `chrome:`, `devtools:` and `javascript:` were all blocked (basic browsing, 13 checks) |
| Private window | Pass: 1214 initial and 1206 restart checks, both phases with no data left after close and the in-process disk audit passed, run `38CB1D84-3E52-4C36-A8E0-C1F366D47C52` |
| Post-exit disk audit | Pass: 3145 files, four markers, no match, none unreadable |
| New crash reports | None |

The receipt is kept on the probe host as `receipt-6f98d262.json` (SHA-256 `3c984c14f2ac7c27762023175ee6e83f236883068495cc94fb55a4b719cde4ec`), with the two fixture logs beside it. It closes [issue #3793](https://github.com/arcusis/shaar/issues/3793), but `release.sh --upload` only accepts it for a release tagged at `6f98d262` with version 0.3.3 (build 10), which has already shipped. Every release runs the proof again from a clean checkout of its own tag commit (step 4 of [[Releasing]]) and passes that receipt with `--isolation-receipt`.

## Pre-merge trial runs (not release receipts)

These runs came before #3913 and #3928 were on production and do not count as a receipt for any commit.

2026-12-18, probe host, Shaar 0.3.3 (build 10), engine `engine-157.0.8103.51-shaar.63`. Source: production `f334c5d6` with the first version of this change, plus the color-profile fix to `InspectorAICopyProbe.isMaskedPixel` from PR #3913 applied locally. Without that fix the private-window fixture's composed baseline fails on the probe host's 1080p display ("Form control pixels were not masked": the capture stores CSS `#808080` as 117 in the display profile), before the restart phase runs. The fix only touches that probe check.

| Part | Result |
| --- | --- |
| Signature | ad hoc, hardened runtime on every bundle and Mach-O file, `codesign --verify --deep --strict` passes; entitlements camera, microphone, location, plus library validation off for ad hoc |
| Unsafe navigation | Pass: location, `window.open` and link to `file:`, `chrome:`, `devtools:` and `javascript:` were all blocked (basic browsing, 13 checks) |
| Private window | Pass: 1214 initial and 1206 restart checks, including `productPrivateWindowCloseLeavesNoData` and the in-process disk audit, run `77F178E4-0806-4E6F-9670-462D5EDC3D1A` |
| Post-exit disk audit | Pass: 4885 files, four markers, no match, none unreadable |
| New crash reports | None |

The first audit run found a private page path in the verification bundle's `Cache.db-wal` in the user cache directory. It came from the probe itself: `PrivateWindowProbe` asked the fixture server for its request count through `URLSession.shared`, whose disk cache stored the query URL. The probe now uses an ephemeral session, and the rerun above found nothing. The product's private browsing wrote no marker anywhere.

A second trial ran the reviewed script (`a78718bb`) merged with #3913 (`33c4ed30`) in a clean clone on the probe host, as local merge commit `4398b508`, on 2026-12-18. It passed end to end in 8 minutes: the embedded engine UUID matched the shaar.63 framework (`4C4C44E6-5555-3144-A124-F874F0260F43`), unsafe navigation and the private window (run `2EBDC297-B097-44BE-A9E2-D353A0EFCF4F`) passed, the audit searched 3090 files across the probe roots, `HOME`, the user cache and the files changed in the user temporary directory with no match and none unreadable, and there were no new crash reports. `check` accepted the receipt for that commit. It is still not a release receipt.

The private-window fixture cannot pass on the probe host without #3913.

Related: [[Releasing]], [[Verification_Harness]], [[Security_Posture]].
