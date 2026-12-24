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
    "Shaar Helper.app"|"Shaar Helper (Aperitif).app"|"Chromium Helper.app"|"Chromium Helper (Aperitif).app") return 0 ;;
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

# read_bundle_identifier <app> <signer> prints the identifier of the app, but only one that a release may have.
# The verification app never ships, so its identifier counts only for an ad hoc signature ("-").
read_bundle_identifier() {
  local plist="$1/Contents/Info.plist" signer="$2" identifier
  [[ -f "$plist" && ! -L "$plist" ]] || return 1
  identifier=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist" 2>/dev/null) || return 1
  case "$identifier" in
    com.arcusis.browser|com.arcusis.browser.engine-preview) ;;
    com.arcusis.browser.verification) [[ $signer == - ]] || return 1 ;;
    *) return 1 ;;
  esac
  printf '%s\n' "$identifier"
}

# check_bundled_tool <app> <expected> fails unless the tool is there exactly when it is expected.
check_bundled_tool() {
  local tool="$1/Contents/MacOS/shaar"
  if [[ $2 == true && ( ! -f "$tool" || -L "$tool" ) ]]; then
    echo "error: the app must contain the tool as a regular file: $tool" >&2
    return 1
  fi
  if [[ $2 != true && ( -e "$tool" || -L "$tool" ) ]]; then
    echo "error: the app must not contain the tool yet: $tool" >&2
    return 1
  fi
}

developer_id_requirement() {
  local expected_team="$1"
  printf '=anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = "%s"' "$expected_team"
}

verify_codesign_details() {
  local details="$1" team="$2" expected_identifier="$3" require_macho="$4"
  local id_count team_count cd_count format_count ts_count
  id_count=$(grep -Ec '^Identifier=' <<< "$details" || true)
  ((id_count == 1)) || return 1
  if [[ -n "$expected_identifier" ]] \
    && ! grep -Fxq "Identifier=$expected_identifier" <<< "$details"; then
    return 1
  fi
  team_count=$(grep -Ec '^TeamIdentifier=' <<< "$details" || true)
  if [[ $team == - ]]; then
    ((team_count <= 1)) || return 1
    grep -Fxq 'Signature=adhoc' <<< "$details" || return 1
  else
    if grep -Fxq 'Signature=adhoc' <<< "$details"; then
      return 1
    fi
    ((team_count == 1)) || return 1
    grep -Fxq "TeamIdentifier=$team" <<< "$details" || return 1
    ts_count=$(grep -Ec '^Timestamp=' <<< "$details" || true)
    ((ts_count == 1)) || return 1
    grep -Eq '^Timestamp=[^[:space:]].+' <<< "$details" || return 1
  fi
  cd_count=$(grep -Ec '^CodeDirectory ' <<< "$details" || true)
  ((cd_count == 1)) || return 1
  grep -Eq '^CodeDirectory .*\bflags=0x[0-9a-f]+\([^)]*\bruntime\b[^)]*\)' <<< "$details" || return 1
  if [[ $require_macho == true ]]; then
    format_count=$(grep -Ec '^Format=' <<< "$details" || true)
    ((format_count == 1)) || return 1
    grep -Eq '^Format=Mach-O' <<< "$details" || return 1
  fi
}

