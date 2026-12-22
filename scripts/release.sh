#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

set -euo pipefail
# Builds the Developer ID signed Shaar release: DMG, Sparkle update ZIP and appcast.
#
# Without flags this is a signing-only dry run: nothing is sent to Apple or GitHub.
#   bash scripts/release.sh --notes notes.html                      # build + sign + verify
#   bash scripts/release.sh --notes notes.html --notarize           # + notarize and staple
#   bash scripts/release.sh --notes notes.html --notarize --upload --isolation-receipt receipt.json \
#     --real-window-run 123         # + draft GitHub Release (run from a clean checkout of the
#                                   # pushed release tag; receipt from prove-shipping-isolation.sh,
#                                   # release run of real-window.yml on this commit)
#   bash scripts/release.sh --real-window-run 123 --check-only
#                                   # only show whether that run allows the release of this commit
#   bash scripts/release.sh --notes notes.html --allow-unsigned-update
#                                   # dry run without the Sparkle EdDSA key
# Versions, feed and release repository: scripts/release-config.sh. Process: Notebook/Releasing.md.
cd "$(dirname "$0")/.."

usage_text='Usage: release.sh --notes <notes.html> [--notarize] [--upload --isolation-receipt <receipt.json> --real-window-run <id>] [--allow-unsigned-update] [--allow-no-passkeys] [--with-widevine-cdm]
       release.sh --real-window-run <id> --check-only'
usage() {
  echo "$usage_text" >&2
  exit 2
}
show_help() {
  cat <<HELP
$usage_text

  --notes <file>              release notes, HTML <li> lines
  --notarize                  notarize and staple; without it nothing is sent to Apple
  --upload                    create the draft GitHub release; needs --notarize and a clean checkout of the tag
  --isolation-receipt <file>  receipt from prove-shipping-isolation.sh; --upload requires it
  --real-window-run <id>      release run of the real window tests on this commit; --upload requires it
  --check-only                show whether that run allows the release, then stop: no build, no signing
  --allow-unsigned-update     dry run without the Sparkle EdDSA key
  --allow-no-passkeys         build without a provisioning profile
  --with-widevine-cdm         include the Widevine component
HELP
}
notes=''
isolation_receipt=''
real_window_run=''
check_only=false
argument_count=$#
notarize=false
upload=false
allow_unsigned=false
widevine=false
allow_no_passkeys=false
while (($#)); do
  case "$1" in
    --notes)
      if [[ -n "$notes" ]] || (($# < 2)) || [[ "$2" == --* ]]; then usage; fi
      notes="$2"
      shift 2
      ;;
    --isolation-receipt)
      if [[ -n "$isolation_receipt" ]] || (($# < 2)) || [[ "$2" == --* ]]; then usage; fi
      isolation_receipt="$2"
      shift 2
      ;;
    --real-window-run)
      if [[ -n "$real_window_run" ]] || (($# < 2)) || [[ ! "$2" =~ ^[1-9][0-9]*$ ]]; then usage; fi
      real_window_run="$2"
      shift 2
      ;;
    --check-only)
      if $check_only; then usage; fi
      check_only=true
      shift
      ;;
    --help)
      show_help
      exit 0
      ;;
    --notarize)
      if $notarize; then usage; fi
      notarize=true
      shift
      ;;
    --upload)
      if $upload; then usage; fi
      upload=true
      shift
      ;;
    --with-widevine-cdm)
      if $widevine; then usage; fi
      widevine=true
      shift
      ;;
    --allow-unsigned-update)
      if $allow_unsigned; then usage; fi
      allow_unsigned=true
      shift
      ;;
    --allow-no-passkeys)
      if $allow_no_passkeys; then usage; fi
      allow_no_passkeys=true
      shift
      ;;
    *) usage ;;
  esac
done
if $check_only; then
  if [[ -z "$real_window_run" ]] || ((argument_count != 3)); then usage; fi
else
  [[ -n "$notes" ]] || usage
fi
if $upload && ! $notarize; then
  echo 'error: --upload requires --notarize; GitHub must only receive notarized assets.' >&2
  exit 2
