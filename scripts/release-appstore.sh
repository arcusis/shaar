#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

set -euo pipefail
# Builds the signed, sandboxed Mac App Store installer package of Shaar.
#
# Without flags nothing is sent to Apple: it builds, signs, verifies and packages locally.
#   bash scripts/release-appstore.sh                 # build + sign + package
#   bash scripts/release-appstore.sh --validate      # + validate the package with Apple
#   bash scripts/release-appstore.sh --validate --upload   # + upload it to App Store Connect
#   bash scripts/release-appstore.sh --diagnostic-no-profile --diagnostic-shell-bundle
#                                   # exercise signing and packaging without a profile or engine
# Credentials come from the environment and the keychain; none is read from or written to the
# repository. Process, variables and limits: Notebook/Releasing.md "Mac App Store package".
cd "$(dirname "$0")/.."

usage() {
  echo 'Usage: release-appstore.sh [--validate] [--upload] [--diagnostic-no-profile] [--diagnostic-shell-bundle]' >&2
  exit 2
}
validate=false
upload=false
no_profile=false
shell_bundle=false
while (($#)); do
  case "$1" in
    --validate)
      if $validate; then usage; fi
      validate=true
      ;;
    --upload)
      if $upload; then usage; fi
      upload=true
      ;;
    --diagnostic-no-profile)
      if $no_profile; then usage; fi
      no_profile=true
      ;;
    --diagnostic-shell-bundle)
      if $shell_bundle; then usage; fi
      shell_bundle=true
      ;;
    *) usage ;;
  esac
  shift
done
if $upload && ! $validate; then
  echo 'error: --upload requires --validate; App Store Connect must only receive a validated package.' >&2
  exit 2
fi
if { $no_profile || $shell_bundle; } && { $validate || $upload; }; then
  echo 'error: --diagnostic-* builds cannot be validated or uploaded; they are not shippable.' >&2
  exit 2
fi
# This script builds the App Store variant; any other channel belongs to release.sh.
case ${SHAAR_DISTRIBUTION:-appstore} in
  appstore) ;;
  *)
    echo 'error: release-appstore.sh builds the App Store variant. Unset SHAAR_DISTRIBUTION or set it to appstore.' >&2
    exit 1
    ;;
esac
export SHAAR_DISTRIBUTION=appstore
# Agent hosts export this so ad-hoc bundles skip the login keychain. A release must not.
case ${SHAAR_MOCK_KEYCHAIN:-} in
  ''|0|false|FALSE|no|NO) ;;
  *)
    echo 'error: SHAAR_MOCK_KEYCHAIN is set. Release builds use the login keychain and refuse the mock.' >&2
    exit 1
    ;;
esac

python="${PYTHON:-.venv/bin/python}"
if [[ ! -x "$python" ]]; then
  echo "error: $python not found; run: bash scripts/bootstrap.sh" >&2
  exit 1
fi
source scripts/release-config.sh
source scripts/engine-signing.sh
sign_identity="${SHAAR_APPSTORE_SIGN_IDENTITY:-3rd Party Mac Developer Application: Arcusis LTD (F9Z784RA6D)}"
installer_identity="${SHAAR_APPSTORE_INSTALLER_IDENTITY:-3rd Party Mac Developer Installer: Arcusis LTD (F9Z784RA6D)}"
team_id=F9Z784RA6D
provision_profile="${SHAAR_APPSTORE_PROVISIONING_PROFILE:-Resources/Signing/Shaar-AppStore.provisionprofile}"
# App Store Connect API key (identifiers only; the private key stays in an AuthKey_<id>.p8 file
# outside the repository). Checked before any build starts.
asc_key_id="${SHAAR_ASC_KEY_ID:-}"
asc_issuer_id="${SHAAR_ASC_ISSUER_ID:-}"
asc_keys_dir="${SHAAR_ASC_PRIVATE_KEYS_DIR:-}"
app_category=public.app-category.productivity
# App Store Connect has its own marketing version. Developer ID uses release-config.sh.
appstore_version=1.0
# Binaries the Mac App Store build must not ship.
unsupported_binaries=(crashpad_handler chrome_crashpad_handler app_mode_loader web_app_shortcut_copier)
out=build/appstore
app="$out/Shaar.app"
pkg="$out/Shaar-$appstore_version-$SHAAR_BUILD_VERSION.pkg"

require_asc_credentials() {
  if [[ ! $asc_key_id =~ ^[A-Z0-9]{10}$ ]] \
    || [[ ! $asc_issuer_id =~ ^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$ ]]; then
    echo 'error: --validate needs SHAAR_ASC_KEY_ID and SHAAR_ASC_ISSUER_ID (App Store Connect API key).' >&2
    exit 1
  fi
  # altool reads AuthKey_<id>.p8 from this folder, else from its default search folders.
  if [[ -n $asc_keys_dir ]]; then
    if [[ ! -f "$asc_keys_dir/AuthKey_$asc_key_id.p8" ]]; then
      echo 'error: SHAAR_ASC_PRIVATE_KEYS_DIR does not contain AuthKey_<SHAAR_ASC_KEY_ID>.p8.' >&2
      exit 1
    fi
    export API_PRIVATE_KEYS_DIR="$asc_keys_dir"
  fi
}

