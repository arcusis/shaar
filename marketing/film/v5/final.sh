#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Run after Gate A. Keep the exact edit and audio receipt used for approval.
set -euo pipefail
cd "$(dirname "$0")/.."
out=output/v5
[[ -f "$out/start" ]] || date +%s > "$out/start"
function cycles {
    blender -b --factory-startup --python-exit-code 1 -P v5/preview.py -- final "$@" --cycles-device METAL
}
if [[ "${1:-}" != --finish ]]; then
    cmp "$out/film-cues.json" "${SHAAR_SOUND_SESSION:?Set SHAAR_SOUND_SESSION to the sound session directory}/../film-cues.json"
    python -B v5/pages.py
    if [[ ! -s "$out/meadow-hero.png" ]]; then
        cycles intro hero patch 353 354
        cp "$out/correction/f0353.png" "$out/meadow-hero.png"
    fi
    cycles intro range 284 394
    for i in {0..13}; do
        magick "$out/quality/f0$((352+3*i)).png" -quality 98 "$out/site/flight$i.jpg"
    done
    python -B capture.py --v5 --motion --pickup --retina
    python -B capture.py --v5 --motion --retina
    python -B v5/live.py --retina duo desk first middle last
    cycles reel394 range 394 434
    python -B v5/check_quality.py
    exit
fi
cycles intro opening displays reel394 reel984 reel1392
python -B v5/deliver.py --master
if [[ ! -s "$out/poster.png" ]]; then
    cycles intro hero patch 2236 2237
    cp "$out/correction/f2236.png" "$out/poster.png"
fi
cycles portrait
python -B v5/deliver.py --extras
