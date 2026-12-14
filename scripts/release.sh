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
#   bash scripts/release.sh --notes notes.html --notarize --upload  # + draft GitHub Release
#                                   # (run from a clean checkout of the pushed release tag)
#   bash scripts/release.sh --notes notes.html --allow-unsigned-update
#                                   # dry run without the Sparkle EdDSA key
# Versions, feed and release repository: scripts/release-config.sh. Process: Notebook/Releasing.md.
cd "$(dirname "$0")/.."

usage() {
  echo 'Usage: release.sh --notes <notes.html> [--notarize] [--upload] [--allow-unsigned-update] [--allow-no-passkeys] [--with-widevine-cdm]' >&2
  exit 2
}
notes=''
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
[[ -n "$notes" ]] || usage
if $upload && ! $notarize; then
  echo 'error: --upload requires --notarize; GitHub must only receive notarized assets.' >&2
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
[[ -s "$notes" ]] || { echo "error: release notes file is missing or empty: $notes" >&2; exit 1; }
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
source scripts/engine-signing.sh
signing_name="Developer ID Application: Arcusis LTD (F9Z784RA6D)"
team_id="${TEAM_ID:-F9Z784RA6D}"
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

sign() { codesign --force --options runtime --timestamp --sign "$sign_identity" "$@"; }

# Chromium's GPU and renderer helpers need com.apple.security.cs.allow-jit under the hardened
# runtime. Grant each helper exactly what the pinned upstream signature grants it.
needs_jit() {
  case "$(basename "$1")" in
    *"Renderer).app"|*"GPU).app") return 0 ;;
    *) return 1 ;;
  esac
}

loads_cdm() {
  case "$(basename "$1")" in
    "Chromium Helper.app"|"Chromium Helper (Aperitif).app") return 0 ;;
    *) return 1 ;;
  esac
}

sign_like_upstream() {
  local target="$1" upstream="$2"
  local entitlements
  entitlements="$out/entitlements/$(basename "$target").plist"
  codesign -d --entitlements - --xml "$upstream" > "$entitlements"
  # Unsigned engine archives carry no entitlements, but V8 still needs JIT under the
  # hardened runtime: renderer and GPU helpers fall back to the repository JIT grant.
  if [[ ! -s "$entitlements" ]] && needs_jit "$target"; then
    cp ThirdParty/ChromiumEngine/signing/jit.entitlements "$entitlements"
  fi
  # The Widevine CDM keeps Google's signature, so the utility helpers that load it need
  # library validation off, as Chrome's own plugin helper has.
  if $widevine && loads_cdm "$target"; then
    [[ -s "$entitlements" ]] || cp ThirdParty/ChromiumEngine/signing/cdm-host.entitlements "$entitlements"
    /usr/libexec/PlistBuddy -c 'Add :com.apple.security.cs.disable-library-validation bool true' \
      "$entitlements" 2>/dev/null || true
  fi
  # Helpers such as app_mode_loader carry no entitlements upstream; codesign rejects an
  # empty entitlements file, so sign those without one.
  if [[ -s "$entitlements" ]]; then
    sign --entitlements "$entitlements" "$target"
  else
    sign "$target"
  fi
}

echo '==> Signing nested code inside out (Developer ID + hardened runtime)'
upstream_engine=$(bash scripts/fetch-engine.sh)
engine="$app/Contents/Frameworks/Chromium Framework.framework"
sign_engine_item() {
  case "$1" in
    "$engine"/Versions/Current/Helpers/*) sign_like_upstream "$1" "$upstream_engine${1#"$engine"}" ;;
    *) sign "$1" ;;
  esac
}
sign_engine_framework "$engine" sign_engine_item
# Order and flags follow Sparkle's documentation for re-signing its framework.
sparkle="$app/Contents/Frameworks/Sparkle.framework"
sign "$sparkle/Versions/B/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$sparkle/Versions/B/XPCServices/Downloader.xpc"
sign "$sparkle/Versions/B/Autoupdate"
sign "$sparkle/Versions/B/Updater.app"
sign "$sparkle"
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
# An ad hoc or foreign nested signature still passes --deep --strict, yet dyld library
# validation kills it at launch and notarization rejects it. Check every piece of code.
widevine_team_id=EQHXZ8M8AV
echo "==> Asserting team $team_id and hardened runtime on all bundled code"
unsigned=0
while IFS= read -r -d '' item; do
  details=$(codesign -dvv "$item" 2>&1 || true)
  # Google signs the Widevine CDM; it must stay that way for Chromium to load it.
  if $widevine && [[ $item == */Libraries/WidevineCdm/* ]] \
    && grep -Fxq "TeamIdentifier=$widevine_team_id" <<< "$details"; then
    continue
  fi
  if ! grep -Fxq "TeamIdentifier=$team_id" <<< "$details" \
    || ! grep -Eq 'flags=0x[0-9a-f]+\([^)]*runtime' <<< "$details"; then
    echo "  !! ${item#"$app"/} is not signed by $team_id with the hardened runtime" >&2
    unsigned=1
  fi
done < <(
  find "$app" \( -name '*.app' -o -name '*.xpc' -o -name '*.framework' \) -print0
  find "$app" -type f -exec sh -c 'case "$(file -b "$1")" in *Mach-O*) exit 0 ;; esac; exit 1' _ {} \; -print0
)
((unsigned == 0)) || { echo 'error: not all bundled code is release signed.' >&2; exit 1; }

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
