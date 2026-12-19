# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# shellcheck shell=bash disable=SC2154
# Sourced by release.sh and prove-shipping-isolation.sh, so the shipped app and the bundle that
# proves its isolation are signed the same way: inside out, hardened runtime, release entitlements.
# Source engine-signing.sh first. Callers set:
#   sign_identity     certificate hash or name; "-" signs ad hoc (proof hosts without Developer ID)
#   entitlements_dir  writable directory for the per-helper entitlements files
#   upstream_engine   the pinned engine framework from fetch-engine.sh
#   widevine          true when the bundle carries Google's Widevine CDM
# (SC2154: these are the caller's variables.)

# Ad hoc signatures cannot carry a secure timestamp; every other identity must.
sign() {
  if [[ $sign_identity == - ]]; then
    codesign --force --options runtime --timestamp=none --sign - "$@"
  else
    codesign --force --options runtime --timestamp --sign "$sign_identity" "$@"
  fi
}

# Ad hoc code has no Team ID, so the hardened runtime's library validation refuses to map the
# bundle's own frameworks into an ad hoc process. Ad hoc proof bundles turn it off in every
# executable's entitlements; a Developer ID release never takes this path.
allow_adhoc_libraries() {
  [[ $sign_identity == - ]] || return 0
  [[ -s "$1" ]] || rm -f "$1"
  /usr/libexec/PlistBuddy -c 'Add :com.apple.security.cs.disable-library-validation bool true' \
    "$1" >/dev/null 2>&1 || true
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
  entitlements="$entitlements_dir/$(basename "$target").plist"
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
  allow_adhoc_libraries "$entitlements"
  # Helpers such as app_mode_loader carry no entitlements upstream; codesign rejects an
  # empty entitlements file, so sign those without one.
  if [[ -s "$entitlements" ]]; then
    sign --entitlements "$entitlements" "$target"
  else
    sign "$target"
  fi
}

read_bundle_identifier() {
  local app="$1" bundle_identifier
  bundle_identifier=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null || true)
  if [[ ! $bundle_identifier =~ ^[A-Za-z0-9.-]+$ ]]; then
    return 1
  fi
  printf '%s\n' "$bundle_identifier"
}

# sign_release_nested_code <app> signs the engine framework, Sparkle, and any bundled CLI binary.
# The caller signs the app.
sign_release_nested_code() {
  local app="$1"
  local engine="$app/Contents/Frameworks/Chromium Framework.framework"
  local sparkle="$app/Contents/Frameworks/Sparkle.framework"
  local cli="$app/Contents/MacOS/shaar"
  # Invoked by sign_engine_framework through its function-name argument.
  # shellcheck disable=SC2329
  sign_engine_item() {
    case "$1" in
      "$engine"/Versions/Current/Helpers/*) sign_like_upstream "$1" "$upstream_engine${1#"$engine"}" ;;
      *) sign "$1" ;;
    esac
  }
  sign_engine_framework "$engine" sign_engine_item
  # Order and flags follow Sparkle's documentation for re-signing its framework.
  sign "$sparkle/Versions/B/XPCServices/Installer.xpc"
  sign --preserve-metadata=entitlements "$sparkle/Versions/B/XPCServices/Downloader.xpc"
  sign "$sparkle/Versions/B/Autoupdate"
  sign "$sparkle/Versions/B/Updater.app"
  sign "$sparkle"
  if [[ -f "$cli" && ! -L "$cli" ]]; then
    local bundle_identifier
    if ! bundle_identifier=$(read_bundle_identifier "$app"); then
      echo "error: unable to read CFBundleIdentifier from $app/Contents/Info.plist." >&2
      return 1
    fi
    # Sign the standalone CLI binary with hardened runtime and zero entitlements: applying app
    # entitlements (such as passkeys) to a bare Mach-O causes AMFI to reject it at launch.
    sign --identifier "${bundle_identifier}.cli" "$cli"
  elif [[ -e "$cli" || -L "$cli" ]]; then
    echo "error: $cli must be a regular file, not a symlink or directory." >&2
    return 1
  fi
}

# assert_release_signed <app> <team-id> fails unless every bundle and Mach-O file carries the
# hardened runtime and the team's signature; "-" requires an ad hoc signature instead.
# An ad hoc or foreign nested signature still passes --deep --strict, yet dyld library
# validation kills it at launch and notarization rejects it. Check every piece of code.
assert_release_signed() {
  local app="$1" team="$2" item details unsigned=0
  local widevine_team_id=EQHXZ8M8AV
  local identity="TeamIdentifier=$team"
  [[ $team == - ]] && identity='Signature=adhoc'
  while IFS= read -r -d '' item; do
    details=$(codesign -dvv "$item" 2>&1 || true)
    # Google signs the Widevine CDM; it must stay that way for Chromium to load it.
    if $widevine && [[ $item == */Libraries/WidevineCdm/* ]] \
      && grep -Fxq "TeamIdentifier=$widevine_team_id" <<< "$details"; then
      continue
    fi
    if ! grep -Fxq "$identity" <<< "$details" \
      || ! grep -Eq 'flags=0x[0-9a-f]+\([^)]*runtime' <<< "$details" \
      || { [[ $team != - ]] && ! grep -Eq '^Timestamp=' <<< "$details"; }; then
      echo "  !! ${item#"$app"/} lacks $identity, the hardened runtime, or a secure timestamp" >&2
      unsigned=1
    fi
  done < <(
    find "$app" \( -name '*.app' -o -name '*.xpc' -o -name '*.framework' \) -print0
    find "$app" -type f -exec sh -c 'case "$(file -b "$1")" in *Mach-O*) exit 0 ;; esac; exit 1' _ {} \; -print0
  )
  local cli="$app/Contents/MacOS/shaar"
  if [[ -e "$cli" || -L "$cli" ]]; then
    if [[ ! -f "$cli" || -L "$cli" ]]; then
      echo "  !! Contents/MacOS/shaar is not a regular file" >&2
      unsigned=1
    else
      local bundle_identifier=''
      if ! bundle_identifier=$(read_bundle_identifier "$app"); then
        echo "  !! unable to read CFBundleIdentifier from Contents/Info.plist" >&2
        unsigned=1
      fi
      if ! codesign --verify --strict "$cli" 2>/dev/null; then
        echo "  !! Contents/MacOS/shaar failed codesign --verify --strict" >&2
        unsigned=1
      fi
      details=$(codesign -dvv "$cli" 2>&1 || true)
      if ! grep -Fxq "$identity" <<< "$details" \
        || ! grep -Eq 'flags=0x[0-9a-f]+\([^)]*runtime' <<< "$details" \
        || { [[ $team != - ]] && ! grep -Eq '^Timestamp=' <<< "$details"; }; then
        echo "  !! Contents/MacOS/shaar lacks $identity, the hardened runtime, or a secure timestamp" >&2
        unsigned=1
      fi
      if [[ -n "$bundle_identifier" ]] \
        && ! grep -Fxq "Identifier=${bundle_identifier}.cli" <<< "$details"; then
        echo "  !! Contents/MacOS/shaar lacks Identifier=${bundle_identifier}.cli" >&2
        unsigned=1
      fi
      local cli_entitlements
      if ! cli_entitlements=$(codesign -d --entitlements - --xml "$cli" 2>/dev/null); then
        echo "  !! failed to inspect entitlements on Contents/MacOS/shaar" >&2
        unsigned=1
      elif [[ -n "$cli_entitlements" ]]; then
        echo "  !! Contents/MacOS/shaar must carry zero entitlements" >&2
        unsigned=1
      fi
    fi
  fi
  ((unsigned == 0))
}
