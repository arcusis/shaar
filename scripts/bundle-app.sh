#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

set -euo pipefail
cd "$(dirname "$0")/.."
python="${PYTHON:-.venv/bin/python}"
if [[ ! -x "$python" ]]; then
  echo "error: $python not found; run: bash scripts/bootstrap.sh" >&2
  exit 1
fi
# Validate the shared release constants before bash sources them.
"$python" scripts/release_feed.py describe >/dev/null
source scripts/release-config.sh
source scripts/engine-signing.sh
# Development bundles are signed ad hoc for local use only.
adhoc_sign() { codesign --force --timestamp=none --sign - "$@"; }
# The binary and the bundle must agree on the build channel. Package.swift reads the same variable.
# appstore leaves Sparkle out of the binary, the bundle and Info.plist (the Mac App Store forbids
# self-updating apps); unset or developerid is the self-updating Developer ID build.
case ${SHAAR_DISTRIBUTION:-developerid} in
  developerid) app_store=false ;;
  appstore) app_store=true ;;
  *)
    echo 'SHAAR_DISTRIBUTION must be developerid, appstore, or unset.' >&2
    exit 2
    ;;
esac
export SHAAR_DISTRIBUTION=${SHAAR_DISTRIBUTION:-developerid}
# Probes live only in the ShaarVerification harness; a shipped executable must not contain them.
assert_no_verification_code() {
  "$python" scripts/check-shipping-harness.py --binary "$1"
}
# An App Store executable must not link Sparkle.
assert_no_sparkle() {
  if otool -L "$1" | /usr/bin/grep -qi sparkle; then
    echo "error: the App Store executable still links Sparkle: $1" >&2
    return 1
  fi
}
configuration=release
with_engine=false
with_updates=false
with_verification=false
with_widevine_cdm=false
preview_shaar_engine=false
seen_configuration=false
seen_engine=false
seen_updates=false
seen_verification=false
seen_widevine_cdm=false
seen_preview_shaar_engine=false
seen_mock_keychain=false
mock_keychain=false
while (($#)); do
  case "$1" in
    --configuration)
      if $seen_configuration || (($# < 2)) || [[ "$2" == --* ]]; then
        echo 'Usage: bundle-app.sh [--configuration release|debug] [--with-engine] [--with-widevine-cdm] [--with-updates] [--verification] [--preview-shaar-engine] [--mock-keychain]' >&2
        exit 2
      fi
      case "$2" in
        release|debug) configuration="$2" ;;
        *) echo "Unknown configuration: $2" >&2; exit 2 ;;
      esac
      seen_configuration=true
      shift 2
      ;;
    --with-engine)
      if $seen_engine; then
        echo 'Duplicate option: --with-engine' >&2
        exit 2
      fi
      seen_engine=true
      with_engine=true
      shift
      ;;
    --with-updates)
      if $seen_updates; then
        echo 'Duplicate option: --with-updates' >&2
        exit 2
      fi
      seen_updates=true
      with_updates=true
      shift
      ;;
    --verification)
      if $seen_verification; then
        echo 'Duplicate option: --verification' >&2
        exit 2
      fi
      seen_verification=true
      with_verification=true
      shift
      ;;
    --with-widevine-cdm)
      if $seen_widevine_cdm; then
        echo 'Duplicate option: --with-widevine-cdm' >&2
        exit 2
      fi
      seen_widevine_cdm=true
      with_widevine_cdm=true
      shift
      ;;
    --preview-shaar-engine)
      if $seen_preview_shaar_engine; then
        echo 'Duplicate option: --preview-shaar-engine' >&2
        exit 2
      fi
      seen_preview_shaar_engine=true
      preview_shaar_engine=true
      shift
      ;;
    --mock-keychain)
      if $seen_mock_keychain; then
        echo 'Duplicate option: --mock-keychain' >&2
        exit 2
      fi
      seen_mock_keychain=true
      mock_keychain=true
      shift
      ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done
# Empty, 0, and false leave the flag's choice alone. 1 and true request the mock.
case ${SHAAR_MOCK_KEYCHAIN:-} in
  ''|0|false|FALSE|no|NO) ;;
  1|true|TRUE|yes|YES) mock_keychain=true ;;
  *)
    echo 'SHAAR_MOCK_KEYCHAIN must be 1, true, 0, false, or unset.' >&2
    exit 2
    ;;
