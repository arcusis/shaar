#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

set -euo pipefail
cd "$(dirname "$0")"
mkdir -p output/cache
if [[ -z "${VIRTUAL_ENV:-}" ]]; then
    python3 -m venv output/cache/.venv
    # shellcheck source=/dev/null
    source output/cache/.venv/bin/activate
fi
python -m pip install -q -r requirements.txt
python plates.py
swiftc -O render.swift -o output/cache/render
if [[ ! -s output/cache/Algieba-line.wav ]]; then
    python voice.py
fi
python score.py

main=output/shaar-film-60s
social=output/shaar-social-30s
audio=(-c:a aac -b:a 256k -ar 48000 -movflags +faststart)
encode() {
    output/cache/render "$1" | ffmpeg -v error -y -f rawvideo -pixel_format rgba \
        -video_size "$2" -framerate 30 -i - -i "output/cache/$3.wav" \
        -vf scale=out_color_matrix=bt709,format=yuv420p -colorspace bt709 \
        -color_trc bt709 -color_primaries bt709 -c:v libx264 -profile:v high \
        -preset fast -crf 15 "${audio[@]}" "$4.mp4"
}
encode film 1920x1080 60 "$main"
ffmpeg -v error -y -i "$main.mp4" -i output/cache/voice.wav -map 0:v -map 1:a \
    -c:v copy "${audio[@]}" "$main-voice.mp4"
encode social 1080x1920 30 "$social"
output/cache/render poster | ffmpeg -v error -y -f rawvideo -pixel_format rgba \
    -video_size 1920x1080 -i - -frames:v 1 -pix_fmt rgb24 output/shaar-poster.png

sheet() {
    ffmpeg -v error -y -i "$1.mp4" -vf "select=eq(mod(n\,60)\,50),scale=$2,tile=$3" \
        -frames:v 1 "$1-sheet.png"
}
sheet "$main" 384:216 5x6
sheet "$main-voice" 384:216 5x6
sheet "$social" 216:384 5x3
