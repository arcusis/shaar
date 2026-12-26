#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Put the pinned Shaar test engine into the verification bundle that bundle-app.sh built with the
# shipping engine, and sign it again. The result is the bundle that bundle-app.sh builds with
# SHAAR_TEST_SHAAR_ENGINE=1, without another Swift build. Verification bundles never ship.
set -euo pipefail
cd "$(dirname "$0")/.."
python="${PYTHON:-.venv/bin/python}"
source scripts/engine-signing.sh
source scripts/stage-engine-framework.sh
adhoc_sign() { codesign --force --timestamp=none --sign - "$@"; }
app="build/Shaar Verification.app"
destination="$app/Contents/Frameworks/Chromium Framework.framework"
if [[ ! -d "$destination" ]]; then
  echo "error: no verification bundle with an engine: $app" >&2
  exit 1
fi
framework=$(bash scripts/fetch-shaar-test-engine.sh)
rm -rf "$destination"
stage_engine_framework "$python" "$framework" "$destination" Shaar
sign_engine_framework "$destination" adhoc_sign
"$python" scripts/acknowledgements.py "$app/Contents" developerid
adhoc_sign "$app"
codesign --verify --deep --strict "$app"
printf 'Put the Shaar test engine into %s.\n' "$app"
