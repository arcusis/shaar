#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
# Run with Bash from a Python venv with numpy, scipy, Pillow, fonttools and brotli.
# Requires Apple silicon, Xcode, OpenSSL 3+ and FFmpeg with libvpx and libx264.
# --captured reuses the current validated PNG and JPEG sequence.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p output
if [[ ${1:-} != --captured ]]; then
  python -B atlas.py
  python -B capture.py
fi
python -B typeplates.py
python -B score.py
swiftc -O Edit.swift -o output/edit
start=$(date +%s)
output/edit | ffmpeg -hide_banner -loglevel error -y -f rawvideo -pix_fmt bgra -s 1920x1080 \
  -r 30 -i - -vf 'scale=out_color_matrix=bt709:flags=lanczos,format=yuv420p,setsar=1' \
  -colorspace bt709 -color_primaries bt709 -color_trc bt709 -c:v libx264 -preset slow \
  -profile:v high -level:v 4.0 -refs 4 -g 60 -b:v 11000k -maxrate 11000k -bufsize 11000k \
  -x264-params 'nal-hrd=cbr:force-cfr=1' output/picture.mp4
cd output
for mix in pulse air; do
  name=shaar-app-preview-v2-20s
  # Calibrated for the native AAC encoder to average 256 kbps on each master.
  rate=245k
  if [[ $mix == air ]]; then name+=-alternate; rate=253k; fi
  ffmpeg -loglevel error -y -i picture.mp4 -i "$mix.wav" -map 0:v -map 1:a -c:v copy \
    -c:a aac -b:a "$rate" -ar 48000 -ac 2 -disposition:a:0 default -movflags +faststart "$name.mp4"
  ffprobe -v error -show_streams -show_format -of json "$name.mp4" >"$name.json"
done
echo "$(( $(date +%s) - start ))" > render-seconds.txt
ffmpeg -loglevel error -y -i shaar-app-preview-v2-20s.mp4 -vf "select=eq(n\,30)" -frames:v 1 poster.png
ffmpeg -loglevel error -y -i shaar-app-preview-v2-20s.mp4 \
  -vf "select=not(mod(n\,60)),scale=640:360,tile=2x5:padding=4:color=0x09241b" -frames:v 1 contact-sheet.png
cd .. && python -B verify.py