fi
if $upload && [[ -z "$isolation_receipt" ]]; then
  echo 'error: --upload requires --isolation-receipt from scripts/prove-shipping-isolation.sh.' >&2
  exit 2
fi
if $upload && [[ -z "$real_window_run" ]]; then
  echo 'error: --upload requires --real-window-run, a release run of real-window.yml on the release commit.' >&2
  exit 2
fi
if $upload && $allow_unsigned; then
  echo 'error: --upload cannot ship an update without its Sparkle EdDSA signature.' >&2
  exit 2
fi
# The Developer ID release ships Sparkle and its appcast; the App Store variant has neither.
if [[ ${SHAAR_DISTRIBUTION:-developerid} != developerid ]]; then
  echo 'error: release.sh builds the Developer ID release. Unset SHAAR_DISTRIBUTION.' >&2
  exit 1
fi
$check_only || [[ -s "$notes" ]] || { echo "error: release notes file is missing or empty: $notes" >&2; exit 1; }
# Agent hosts export this so ad-hoc bundles skip the login keychain. A release must not.
case ${SHAAR_MOCK_KEYCHAIN:-} in
  ''|0|false|FALSE|no|NO) ;;
  *)
    echo 'error: SHAAR_MOCK_KEYCHAIN is set. Release builds use the login keychain and refuse the mock.' >&2
    exit 1
    ;;
esac

# release_feed.py verifies the update signature with the hash-pinned scripts/release-requirements.txt.
python="${PYTHON:-.venv/bin/python}"
if [[ ! -x "$python" ]]; then
  echo "error: $python not found; create .venv and install scripts/release-requirements.txt." >&2
  exit 1
fi
feed() { "$python" scripts/release_feed.py "$@"; }
# Validate the shared release constants before bash sources them.
release_names=$(feed describe)
source scripts/release-config.sh
real_window_result=build/real-window-release.json
check_real_window_run() {
  echo "==> Checking real-window run $real_window_run"
  "$python" scripts/real_window/release_gate.py check --repository "$SHAAR_RELEASE_REPOSITORY" \
    --commit "$(git rev-parse HEAD)" --run "$real_window_run" --save "$real_window_result"
}
if $check_only; then
  check_real_window_run
  exit 0
fi
source scripts/engine-signing.sh
source scripts/release-signing.sh
signing_name="Developer ID Application: Arcusis LTD (F9Z784RA6D)"
team_id="${TEAM_ID:-F9Z784RA6D}"
published_requirement=Resources/Signing/Published.requirement
notary_profile="${NOTARY_PROFILE:-shaar-notary}"
sparkle_bin=build/swiftpm/default/artifacts/sparkle/Sparkle/bin
out=build/release
app="$out/Shaar.app"
read -r release_tag dmg_name zip_name appcast_name <<< "$release_names"
dmg="$out/$dmg_name"
update_zip="$out/$zip_name"
appcast="$out/$appcast_name"

echo "==> Releasing Shaar $SHAAR_BUNDLE_VERSION ($SHAAR_BUILD_VERSION) as $release_tag"
# Sign with the certificate hash, not the name: during a renewal the keychain holds two valid
# identities with the same name, and codesign refuses an ambiguous name. SIGN_IDENTITY overrides.
if [[ -n ${SIGN_IDENTITY:-} ]]; then
  sign_identity=$SIGN_IDENTITY
elif ! sign_identity=$("$python" scripts/signing_identity.py "$signing_name"); then
  echo "error: signing identity not found in the keychain: $signing_name" >&2
  exit 1
fi
# A Developer ID profile must authorize iCloud Keychain passkeys before the long
# build starts. Building without one requires the explicit --allow-no-passkeys opt-out.
provision_profile="${SHAAR_PROVISIONING_PROFILE:-Resources/Signing/Shaar.provisionprofile}"
if [[ ! -f "$provision_profile" ]]; then
  if ! $allow_no_passkeys; then
    echo "error: provisioning profile is missing: $provision_profile (pass --allow-no-passkeys to build without passkeys)." >&2
    exit 1
  fi
