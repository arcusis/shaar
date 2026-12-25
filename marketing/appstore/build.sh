#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
# Build the App Store screenshots and promotional pictures, in English or Hebrew.
set -euo pipefail
cd "$(dirname "$0")"
# shellcheck source=marketing/locale.sh
source ../locale.sh
mkdir -p "$out"/inputs
if [[ ! -x "$out"/.venv/bin/python ]]; then
  python3 -m venv "$out"/.venv
fi
export PATH="$PWD/$out/.venv/bin:$PATH"
python -m pip install --require-hashes --only-binary=:all: -r requirements.txt
pnpm --dir ../../website build
python prepare.py
refresh=${RECAPTURE:-0}
for name in overview drawer pins profile-0 profile-1 profile-2 split inspector search site-controls rtl; do
  [[ -f "$out"/inputs/$name.png ]] || refresh=1
done
[[ -f "$out"/inputs/prompt.txt ]] || refresh=1
if [[ $SHAAR_MARKETING_LOCALE == he && ! -f "$out/inputs/private.png" ]]; then refresh=1; fi
if [[ $refresh == 1 ]]; then
  mkdir -p "$out"/probe
  git -C ../.. archive HEAD -- ':!marketing' | tar -xf - -C "$out"/probe
  python capture.py
fi
swiftc -typecheck render.swift
start=$SECONDS
swift render.swift
echo "$((SECONDS - start))" >"$out"/seconds
magick montage "$out"/[01][0-9]-*-2880x1800.png -tile 2x5 -geometry 800x500+6+6 -background '#e9f0e4' "$out"/contact-sheet.png
python verify.py
