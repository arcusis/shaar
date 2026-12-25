#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
# Mux the App Preview picture with each sound mix for review.
set -euo pipefail
cd "$(dirname "$0")/${1:-output}"
: "${SOUND_DIR:?Set SOUND_DIR to the shared sound directory}"
mkdir -p review
for variant in mix music-only; do
  source_track="$SOUND_DIR/preview-$variant.wav"
  if [[ $variant == mix && ${1:-output} == output-he ]]; then
    source_track=voice/preview-mix.wav
  fi
  if [[ -s "$source_track" ]]; then
    ffmpeg -v error -y -i v4-picture.mp4 -i "$source_track" -map 0:v -map 1:a \
      -c:v copy -c:a aac -b:a 256k -ar 48000 -ac 2 -af apad -t 30 -movflags +faststart \
      "review/preview-v4-$variant.mp4"
  elif [[ "$variant" == mix ]]; then
    cp v4-picture.mp4 review/preview-v4-silent.mp4
  fi
done
for frame in 86 199 307 505 680 804; do
  ffmpeg -v error -y -ss "$(awk -v n="$frame" 'BEGIN {printf "%.8f",n/30}')" \
    -i v4-picture.mp4 -frames:v 1 "review/frame-$frame.png"
done
