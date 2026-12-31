#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Download the pinned engine and verify it before anything uses it.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $(uname -m) == arm64 ]] || { echo 'Pinned engine requires Apple silicon.' >&2; exit 1; }
build_root="$PWD/build"
cache="$build_root/EngineCache"
if [[ -L "$build_root" || -L "$cache" ]]; then
  echo 'Engine cache root must not be a symlink.' >&2; exit 1
fi
if [[ ( -e "$build_root" && ! -d "$build_root" ) || ( -e "$cache" && ! -d "$cache" ) ]]; then
  echo 'Engine cache root must be a directory.' >&2; exit 1
fi
pin=ThirdParty/ChromiumEngine/pin.json
kind=shaar
receipt_args=()
if [[ ${SHAAR_DISTRIBUTION:-developerid} == appstore ]]; then
  pin=ThirdParty/ChromiumEngine/appstore-pin.json
  kind=mas
  receipt_args=(--extra-series ThirdParty/ChromiumEngine/mas-build.json)
  if [[ -z ${SHAAR_APPSTORE_ENGINE_ARCHIVE_PATH:-} ]]; then
    echo 'Set SHAAR_APPSTORE_ENGINE_ARCHIVE_PATH to the pinned Mac App Store engine archive.' >&2
    exit 1
  fi
fi
jq -e --arg kind "$kind" '.schemaVersion == 1 and .sourceKind == "shaar" and
  (.releaseTag | test("^engine-[1-9][0-9]*\\.0\\.[1-9][0-9]*\\.[1-9][0-9]*-" + $kind + "\\.[1-9][0-9]*$")) and
  (.asset | test("^ShaarEngine-[1-9][0-9]*\\.0\\.[1-9][0-9]*\\.[1-9][0-9]*-" + $kind + "\\.[1-9][0-9]*\\.tar\\.xz$")) and
  (.sha256 | test("^[0-9a-f]{64}$"))' "$pin" >/dev/null
tag=$(jq -er .releaseTag "$pin")
asset=$(jq -er .asset "$pin")
checksum=$(jq -er .sha256 "$pin")
[[ $asset == "ShaarEngine-${tag#engine-}.tar.xz" ]] || {
  echo 'Shaar engine asset and tag do not match.' >&2; exit 1;
}
archive_override=${SHAAR_ENGINE_ARCHIVE_PATH:-}
if [[ $kind == mas ]]; then
  archive_override=$SHAAR_APPSTORE_ENGINE_ARCHIVE_PATH
fi
archive="${archive_override:-$cache/$asset}"
[[ ! -L "$PWD/build" && ! -L "$cache" ]] || {
  echo 'Refusing symlinked engine cache directory.' >&2; exit 1;
}
mkdir -p "$cache"
if [[ -L "$archive" || ( -e "$archive" && ! -f "$archive" ) || -L "$archive.partial" ]]; then
  echo 'Engine archive cache paths must not be symlinks.' >&2
  exit 1
fi
verify() { [[ $(shasum -a 256 "$1" | cut -d ' ' -f 1) == "$checksum" ]]; }
if [[ -n $archive_override ]]; then
  [[ -f "$archive" ]] || { echo 'Specified engine archive does not exist.' >&2; exit 1; }
  verify "$archive" || { echo 'Engine checksum mismatch; refusing extraction.' >&2; exit 1; }
elif [[ ! -f "$archive" ]] || ! verify "$archive"; then
  echo "Fetching pinned Shaar engine $tag..." >&2
  if curl --fail --location --connect-timeout 30 --max-time 900 --retry 3 --retry-max-time 180 \
    "https://github.com/arcusis/shaar/releases/download/$tag/$asset" \
    --output "$archive.partial" >&2; then
    :
  else
    status=$?
    rm -f "$archive.partial"
    exit "$status"
  fi
  if ! verify "$archive.partial"; then
    rm -f "$archive.partial"
    echo 'Engine checksum mismatch; refusing extraction.' >&2
    exit 1
  fi
  mv "$archive.partial" "$archive"
fi
python3 scripts/engine_patches.py --verify-archive "$archive" ${receipt_args[@]+"${receipt_args[@]}"} || {
  echo 'Engine archive has an incomplete patch receipt; refusing extraction.' >&2; exit 1;
}
destination="$cache/${checksum:0:16}"
if [[ -L "$destination" || ( -e "$destination" && ! -d "$destination" ) ]]; then
  echo 'Engine cache destination must be a regular directory.' >&2
  exit 1
fi
if [[ ! -f "$destination/.verified-$checksum" ]]; then
  archive_paths=$(tar -tf "$archive") || {
    echo 'Cannot inspect engine archive; refusing extraction.' >&2
    exit 1
  }
  if /usr/bin/grep -E '(^/|(^|/)\.\.(/|$))' <<< "$archive_paths" >&2; then
    echo 'Unsafe archive path; refusing extraction.' >&2
    exit 1
  else
    validation_status=$?
    [[ $validation_status == 1 ]] || {
      echo 'Archive path validation failed; refusing extraction.' >&2
      exit 1
    }
  fi
  staging=$(mktemp -d "$cache/stage.XXXXXXXX")
  trap 'rm -rf "$staging"' EXIT
  tar -xf "$archive" -C "$staging"
  framework="$staging/Chromium Framework.framework"
  [[ -f "$framework/Versions/Current/Chromium Framework" ]] || {
    echo 'Engine framework missing.' >&2; exit 1
  }
  python3 scripts/engine_payload.py --archive "$archive" --framework "$framework" --pin "$pin" >/dev/null || {
    echo 'Engine payload verification failed; refusing bundle.' >&2
    exit 1
  }
  rm -rf "$destination"
  mv "$staging" "$destination"
  touch "$destination/.verified-$checksum"
fi
framework="$destination/Chromium Framework.framework"
[[ -f "$framework/Versions/Current/Chromium Framework" ]] || { echo 'Engine framework missing.' >&2; exit 1; }
python3 scripts/engine_payload.py --archive "$archive" --framework "$framework" --pin "$pin" >/dev/null || {
  echo 'Engine payload verification failed; refusing bundle.' >&2
  exit 1
}
if ! /usr/bin/grep -a -q 'capture_changed' \
  "$framework/Versions/Current/Chromium Framework"; then
  echo 'Engine is missing the required capture indicator event.' >&2
  exit 1
fi
printf '%s\n' "$framework"
