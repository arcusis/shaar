#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# SwiftPM links the intent types, but our manually assembled app needs Xcode's metadata too.
set -euo pipefail
binary=$1
bundle_identifier=$2
resources=$3
temporary=$(mktemp -d)
trap 'rm -rf "$temporary"' EXIT

sdk=$(xcrun --sdk macosx --show-sdk-path)
processor=$(xcrun --find appintentsmetadataprocessor)
version=$(xcodebuild -version | awk '/Build version/ {print $3}')
source_file="$PWD/Sources/ArcusisBrowser/ShaarAppIntents.swift"
values="$temporary/ShaarAppIntents.swiftconstvalues"
printf '%s\n' "$source_file" > "$temporary/sources"
printf '%s\n' "$values" > "$temporary/values"
printf '%s\n' '["AppIntent","AppEntity","EntityQuery","AppShortcutsProvider"]' > "$temporary/protocols.json"

# Type-check the self-contained declarations under the linked module name. This works with
# both SwiftPM build systems, including those that do not emit constant values by default.
xcrun swiftc -frontend -typecheck -primary-file "$source_file" -module-name ArcusisBrowser \
  -swift-version 6 -target arm64-apple-macosx26.0 -sdk "$sdk" \
  -emit-const-values-path "$values" -const-gather-protocols-file "$temporary/protocols.json"

# Xcode 26 also takes the linked executable. Newer processors use only the compiler output.
options=$("$processor" --help 2>&1 || true)
arguments=(--deployment-aware-processing)
if [[ $options == *--binary-file* ]]; then
  arguments+=(--binary-file "$binary" --bundle-identifier "$bundle_identifier" --compile-time-extraction)
fi
"$processor" --toolchain-dir "${processor%/usr/bin/*}" --module-name ArcusisBrowser \
  --sdk-root "$sdk" --xcode-version "$version" --platform-family macOS --deployment-target 26.0 \
  --target-triple arm64-apple-macosx26.0 --source-file-list "$temporary/sources" \
  --swift-const-vals-list "$temporary/values" --output "$resources" "${arguments[@]}"
test -s "$resources/Metadata.appintents/extract.actionsdata"
xcrun appshortcutstringsprocessor --source-file Resources/Localizations/AppShortcuts.xcstrings \
  --input-data-path "$resources/Metadata.appintents" --platform-family macOS --deployment-target 26.0
