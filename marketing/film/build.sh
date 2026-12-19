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
if ! python -B capture.py --check-cache; then
    python -B atlas.py
    python -B capture.py
fi
python plates.py
swiftc -O render.swift -o output/cache/render

main=output/shaar-film-72s
social=output/shaar-social-30s
audio=(-c:a aac -b:a 256k -ar 48000 -movflags +faststart)
video=(-colorspace bt709 -color_trc bt709 -color_primaries bt709 -c:v libx264 -profile:v high -preset fast -crf 15)
picture() {
    output/cache/render "$1" | ffmpeg -v error -y -f rawvideo -pixel_format rgba \
        -video_size "$2" -framerate 30 -i - \
        -vf scale=out_color_matrix=bt709,format=yuv420p "${video[@]}" "output/cache/$1.mp4"
}
picture film 3840x2160
picture social 1080x1920

# Keep the 4K negative independent of score and narration revisions.
if [[ -f output/cache/pickup-intro.wav && -f output/cache/pickup-end.wav ]]; then
    python brand.py
fi
python voice.py
python score.py
finish() {
    ffmpeg -v error -y -i "output/cache/$1.mp4" -i "output/cache/$2.wav" \
        -map 0:v -map 1:a -c:v copy "${audio[@]}" "$3.mp4"
}
finish film voice "$main"
finish film 72 "$main-music"
ffmpeg -v error -y -i "$main.mp4" -vf scale=1920:1080:flags=lanczos \
    "${video[@]}" -c:a copy -movflags +faststart "$main-1080p.mp4"
finish social short "$social"
output/cache/render poster | ffmpeg -v error -y -f rawvideo -pixel_format rgba \
    -video_size 3840x2160 -i - -frames:v 1 -pix_fmt rgb24 output/shaar-poster.png

sheet() {
    ffmpeg -v error -y -i "$1.mp4" -vf "select=eq(mod(n\,30)\,15),scale=$2,tile=$3" \
        -frames:v 1 "$1-sheet.png"
}
sheet "$main" 480:270 6x12
sheet "$main-music" 480:270 6x12
sheet "$main-1080p" 480:270 6x12
sheet "$social" 270:480 5x6