require_identity() {
  local identities="$1" identity="$2"
  if [[ "$identities" != *"\"$identity\""* ]]; then
    echo "error: signing identity not found in the keychain: $identity" >&2
    exit 1
  fi
}

if $validate; then
  require_asc_credentials
fi
if [[ -f "$provision_profile" ]]; then
  echo '==> Checking the Mac App Store provisioning profile'
  "$python" scripts/appstore_signing.py check --profile "$provision_profile"
elif $no_profile; then
  echo 'warning: --diagnostic-no-profile: building without a provisioning profile; the result cannot launch or ship.' >&2
else
  echo "error: provisioning profile is missing: $provision_profile (see Notebook/Releasing.md; --diagnostic-no-profile only exercises signing)." >&2
  exit 1
fi

echo "==> Packaging Shaar $appstore_version ($SHAAR_BUILD_VERSION) for the Mac App Store"
identities=$(security find-identity -v) || identities=''
require_identity "$identities" "$sign_identity"
require_identity "$identities" "$installer_identity"
if $upload && { ! git diff --quiet HEAD || [[ -n "$(git ls-files --others --exclude-standard)" ]]; }; then
  echo 'error: --upload needs a clean checkout; the uploaded build must match committed source.' >&2
  exit 1
fi

rm -rf "$out"
mkdir -p "$out/entitlements"
echo '==> Building the App Store bundle'
if $shell_bundle; then
  bash scripts/bundle-app.sh
  mv "build/Shaar Shell App Store.app" "$app"
else
  bash scripts/bundle-app.sh --with-engine
  mv "build/Shaar App Store.app" "$app"
fi
if /usr/bin/grep -q '<key>ShaarUseMockKeychain</key>' "$app/Contents/Info.plist"; then
  echo 'error: release app Info.plist must not contain ShaarUseMockKeychain.' >&2
  exit 1
fi
if /usr/bin/grep -q '<key>SU[A-Za-z]*</key>' "$app/Contents/Info.plist"; then
  echo 'error: the App Store Info.plist must not contain Sparkle keys.' >&2
  exit 1
fi
/usr/libexec/PlistBuddy -c "Add :LSApplicationCategoryType string $app_category" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $appstore_version" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :ITSAppUsesNonExemptEncryption bool false' "$app/Contents/Info.plist"

echo "==> Removing binaries the Mac App Store build must not ship: ${unsupported_binaries[*]}"
for name in "${unsupported_binaries[@]}"; do
  find "$app" -type f -name "$name" -print -delete
done
for name in "${unsupported_binaries[@]}"; do
  if [[ -n "$(find "$app" -name "$name" -print -quit)" ]]; then
    echo "error: $name is still in $app." >&2
    exit 1
  fi
done
# The Mac App Store build must never ship the standalone shaar CLI binary (any case variant)
# or any extra file or symlink in Contents/MacOS beyond the regular ArcusisBrowser binary.
if [[ -n "$(find "$app" -iname shaar -print -quit)" ]]; then
  echo "error: shaar must not be in the Mac App Store bundle: $app." >&2
  exit 1
fi
macos_entries=$(find "$app/Contents/MacOS" -mindepth 1 -maxdepth 1 ! -name ArcusisBrowser -print)
if [[ -n "$macos_entries" || ! -f "$app/Contents/MacOS/ArcusisBrowser" || -L "$app/Contents/MacOS/ArcusisBrowser" ]]; then
  echo "error: Mac App Store Contents/MacOS must contain only the regular ArcusisBrowser binary: $app." >&2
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

# A helper inside the sandboxed app inherits its sandbox and keeps only the JIT grant V8 needs.
# Helpers such as app_mode_loader carry no upstream entitlements; JIT then comes from the
# repository grant for the renderer and GPU helpers, as in release.sh.
sign_sandboxed_helper() {
  local target="$1" upstream="$2" upstream_entitlements entitlements
  upstream_entitlements="$out/entitlements/$(basename "$target").upstream.plist"
  entitlements="$out/entitlements/$(basename "$target").plist"
  codesign -d --entitlements - --xml "$upstream" > "$upstream_entitlements"
  if [[ ! -s "$upstream_entitlements" ]] && needs_jit "$target"; then
    cp ThirdParty/ChromiumEngine/signing/jit.entitlements "$upstream_entitlements"
  fi
  "$python" scripts/appstore_signing.py inherit-entitlements \
    --base Resources/Signing/AppStoreInherit.entitlements \
    --upstream "$upstream_entitlements" --output "$entitlements"
  sign --entitlements "$entitlements" "$target"
}