esac
# The update feed belongs only in release engine bundles; release.sh is its one caller.
if $with_updates && { [[ "$configuration" != release ]] || ! $with_engine; }; then
  echo '--with-updates requires --configuration release and --with-engine.' >&2
  exit 2
fi
# The App Store build has no update feed, so it cannot carry one.
if $app_store && $with_updates; then
  echo '--with-updates is incompatible with SHAAR_DISTRIBUTION=appstore.' >&2
  exit 2
fi
# A Developer ID release must keep the login keychain. Refuse the mock before the build.
if $with_updates && $mock_keychain; then
  echo 'error: release bundles refuse ShaarUseMockKeychain. Unset SHAAR_MOCK_KEYCHAIN and omit --mock-keychain.' >&2
  exit 2
fi
# The verification harness drives the real engine and never ships, so it never carries a feed.
if $with_verification && { ! $with_engine || $with_updates; }; then
  echo '--verification requires --with-engine and excludes --with-updates.' >&2
  exit 2
fi
if $with_widevine_cdm && ! $with_engine; then
  echo '--with-widevine-cdm requires --with-engine.' >&2
  exit 2
fi
if [[ ${SHAAR_TEST_SHAAR_ENGINE:-0} == 1 ]] && ! $with_verification; then
  echo 'The Shaar test engine is allowed only in a verification bundle.' >&2
  exit 2
fi
if $app_store && [[ ${SHAAR_TEST_SHAAR_ENGINE:-0} == 1 ]]; then
  echo 'The Mac App Store variant requires the App Store engine.' >&2
  exit 2
fi
if $preview_shaar_engine && { ! $with_engine || $with_updates || $with_verification; }; then
  echo '--preview-shaar-engine requires --with-engine and excludes --with-updates and --verification.' >&2
  exit 2
fi
engine_pin=ThirdParty/ChromiumEngine/pin.json

bundle_identifier=$SHAAR_BUNDLE_IDENTIFIER
bundle_name=Shaar
data_folder_name='Arcusis Browser'
cache_folder_name=Shaar
if $with_verification; then
  executable=ShaarVerification
  bundle_identifier=$SHAAR_VERIFICATION_BUNDLE_IDENTIFIER
  scratch_path=${SHAAR_BUNDLE_VERIFICATION_SCRATCH_PATH:-build/swiftpm/verification}
  app="build/Shaar Verification.app"
elif $with_engine; then
  executable=ArcusisBrowser
  scratch_path="build/swiftpm/default"
  if $preview_shaar_engine; then
    bundle_identifier=com.arcusis.browser.engine-preview
    bundle_name='Shaar Engine Preview'
    data_folder_name='Shaar Engine Preview'
    cache_folder_name='Shaar Engine Preview'
    app="build/Shaar Engine Preview.app"
  else
    app="build/Shaar.app"
  fi
else
  executable=ArcusisBrowser
  scratch_path="build/swiftpm/default"
  app="build/Shaar Shell.app"
fi
# The App Store build uses its own SwiftPM scratch path and bundle name so it never overwrites the
# Developer ID build. It declares no packages, and SwiftPM would delete the tracked Package.resolved
# that the Developer ID build needs unless automatic resolution is off.
manifest_flags=(--manifest-cache none)
if $app_store; then
  scratch_path="build/swiftpm/appstore"
  manifest_flags+=(--disable-automatic-resolution)
  if $with_verification; then
    scratch_path="build/swiftpm/appstore-verification"
  fi
  if $with_engine; then
    engine_pin=ThirdParty/ChromiumEngine/appstore-pin.json
  fi