else
  echo '==> Checking the Developer ID provisioning profile for iCloud Keychain passkeys'
  "$python" scripts/passkey_signing.py check --profile "$provision_profile"
fi
# A placeholder key would ship an update that no installed Shaar can verify.
if $notarize || ! $allow_unsigned; then
  feed check-key
fi
if $notarize; then
  if ! xcrun notarytool history --keychain-profile "$notary_profile" >/dev/null 2>&1; then
    echo "error: notarytool profile '$notary_profile' is missing or invalid; see Notebook/Releasing.md." >&2
    exit 1
  fi
fi
if $upload; then
  # The Release workflow validates assets against the tagged source, so build exactly that.
  if ! git diff --quiet HEAD || [[ "$(git rev-parse HEAD)" != "$(git rev-parse -q --verify "refs/tags/$release_tag^{commit}")" ]]; then
    echo "error: --upload needs a clean checkout of tag $release_tag." >&2
    exit 1
  fi
  if gh release view "$release_tag" --repo "$SHAAR_RELEASE_REPOSITORY" >/dev/null 2>&1; then
    echo "error: $SHAAR_RELEASE_REPOSITORY already has release $release_tag." >&2
    exit 1
  fi
fi
# Unsafe navigation blocking and private-window disk isolation must be proven on a bundle built
# from this commit and engine and signed the release way (Notebook/Shipping_Isolation_Proof.md).
if [[ -n "$isolation_receipt" ]]; then
  echo '==> Checking the shipping isolation proof'
  "$python" scripts/shipping_isolation.py check --receipt "$isolation_receipt" \
    --commit "$(git rev-parse HEAD)" --bundle-version "$SHAAR_BUNDLE_VERSION" \
    --build-version "$SHAAR_BUILD_VERSION"
fi
# The shipping app of this commit must have passed the tests in a real window
# (Notebook/Real_Window_Tests.md, "Release gate").
if [[ -n "$real_window_run" ]]; then
  check_real_window_run
fi

rm -rf "$out"
mkdir -p "$out/entitlements"
# Sparkle orders updates by build number. Refuse a build the live feed would never offer.
# Only HTTP 404 counts as a first release; any other failure stops the release.
feed check-newer

echo '==> Building engine bundle with the update feed'
bundle_flags=(--with-engine --with-updates)
$widevine && bundle_flags+=(--with-widevine-cdm)
bash scripts/bundle-app.sh "${bundle_flags[@]}"
# Move rather than copy so no ad hoc build with a live update feed stays behind.
mv build/Shaar.app "$app"
check_bundled_tool "$app" "$SHAAR_BUNDLE_TOOL"
if /usr/bin/grep -q '<key>ShaarUseMockKeychain</key>' "$app/Contents/Info.plist"; then
  echo 'error: release app Info.plist must not contain ShaarUseMockKeychain.' >&2
  exit 1
fi

echo '==> Checking shipped binaries for build-machine paths'
# A path under the builder's home folder reveals their user name to everyone who installs Shaar.
leaks=$(find "$app" -type f \( -perm -u+x -o -name '*.dylib' \) -exec strings -a {} + 2>/dev/null \
  | grep -c "$HOME/" || true)
if ((leaks)); then
  echo "error: $leaks strings under $HOME/ found in $app." >&2
  exit 1
fi

if [[ -n "$real_window_run" ]]; then
  echo '==> Comparing the bundle with the one that was tested'
  "$python" scripts/real_window/release_gate.py compare --result "$real_window_result" --app "$app"
fi

echo '==> Signing nested code inside out (Developer ID + hardened runtime)'
entitlements_dir="$out/entitlements"
upstream_engine=$(bash scripts/fetch-engine.sh)
sign_release_nested_code "$app"
app_entitlements=Resources/Signing/Shaar.entitlements
if [[ -f "$provision_profile" ]]; then
  app_entitlements="$out/entitlements/Shaar.plist"
  "$python" scripts/passkey_signing.py merge \
    --base Resources/Signing/Shaar.entitlements \
    --passkeys Resources/Signing/Passkeys.entitlements \
    --profile "$provision_profile" \
    --output "$app_entitlements"
  cp "$provision_profile" "$app/Contents/embedded.provisionprofile"
  echo '==> Embedding the Developer ID profile for iCloud Keychain passkeys'
