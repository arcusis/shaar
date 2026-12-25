# Mac App Store preview

Maintainer tools for the App Store preview video. The sound masters they need
are not in this repository, so a clone alone cannot make the final video.

Run from this directory in a Python virtual environment with the packages in
`../sound/requirements.txt`.
Set `SOUND_DIR` to the directory containing both preview sound masters.
The hidden App Store probe uses Apple silicon, Xcode, OpenSSL 3 and FFmpeg
with libvpx and libx264.

`Typeset.swift` draws the type plates and the shared screen of the review call
with Core Text and Core Graphics.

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
music only. For English, omit the locale flags and use the
sound masters as they are.