fi
swift_build() {
  if [[ -n ${SHAAR_BUNDLE_SWIFT_JOBS:-} ]]; then
    [[ $SHAAR_BUNDLE_SWIFT_JOBS =~ ^[1-9][0-9]*$ ]] || {
      echo 'SHAAR_BUNDLE_SWIFT_JOBS must be a positive integer.' >&2
      return 2
    }
    swift build --jobs "$SHAAR_BUNDLE_SWIFT_JOBS" "${manifest_flags[@]}" \
      --scratch-path "$scratch_path" -c "$configuration" "$@"
    return
  fi
  swift build "${manifest_flags[@]}" --scratch-path "$scratch_path" -c "$configuration" "$@"
}
mkdir -p "$scratch_path"
bundle_cli=false
if [[ $SHAAR_BUNDLE_TOOL == true ]] && ! $app_store; then
  bundle_cli=true
fi
if $with_verification; then
  # ShaarVerification imports the app module with @testable. Its own scratch path keeps
  # testing-enabled objects out of the shipping build, which never enables this build setting.
  SHAAR_PACKAGE_VERIFICATION_BUILD=1 swift_build --product "$executable" -Xswiftc -enable-testing
else
  swift_build --product "$executable"
fi
if $bundle_cli; then
  # Never pass SHAAR_PACKAGE_VERIFICATION_BUILD=1 or -enable-testing to the sibling CLI binary.
  SHAAR_PACKAGE_VERIFICATION_BUILD=0 swift_build --product shaar
fi
binary_dir=$(swift_build --show-bin-path)
if $app_store; then
  app="${app%.app} App Store.app"
fi
if [[ "$configuration" == debug ]]; then
  app="${app%.app} Debug.app"
fi
# Start from an empty bundle so files from earlier builds, such as an old icon, never linger.
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$binary_dir/$executable" "$app/Contents/MacOS/$executable"
if ! $with_verification; then
  assert_no_verification_code "$app/Contents/MacOS/$executable"
fi
# SwiftPM can add its package Frameworks directory as an absolute build rpath.
# Remove it so runtime resolves only the app's relative Frameworks directory.
package_rpath="$binary_dir/PackageFrameworks"
strip_package_rpath() {
  local load_commands
  load_commands=$(otool -l "$1")
  if [[ "$load_commands" == *"path $package_rpath "* ]]; then
    install_name_tool -delete_rpath "$package_rpath" "$1"
  fi
}
strip_package_rpath "$app/Contents/MacOS/$executable"
if $bundle_cli; then
  cp "$binary_dir/shaar" "$app/Contents/MacOS/shaar"
  assert_no_verification_code "$app/Contents/MacOS/shaar"
  strip_package_rpath "$app/Contents/MacOS/shaar"
fi
# Stage every shipping SwiftPM resource bundle, including the Audits scripts.
# A produced ArcusisBrowser_*.bundle that is not copied into Contents/Resources fails the build.
"$python" scripts/stage-browser-resources.py \
  "$binary_dir" "$app/Contents/Resources"