echo '==> Signing nested code inside out (Mac App Distribution + hardened runtime + App Sandbox)'
engine="$app/Contents/Frameworks/Chromium Framework.framework"
if [[ -d "$engine" ]]; then
  upstream_engine=$(bash scripts/fetch-engine.sh)
  sign_engine_item() {
    case "$1" in
      "$engine"/Versions/Current/Helpers/*) sign_sandboxed_helper "$1" "$upstream_engine${1#"$engine"}" ;;
      *) sign "$1" ;;
    esac
  }
  sign_engine_framework "$engine" sign_engine_item
fi
app_entitlements=Resources/Signing/AppStore.entitlements
if [[ -f "$provision_profile" ]]; then
  app_entitlements="$out/entitlements/Shaar.plist"
  "$python" scripts/appstore_signing.py app-entitlements \
    --base Resources/Signing/AppStore.entitlements \
    --profile "$provision_profile" --output "$app_entitlements"
  cp "$provision_profile" "$app/Contents/embedded.provisionprofile"
  echo '==> Embedded the Mac App Store provisioning profile'
else
  echo '==> Signing without a provisioning profile (--diagnostic-no-profile)'
fi
sign --entitlements "$app_entitlements" "$app"

echo '==> Normalizing installer payload permissions'
# App Store Connect requires the installed bundle to be readable by non-owners.
# Keep executables executable and make directories traversable under a restrictive build umask.
chmod -R u+rwX,go+rX "$app"
unreadable=$(find "$app" -type f ! -perm -004 -print -quit)
if [[ -n $unreadable ]]; then
  echo "error: installer payload file is not world-readable: $unreadable" >&2
  exit 1
fi

echo '==> Verifying code signature'
codesign --verify --deep --strict --verbose=2 "$app"
echo "==> Asserting team $team_id, hardened runtime and App Sandbox on all bundled code"
# Entitlement value of a signed item: prints true, false or nothing.
signed_entitlement() {
  local plist="$out/entitlements/check.plist"
  codesign -d --entitlements - --xml "$1" > "$plist" 2>/dev/null || true
  [[ -s "$plist" ]] && /usr/libexec/PlistBuddy -c "Print :$2" "$plist" 2>/dev/null || true
}
# Apps and the engine's bare helper executables carry entitlements; libraries and frameworks do not.
is_entitled_code() {
  [[ $1 == *.app ]] && return 0
  [[ $1 == */Helpers/* && $1 != *.app/* ]] && file -b "$1" | grep -q 'Mach-O.*executable'
}
unsigned=0
while IFS= read -r -d '' item; do
  details=$(codesign -dvv "$item" 2>&1 || true)
  if ! grep -Fxq "TeamIdentifier=$team_id" <<< "$details" \
    || ! grep -Eq 'flags=0x[0-9a-f]+\([^)]*runtime' <<< "$details"; then
    echo "  !! ${item#"$app"/} is not signed by $team_id with the hardened runtime" >&2
    unsigned=1
  fi
  is_entitled_code "$item" || continue
  if [[ $(signed_entitlement "$item" com.apple.security.app-sandbox) != true ]]; then
    echo "  !! ${item#"$app"/} is not App Sandboxed" >&2
    unsigned=1
  fi
  inherits=$(signed_entitlement "$item" com.apple.security.inherit)
  if [[ $item == "$app" && -n $inherits ]] || [[ $item != "$app" && $inherits != true ]]; then
    echo "  !! ${item#"$app"/} has the wrong com.apple.security.inherit entitlement" >&2
    unsigned=1
  fi
done < <(
  find "$app" \( -name '*.app' -o -name '*.xpc' -o -name '*.framework' \) -print0
  find "$app" -type f -exec sh -c 'case "$(file -b "$1")" in *Mach-O*) exit 0 ;; esac; exit 1' _ {} \; -print0
)
((unsigned == 0)) || { echo 'error: not all bundled code is App Store signed and sandboxed.' >&2; exit 1; }
if [[ $(signed_entitlement "$app" 'com.apple.security.application-groups:0') != "$team_id.$SHAAR_BUNDLE_IDENTIFIER" ]]; then
  echo 'error: missing the App Store application group for Chromium helper IPC.' >&2
  exit 1
fi

echo '==> Checking the signed bundle for private API imports, selectors and methods'
"$python" scripts/check-private-api.py "$app" \
  --allowlist ThirdParty/ChromiumEngine/mas-private-api-allowlist.txt

echo '==> Creating the installer package'
productbuild --component "$app" /Applications --sign "$installer_identity" "$pkg"
pkgutil --check-signature "$pkg" | grep -F 'Developer Installer: Arcusis LTD' >/dev/null

# altool rejects the package here, before App Store Connect would, with the same checks.
if $validate; then
  echo '==> Validating the package with Apple'
  xcrun altool --validate-app "$pkg" --api-key "$asc_key_id" --api-issuer "$asc_issuer_id"
fi
if $upload; then
  echo '==> Uploading the package to App Store Connect'
  xcrun altool --upload-app -f "$pkg" --api-key "$asc_key_id" --api-issuer "$asc_issuer_id"
fi

echo ''
echo "Package:  $pkg"
if $upload; then
  echo 'Uploaded. Finish the submission in App Store Connect.'
elif $validate; then
  echo 'Validated; not uploaded. Pass --upload with --validate to upload it.'
else
  echo 'Local build: not validated or uploaded.'
fi
