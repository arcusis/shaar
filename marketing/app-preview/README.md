# Mac App Store preview

Run from this directory in a Python virtual environment with Pillow (including
libraqm), fonttools, brotli and the packages in `../sound/requirements.txt`.
Set `SOUND_DIR` to the directory containing both approved preview masters.
The hidden App Store probe uses Apple silicon, Xcode, OpenSSL 3 and FFmpeg
with libvpx and libx264.

Pillow wheels load FriBiDi for libraqm at run time. With Homebrew, set
`DYLD_FALLBACK_LIBRARY_PATH=/opt/homebrew/lib` if `PIL.features.check("raqm")`
is false. macOS drops `DYLD_*` variables when it starts the system `/bin/bash`,
so for Hebrew run the Python steps of `render.sh` directly or from a Bash that
is not in `/bin`. `atlas.py` and `typeplates.py` refuse Hebrew without libraqm.

Run `bash render.sh --locale he` for Hebrew picture. Use `--captured` after
the locale option to reuse a reviewed capture. The two locales have separate
output directories. The Hebrew typography uses [Heebo under the SIL Open
Font License](https://github.com/google/fonts/blob/main/ofl/heebo/OFL.txt).
The English Orbit pages and type plates use the committed Arcusis Sans file at
`../../website/fonts/ArcusisSans.woff2`; no font is fetched from the live site.
The caption and Orbit strings live in `he.json`.

With GEMINI_API_KEY set, `python -B hebrew_voice.py` makes paid Gemini TTS
and blind transcription calls for missing takes. Review every transcript,
phonetic rendering and issue in `output-he/voice`. Check the final name for
two syllables with stress on the second. To replace a take, move its WAV and
JSON aside and pass its zero-based index to the same script. Keep all audio
and receipts outside version control.

Run `python -B hebrew_mix.py "$SOUND_DIR"` after review, then
`bash deliver.sh --locale he`. Inspect the contact sheet and poster in
`output-he/`. The main MP4 carries Hebrew narration. The alternate has
music only. For the approved English workflow omit the locale flags and
use the shared masters directly.
