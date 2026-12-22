#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Build the app that scripts/probe-sparkle-relaunch.py runs. It is build/Shaar.app with the same
# product built once more with the bridge's verification setting, which alone can use the mock
# keychain. Run scripts/bundle-app.sh --with-engine first. The result never ships.
set -euo pipefail
cd "$(dirname "$0")/.."
release_app=build/Shaar.app
test_app='build/Shaar Relaunch Test.app'
products=build/swiftpm/default
release_products=build/swiftpm/default-release
if [[ ! -d "$release_app" || ! -d "$products" ]]; then
  echo 'error: run bash scripts/bundle-app.sh --with-engine first.' >&2
  exit 1
fi

restore_release_products() {
  rm -rf "$products"
  mv "$release_products" "$products"
}

# Building in the release products recompiles only the bridge. The release products come back
# afterwards, so no release build and no CI cache starts from the test objects.
rm -rf "$release_products"
cp -cRp "$products" "$release_products"
trap restore_release_products EXIT
build=(swift build --manifest-cache none --scratch-path "$products" -c release)
SHAAR_PACKAGE_VERIFICATION_BUILD=1 "${build[@]}" --product ArcusisBrowser
binary_dir=$(SHAAR_PACKAGE_VERIFICATION_BUILD=1 "${build[@]}" --show-bin-path)

rm -rf "$test_app"
cp -cRp "$release_app" "$test_app"
executable="$test_app/Contents/MacOS/ArcusisBrowser"
info="$test_app/Contents/Info.plist"
cp "$binary_dir/ArcusisBrowser" "$executable"
# As in bundle-app.sh: Sparkle has to load from the bundle, not from the build folder.
package_rpath="$binary_dir/PackageFrameworks"
load_commands=$(otool -l "$executable")
if [[ "$load_commands" == *"path $package_rpath "* ]]; then
  install_name_tool -delete_rpath "$package_rpath" "$executable"
fi
# The engine preview's identity keeps this app away from a real profile.
plutil -replace CFBundleIdentifier -string com.arcusis.browser.engine-preview "$info"
plutil -replace ShaarDataFolderName -string 'Shaar Engine Preview' "$info"
plutil -replace ShaarCacheFolderName -string 'Shaar Engine Preview' "$info"
plutil -replace ShaarUseMockKeychain -bool YES "$info"
codesign --force --timestamp=none --sign - "$test_app"
codesign --verify --deep --strict "$test_app"
printf 'Built %s (for the relaunch probe only; never distributed).\n' "$test_app"