cp Resources/Branding/Shaar.icns "$app/Contents/Resources/Shaar.icns"
if [[ -d Resources/Audio ]]; then
  mkdir -p "$app/Contents/Resources/Audio"
  cp Resources/Audio/*.m4a "$app/Contents/Resources/Audio/" 2>/dev/null || true
fi
cp -R Resources/ExtensionManager "$app/Contents/Resources/ExtensionManager"
"$python" scripts/fetch-framework-devtools.py \
  --output "$app/Contents/Resources/FrameworkDevTools"
mkdir -p "$app/Contents/Resources/Privacy"
cp Resources/Privacy/tracker-domains.json "$app/Contents/Resources/Privacy/"
mkdir -p "$app/Contents/Resources/ChromiumEngine"
cp "$engine_pin" "$app/Contents/Resources/ChromiumEngine/pin.json"
cp LICENSE NOTICE THIRD_PARTY_NOTICES.md \
  "$app/Contents/Resources/ChromiumEngine/"
if $app_store && $with_engine; then
  cp ThirdParty/ChromiumEngine/notices/electron-LICENSE "$app/Contents/Resources/ChromiumEngine/"
fi
mkdir -p "$app/Contents/Frameworks"
if $app_store; then
  # No Sparkle framework, XPC services or license: the App Store executable does not link it.
  assert_no_sparkle "$app/Contents/MacOS/$executable"
else
  # The executable links Sparkle, so every bundle embeds it. Copy the pinned SwiftPM artifact
  # unchanged: its own signatures and entitlements stay intact for release re-signing.
  ditto "$binary_dir/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
  mkdir -p "$app/Contents/Resources/Sparkle"
  cp "$scratch_path/artifacts/sparkle/Sparkle/LICENSE" "$app/Contents/Resources/Sparkle/LICENSE"
fi
if $with_engine; then
  if $with_verification && [[ ${SHAAR_TEST_SHAAR_ENGINE:-0} == 1 ]]; then
    framework=$(bash scripts/fetch-shaar-test-engine.sh)
  else
    framework=$(bash scripts/fetch-engine.sh)
  fi
  # Keep version symlinks and upstream resources. Re-sign nested code inside out.
  ditto "$framework" "$app/Contents/Frameworks/Chromium Framework.framework"
  "$python" scripts/rebrand-engine-framework.py \
    "$app/Contents/Frameworks/Chromium Framework.framework"
  if $with_widevine_cdm; then
    "$python" scripts/stage-widevine-cdm.py \
      "$app/Contents/Frameworks/Chromium Framework.framework"
  fi
  "$python" - "$app/Contents/Frameworks/Chromium Framework.framework" "$bundle_name" \
    Resources/Branding/Shaar.icns <<'PY'
import plistlib
import shutil
import sys
from pathlib import Path

framework = Path(sys.argv[1])
product_name = sys.argv[2]
app_icon = Path(sys.argv[3])
helpers = sorted((framework / "Versions/Current/Helpers").glob("*Alerts*.app"))
if len(helpers) != 2:
    raise SystemExit("Expected both Chromium Alerts helpers in the bundled framework.")
for helper in helpers:
    contents = helper / "Contents"
    info_path = contents / "Info.plist"
    info = plistlib.loads(info_path.read_bytes())
    if not info.get("CFBundleIdentifier", "").endswith(".alerts"):
        raise SystemExit(f"Unexpected Alerts helper identifier: {helper}")
    info["CFBundleName"] = product_name
    info["CFBundleDisplayName"] = product_name
    info["CFBundleIconFile"] = "app.icns"
    info.pop("CFBundleIconName", None)
    info_path.write_bytes(plistlib.dumps(info))
    resources = contents / "Resources"
    resources.mkdir(exist_ok=True)
    for localized in resources.glob("*.lproj/InfoPlist.strings"):
        values = plistlib.loads(localized.read_bytes())
        for key in ("CFBundleDisplayName", "CFBundleName"):
            if key in values:
                values[key] = product_name
        localized.write_bytes(plistlib.dumps(values))
    (resources / "Shaar.icns").unlink(missing_ok=True)
    icon_path = resources / "app.icns"
    icon_path.unlink(missing_ok=True)
    shutil.copyfile(app_icon, icon_path)
    (resources / "Assets.car").unlink(missing_ok=True)
PY
  sign_engine_framework "$app/Contents/Frameworks/Chromium Framework.framework" adhoc_sign
  if $with_widevine_cdm; then
    widevine_binary="$app/Contents/Frameworks/Chromium Framework.framework/Versions/Current/Libraries/WidevineCdm/_platform_specific/mac_arm64/libwidevinecdm.dylib"
    codesign --verify --strict "$widevine_binary"
    codesign -dv --verbose=4 "$widevine_binary" 2>&1 | \
      /usr/bin/grep -Fx 'TeamIdentifier=EQHXZ8M8AV' >/dev/null || {
        echo 'Bundling changed the Google Widevine code-signing identity.' >&2
        exit 1
      }
  fi
fi
# Only Developer ID release bundles carry the update feed; without it the app never starts Sparkle.
update_keys=''
if $with_updates; then
  update_keys="  <key>SUFeedURL</key><string>$SHAAR_FEED_URL</string>
  <key>SUPublicEDKey</key><string>$SHAAR_SPARKLE_PUBLIC_ED_KEY</string>
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUEnableInstallerLauncherService</key><true/>"
fi
# The engine preview always stays off the regular browser's Safe Storage item.
# Other ad-hoc bundles opt in with SHAAR_MOCK_KEYCHAIN or --mock-keychain.
mock_keychain_key=''
if $preview_shaar_engine || $mock_keychain; then
  mock_keychain_key='  <key>ShaarUseMockKeychain</key><true/>'
fi
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>he</string></array>
  <key>CFBundleExecutable</key><string>$executable</string>
  <key>CFBundleIdentifier</key><string>$bundle_identifier</string>
  <key>CFBundleName</key><string>$bundle_name</string>
  <key>CFBundleDisplayName</key><string>$bundle_name</string>
  <key>NSUserActivityTypes</key><array><string>NSUserActivityTypeBrowsingWeb</string></array>
  <key>ShaarDataFolderName</key><string>$data_folder_name</string>
  <key>ShaarCacheFolderName</key><string>$cache_folder_name</string>
  <key>CFBundleURLTypes</key><array><dict>
    <key>CFBundleURLName</key><string>Web URLs</string>
    <key>CFBundleURLSchemes</key><array><string>http</string><string>https</string></array>
  </dict></array>
  <key>CFBundleDocumentTypes</key><array>
    <dict>
      <key>CFBundleTypeName</key><string>Web Page</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array>
        <string>public.html</string><string>public.xhtml</string>
        <string>com.apple.web-internet-location</string>
      </array>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>PDF Document</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array>
        <string>com.adobe.pdf</string>
      </array>
    </dict>
  </array>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>Shaar.icns</string>
  <key>CFBundleShortVersionString</key><string>$SHAAR_BUNDLE_VERSION</string>
  <key>CFBundleVersion</key><string>$SHAAR_BUILD_VERSION</string>
  <key>NSHumanReadableCopyright</key><string>© 2026 Arcusis. All rights reserved.</string>
  <key>LSMinimumSystemVersion</key><string>$SHAAR_MINIMUM_SYSTEM_VERSION</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>UTExportedTypeDeclarations</key><array><dict>
    <key>UTTypeIdentifier</key><string>com.arcusis.browser.sidebar-item</string>
    <key>UTTypeDescription</key><string>Arcusis Sidebar Item</string>
    <key>UTTypeConformsTo</key><array><string>public.data</string></array>
  </dict></array>
  <key>NSCameraUsageDescription</key><string>Allow websites you approve to use your camera for video calls.</string>
  <key>NSMicrophoneUsageDescription</key><string>Allow websites you approve to use your microphone for calls.</string>
  <key>NSLocationUsageDescription</key><string>Allow websites you approve to use your location, such as maps and delivery sites.</string>
  <key>NSLocationWhenInUseUsageDescription</key><string>Allow websites you approve to use your location, such as maps and delivery sites.</string>
  <key>NSBluetoothAlwaysUsageDescription</key><string>Allow websites you approve to connect to Bluetooth devices, such as security keys and phones used for passkey sign-in.</string>
  <key>NSLocalNetworkUsageDescription</key><string>Allow Shaar to connect to devices and services on your local network, such as printers and local web servers.</string>
$update_keys
$mock_keychain_key
</dict></plist>
PLIST
if $app_store && { [[ -e "$app/Contents/MacOS/shaar" || -L "$app/Contents/MacOS/shaar" ]] \
  || [[ -n "$(find "$app/Contents/MacOS" -maxdepth 1 -iname shaar -print -quit)" ]]; }; then
  echo "error: the App Store bundle must not contain the shaar CLI: $app/Contents/MacOS/shaar" >&2
  exit 1
fi
if $bundle_cli; then
  # Sign sibling Mach-O binaries before the .app bundle: codesign on an app bundle signs only
  # CFBundleExecutable, and install_name_tool invalidates linker ad-hoc signatures on arm64.
  adhoc_sign --identifier "${bundle_identifier}.cli" "$app/Contents/MacOS/shaar"
fi
adhoc_sign "$app"
codesign --verify --deep --strict "$app"
if $with_verification; then
  printf 'Built %s (verification harness; local ad-hoc signature; never distributed).\n' "$app"
elif $app_store; then
  printf 'Built %s (App Store variant without Sparkle; local ad-hoc signature; not App Store signed).\n' "$app"
elif [[ "$configuration" == debug ]]; then
  printf 'Built %s (debug development bundle; local ad-hoc signature; not notarized or release-ready).\n' "$app"
else
  printf 'Built %s (local ad-hoc signature; not notarized).\n' "$app"
fi
