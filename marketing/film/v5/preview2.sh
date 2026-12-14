#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Run after Gate A. Resume existing offscreen takes and review frames.
# Nothing here invokes the final renderer or posts a review.
set -euo pipefail
cd "$(dirname "$0")/.."
function render_review {
    blender -b --factory-startup --python-exit-code 1 -P v5/preview.py -- "$@"
}
python -B v5/pages.py
render_review intro
for i in {0..13}; do
    magick "output/v5/preview2/f0$((352+3*i)).png" -quality 98 "output/v5/site/flight$i.jpg"
done
# Capture recovery in a separate profile before recording the Mini handoff.
python -B capture.py --v5 --motion --pickup
python -B capture.py --v5 --motion
python -B v5/live.py duo desk first middle last
render_review opening displays reel394 reel984 reel1392
python -B v5/check_preview.py
