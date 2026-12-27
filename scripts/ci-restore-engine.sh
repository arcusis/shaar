#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Recreate the omitted framework from the pinned, receipt-checked archive.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/engine-signing.sh
source scripts/stage-engine-framework.sh
adhoc_sign() { codesign --force --timestamp=none --sign - "$@"; }
python="${PYTHON:-.venv/bin/python}"
app="build/Shaar Verification.app"
destination="$app/Contents/Frameworks/Chromium Framework.framework"
[[ -x "$app/Contents/MacOS/ShaarVerification" && ! -e "$destination" && ! -L "$destination" ]]
case "$1" in
  production) framework=$(bash scripts/fetch-engine.sh) ;;
  test) framework=$(bash scripts/fetch-shaar-test-engine.sh) ;;
  *) exit 2 ;;
esac
stage_engine_framework "$python" "$framework" "$destination" Shaar
sign_engine_framework "$destination" adhoc_sign
if [[ "$1" == test ]]; then
  "$python" scripts/acknowledgements.py "$app/Contents" developerid
fi
adhoc_sign "$app"
codesign --verify --deep --strict "$app"
