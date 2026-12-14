#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p output/inputs
if [[ ! -x output/.venv/bin/python ]]; then
  python3 -m venv output/.venv
fi
export PATH="$PWD/output/.venv/bin:$PATH"
python -m pip install fonttools==4.69.1 brotli==1.2.1
python prepare.py
refresh=${RECAPTURE:-0}
for name in overview drawer pins profile-0 profile-1 profile-2 split inspector search site-controls rtl; do
  [[ -f output/inputs/$name.png ]] || refresh=1
done
[[ -f output/inputs/prompt.txt ]] || refresh=1
if [[ $refresh == 1 ]]; then
  mkdir -p output/probe
  git -C ../.. archive HEAD -- ':!marketing' | tar -xf - -C output/probe
  python capture.py
fi
swiftc -typecheck render.swift
start=$SECONDS
swift render.swift
echo "$((SECONDS - start))" >output/seconds
magick montage output/[01][0-9]-*-2880x1800.png -tile 2x5 -geometry 800x500+6+6 -background '#e9f0e4' output/contact-sheet.png
python verify.py