is_valid_widevine_cdm() {
  local item="$1" details="$2" team="$3" widevine_team_id="$4"
  local id_count team_count
  if grep -Fxq 'Signature=adhoc' <<< "$details"; then
    return 1
  fi
  id_count=$(grep -Ec '^Identifier=' <<< "$details" || true)
  team_count=$(grep -Ec '^TeamIdentifier=' <<< "$details" || true)
  ((id_count == 1 && team_count == 1)) || return 1
  grep -Fxq "TeamIdentifier=$widevine_team_id" <<< "$details" || return 1
  if [[ $team != - ]]; then
    codesign --verify --strict -R "$(developer_id_requirement "$widevine_team_id")" "$item" 2>/dev/null || return 1
  fi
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
    if ! bundle_identifier=$(read_bundle_identifier "$app" "$sign_identity"); then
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

# rights_that_need_a_profile <code> prints the entitlements that macOS grants only with a provisioning
# profile. Only the app itself carries one, so macOS stops a helper with such an entitlement at its start.
rights_that_need_a_profile() {
  local entitlements
  entitlements=$(codesign -d --entitlements - --xml "$1" 2>/dev/null) || return 1
  { /usr/bin/grep -o '<key>[^<]*</key>' <<< "$entitlements" || true; } \
    | sed -e 's/<key>//' -e 's/<\/key>//' \
    | awk '!/^com\.apple\.security\./ || $0 == "com.apple.security.application-groups"'
}

# assert_replaces_release <app> <requirement> fails unless macOS takes the app for the published one.
# macOS binds what a person allowed (screen, camera, microphone, keychain) to that requirement, so
# an update that does not meet it loses all of it.
assert_replaces_release() {
  codesign --verify -R="$(cat "$2")" "$1"
}

# assert_release_signed <app> <team-id> fails unless every bundle and Mach-O file carries the
# hardened runtime and the team's signature; "-" requires an ad hoc signature instead.
# An ad hoc or foreign nested signature still passes --deep --strict, yet dyld library
# validation kills it at launch and notarization rejects it. Check every piece of code.
assert_release_signed() {
  local app="$1" team="$2" item details rights unsigned=0
  local widevine_team_id=EQHXZ8M8AV
  if [[ $team != - && ! $team =~ ^[A-Za-z0-9]{10}$ ]]; then
    echo "  !! invalid team identifier: $team" >&2
    return 1
  fi
  local identity="TeamIdentifier=$team"
  local devid_req=''
  if [[ $team == - ]]; then
    identity='Signature=adhoc'
  else
    devid_req=$(developer_id_requirement "$team")
  fi
  while IFS= read -r -d '' item; do
    if ! details=$(codesign -dvv "$item" 2>&1); then
      echo "  !! ${item#"$app"/} failed codesign -dvv" >&2
      unsigned=1
      continue
    fi
    # Google signs the Widevine CDM; it must stay that way for Chromium to load it.
    if $widevine && [[ $item == */Libraries/WidevineCdm/* ]] \
      && is_valid_widevine_cdm "$item" "$details" "$team" "$widevine_team_id"; then
      continue
    fi
    if [[ $team != - ]] \
      && ! codesign --verify --strict -R "$devid_req" "$item" 2>/dev/null; then
      echo "  !! ${item#"$app"/} failed codesign --verify --strict Developer ID requirement" >&2
      unsigned=1
      continue
    fi
    if ! verify_codesign_details "$details" "$team" '' false; then
      echo "  !! ${item#"$app"/} lacks $identity, the hardened runtime, or a secure timestamp" >&2
      unsigned=1
    fi
    # The app has its profile, and its command-line tool is checked below.
    if [[ $item == "$app" || $item == "$app"/Contents/MacOS/* ]]; then
      continue
    fi
    if ! rights=$(rights_that_need_a_profile "$item") || [[ -n "$rights" ]]; then
      echo "  !! ${item#"$app"/} may not carry ${rights:-entitlements that cannot be read}" >&2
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
      if ! bundle_identifier=$(read_bundle_identifier "$app" "$team"); then
        echo "  !! unable to read CFBundleIdentifier from Contents/Info.plist" >&2
        unsigned=1
      else
        local app_details=''
        if ! app_details=$(codesign -dvv "$app" 2>&1) \
          || ! verify_codesign_details "$app_details" "$team" "$bundle_identifier" false; then
          echo "  !! $(basename "$app") lacks Identifier=${bundle_identifier}" >&2
          unsigned=1
        fi
      fi
      if [[ $team != - ]]; then
        if ! codesign --verify --strict -R "$devid_req" "$cli" 2>/dev/null; then
          echo "  !! Contents/MacOS/shaar failed codesign --verify --strict" >&2
          unsigned=1
        fi
      elif ! codesign --verify --strict "$cli" 2>/dev/null; then
        echo "  !! Contents/MacOS/shaar failed codesign --verify --strict" >&2
        unsigned=1
      fi
      if ! details=$(codesign -dvv "$cli" 2>&1); then
        echo "  !! Contents/MacOS/shaar failed codesign -dvv" >&2
        unsigned=1
      else
        if ! verify_codesign_details "$details" "$team" '' true; then
          echo "  !! Contents/MacOS/shaar lacks $identity, the hardened runtime, Mach-O format, or a secure timestamp" >&2
          unsigned=1
        elif [[ -n "$bundle_identifier" ]] \
          && ! verify_codesign_details "$details" "$team" "${bundle_identifier}.cli" true; then
          echo "  !! Contents/MacOS/shaar lacks Identifier=${bundle_identifier}.cli" >&2
          unsigned=1
        fi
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
