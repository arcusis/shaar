#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
# Join the finished App Preview picture with its two 30-second sound masters. Mux only.
set -euo pipefail
cd "$(dirname "$0")"
# shellcheck source=marketing/locale.sh
source ../locale.sh
: "${SOUND_DIR:?Set SOUND_DIR to the shared sound directory}"
# Other mixes share these file names, so check both masters by hash before writing.
(
  cd "$SOUND_DIR"
  shasum -a 256 -c <<'SHA256'
4890a7b52f52efe874d4694a8504f8216dbdd5d8429af75d42a0160081a35fcb  preview-mix.wav
cd54b3256dfbb9e4c655bf483e43475fc1b1c3ed9de7930f623030a16eb24fbe  preview-music-only.wav
SHA256
)
start=$(date +%s)
name="$out"/shaar-app-preview-v4-30s
for mix in mix music-only; do
  file=$name
  # FFmpeg native AAC averages 256 kbps on these two tracks at these settings.
  rate=245415
  if [[ $mix == music-only ]]; then file+=-alternate; rate=251272; fi
  track="$SOUND_DIR/preview-$mix.wav"
  if [[ $mix == mix && $SHAAR_MARKETING_LOCALE == he ]]; then
    track="$out/voice/preview-mix.wav"
    rate=253250
  fi
  ffmpeg -v error -y -i "$out"/v4-picture.mp4 -i "$track" \
    -map 0:v -map 1:a -c:v copy -c:a aac -b:a "$rate" -ar 48000 -ac 2 \
    -disposition:a:0 default -movflags +faststart "$file.mp4"
  ffprobe -v error -show_streams -show_format -of json "$file.mp4" > "$file.json"
done
echo "$(( $(date +%s) - start ))" > "$out"/v4-mux-seconds.txt
# App Store Connect shows the listing's frame time code as the poster; export the same frame.
poster_frame=$(python -B poster.py)
ffmpeg -v error -y -i "$name.mp4" -vf "select=eq(n\,$poster_frame)" -frames:v 1 "$out"/poster.png
ffmpeg -v error -y -i "$name.mp4" \
  -vf "select=eq(mod(n\,60)\,24)+eq(n\,105)+eq(n\,225)+eq(n\,345)+eq(n\,405)+eq(n\,641),scale=560:315,tile=4x5:padding=4:color=0x09241b" \
  -frames:v 1 "$out"/contact-sheet.png
python -B verify.py