else
  echo '==> Signing without iCloud Keychain passkeys; no Developer ID provisioning profile was provided.'
fi
sign --entitlements "$app_entitlements" "$app"

echo '==> Verifying code signature'
codesign --verify --deep --strict --verbose=2 "$app"
echo "==> Asserting team $team_id and hardened runtime on all bundled code"
assert_release_signed "$app" "$team_id" || { echo 'error: not all bundled code is release signed.' >&2; exit 1; }

echo '==> Checking that macOS keeps the permissions of the published release'
assert_replaces_release "$app" "$published_requirement" || {
  echo "error: the app does not meet $published_requirement; an update would lose what people allowed." >&2
  exit 1
}

notarize_and_staple() {
  echo "==> Notarizing $(basename "$1")"
  xcrun notarytool submit "$2" --keychain-profile "$notary_profile" --wait
  xcrun stapler staple "$1"
}
if $notarize; then
  ditto -c -k --keepParent "$app" "$out/notarization.zip"
  notarize_and_staple "$app" "$out/notarization.zip"
fi

echo '==> Creating DMG'
scripts/create-branded-dmg.sh "$app" "$dmg"
codesign --force --timestamp --sign "$sign_identity" "$dmg"
if $notarize; then
  notarize_and_staple "$dmg" "$dmg"
fi

echo '==> Gatekeeper assessment'
gatekeeper_ok=true
spctl -a -vv -t exec "$app" || gatekeeper_ok=false
spctl -a -vv -t open --context context:primary-signature "$dmg" || gatekeeper_ok=false
if ! $gatekeeper_ok; then
  if $notarize; then
    echo 'error: Gatekeeper rejects the notarized release.' >&2
    exit 1
  fi
  echo '    Gatekeeper rejection is expected before notarization.'
fi

echo '==> Creating Sparkle update'
ditto -c -k --sequesterRsrc --keepParent "$app" "$update_zip"
signature=''
if $allow_unsigned; then
  echo '    skipping EdDSA signature (--allow-unsigned-update); this appcast cannot ship'
else
  keychain_key=$("$sparkle_bin/generate_keys" --account "$SHAAR_SPARKLE_KEY_ACCOUNT" -p)
  if [[ "$keychain_key" != "$SHAAR_SPARKLE_PUBLIC_ED_KEY" ]]; then
    echo "error: keychain account '$SHAAR_SPARKLE_KEY_ACCOUNT' does not hold the key in release-config.sh." >&2
    exit 1
  fi
  signature=$("$sparkle_bin/sign_update" --account "$SHAAR_SPARKLE_KEY_ACCOUNT" -p "$update_zip")
fi
feed write --zip "$update_zip" --notes "$notes" --output "$appcast" \
  ${signature:+--signature "$signature"}
if $allow_unsigned; then
  feed validate --appcast "$appcast" --zip "$update_zip" --allow-unsigned
else
  feed validate --appcast "$appcast" --zip "$update_zip"
fi

if $upload; then
  "$python" scripts/real_window/release_gate.py summary --result "$real_window_result"
  echo "==> Creating draft release $release_tag in $SHAAR_RELEASE_REPOSITORY"
  gh release create "$release_tag" "$dmg" "$update_zip" "$appcast" --repo "$SHAAR_RELEASE_REPOSITORY" \
    --verify-tag --draft --title "Shaar $SHAAR_BUNDLE_VERSION" --notes-file "$notes"
fi

echo ''
echo "DMG:      $dmg"
echo "Update:   $update_zip"
echo "Appcast:  $appcast"
if $upload; then
  echo 'Next: publish the draft. The Release workflow validates it and deploys the appcast to Pages.'
else
  echo 'Dry run: nothing was notarized or uploaded.'
fi
