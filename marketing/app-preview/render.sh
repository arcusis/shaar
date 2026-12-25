#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
# Render the picture of the App Preview film, in English or Hebrew.
# Run with Bash from a Python venv with numpy and scipy.
# Requires Apple silicon, Xcode, OpenSSL 3+ and FFmpeg with libvpx and libx264.
# --captured reuses the current validated PNG sequence.
set -euo pipefail
cd "$(dirname "$0")"
# shellcheck source=marketing/locale.sh
source ../locale.sh
swiftc -O Typeset.swift -o "$out"/typeset
if [[ ${1:-} != --captured ]]; then
  python -B atlas.py
  "$out"/typeset slides | ffmpeg -loglevel error -y -f rawvideo -pix_fmt bgra -s 960x540 -r 30 \
    -i - -c:v libvpx-vp9 -threads 4 -speed 5 -crf 16 -b:v 0 -pix_fmt yuv420p "$out"/site/review.webm
  python -B capture.py
fi
"$out"/typeset plates
swiftc -O Edit.swift -o "$out"/edit
start=$(date +%s)
"$out"/edit | ffmpeg -hide_banner -loglevel error -y -f rawvideo -pix_fmt bgra -s 1920x1080 \
  -r 30 -i - -vf 'scale=out_color_matrix=bt709:flags=lanczos,format=yuv420p,setsar=1' \
  -colorspace bt709 -color_primaries bt709 -color_trc bt709 -c:v libx264 -preset medium \
  -profile:v high -level:v 4.0 -refs 4 -g 60 -b:v 11000k -maxrate 11000k -bufsize 11000k \
  -x264-params 'nal-hrd=cbr:force-cfr=1' "$out"/v4-picture.mp4
echo "$(( $(date +%s) - start ))" > "$out"/v4-render-seconds.txt
bash review.sh "$out"
