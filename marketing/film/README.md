<!-- This Source Code Form is subject to the terms of the Mozilla Public
     License, v. 2.0. If a copy of the MPL was not distributed with this
     file, You can obtain one at https://mozilla.org/MPL/2.0/. -->

# Shaar launch film

On an Apple silicon Mac, run from repository root.

```sh
bash marketing/film/build.sh
```

Requires Xcode, Metal, Python 3.15 with venv, rsvg-convert, OpenSSL 3, curl and FFmpeg
with libvpx, libx264 and AAC. First build fetches the pinned browser engine
and the website's Cabinet Grotesk, Switzer and Geist Mono fonts. The build
uses an active virtual environment or creates one in output/cache.

Export GEMINI_API_KEY before an uncached build. Missing take-Sulafat WAV
files trigger paid Gemini speech requests, one per missing line. Generated
performances vary. Preserve output/cache and output/captures for the same
takes, fonts and history date. Review the transcription and
listen after regenerating any voice. Remove the corresponding cached take
when changing a line in narration.json. Run python voice.py --audition
from this directory in the venv to audition other voices on the second line.

## Picture

The bilingual astronomy fixture and hidden probe adapt the app-preview
pipeline. atlas.py draws the eclipse and star field, authors English and
Hebrew pages and encodes the transit. capture.py edits only an ignored
Git archive. Sequence.swift seeds disposable profiles, selects real tabs
and captures production UI. Viewport.swift doubles Chromium dimensions
when it reports 1×, restores the native window and requires a 2× bitmap.
The verification app refuses visible or active windows. Only the disposable
browser uses the local HTTPS fixture at orbit.shaar.arcusis.com. Its
temporary certificate is pinned in the probe process. The fixture never
forwards requests. A stale capture origin triggers a fresh capture.

plates.py isolates complete controls and applies selective focus behind
Nativ. The HTTPS warning comes from the repository's native screenshot.
Picture in Picture combines real player controls with decoded eclipse
frames. No desktop capture or external browsing session is used.

edit.json gives cut times in seconds. render.swift and scene.metal render
the website gateway, procedural hills, camera movement and type offscreen.
score.py synthesizes the 120 BPM score, places the voice cues and ducks
the music. build.sh exports the narrated UHD master, music-only UHD cut,
narrated 1080p copy, vertical 30-second music edit, poster and one-second
sheets in output/.

## Verification

From marketing/film in the build venv, run python verify.py. It checks
stream specifications, fully decodes every export and writes a native-size
midpoint PNG per shot to output/proof. Review those frames and the sheets
for clipped controls, unwanted data and legibility. Check regenerated voice
against narration.json. Only reviewed exports belong in distribution.
