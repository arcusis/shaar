<!-- This Source Code Form is subject to the terms of the Mozilla Public
     License, v. 2.0. If a copy of the MPL was not distributed with this
     file, You can obtain one at https://mozilla.org/MPL/2.0/. -->

# Shaar launch film

## Opening day · v5 · Gate A

Run from repository root on Apple silicon with Blender 5.3 on PATH,
Xcode, OpenSSL 3, rsvg-convert and an active Python 3.15 venv.

```sh
python -m pip install -r marketing/film/requirements.txt reportlab==5.1.3
bash marketing/film/v5/gate-a.sh
```

This writes the proposed shot timings and cues to
`/tmp/shaar-creative/film-cues.json` and builds eight independent Cycles
stills and a review book under `marketing/film/output/v5`. The initial
build fetches site fonts and the pinned browser engine. The verification
host uses disposable profiles and an isolated HTTPS fixture. Rerun
`python -B capture.py --v5` from marketing/film to refresh native captures
after changing fixtures. The account error and Huddle inset are staged.
The sound team owns all audio. Gate A stops before animation.

## Archived v4

On an Apple silicon Mac, run from repository root.

```sh
bash marketing/film/build.sh
```

Requires Xcode, Metal, Python 3.15 with venv, rsvg-convert, OpenSSL 3, curl and FFmpeg
with libvpx, libx264 and AAC. First build fetches the pinned browser engine
and the website's Cabinet Grotesk, Switzer and Geist Mono fonts. The build
uses an active virtual environment or creates one in output/cache.

An uncached build uses paid generation. Export GEMINI_API_KEY first.
voice.py requests one Charon performance per missing journey-Charon WAV.
Run python voice.py --audition from this directory for the opening and
logo lines with four male voices. The approved brand-02 and brand-11
files take precedence over raw takes. Run python brand.py only with
the two original pickup WAVs to reuse the same two-syllable reading
at the reveal and close. music.py requests a Lyria performance
using music.txt if output/cache/dawn.mp3 is absent. Keep output/cache
and output/captures to reproduce the reviewed performances and UI.
After changing a line, move its cached file out before regenerating.
Review all new audio for spoken directions, pronunciation and timing.
The score edit assumes the reviewed downbeats at 16.20 and 64.13 seconds.
Retiming is necessary if a new performance moves those hits.

## Picture

The opening follows a stream of tabs and repeated sign-ins into the
website gateway. Personal and Work become Home and Research. Following
one eclipse page through a split view and Inspector connects the story
to a design task. The camera returns through the same gate.

atlas.py draws the Orbit astronomy pages. capture.py edits only an
ignored Git archive. Sequence.swift seeds two disposable profiles and
drives real Spaces, split panes, site controls and the Inspector picker.
Viewport.swift captures each selected surface before restoring focus
inside the hidden window. It compensates for 1× Chromium by doubling
the viewport except in Inspector, where resizing would change the
selected geometry. Native chrome is captured at 2×. The probe refuses
visible windows or application activation. Only the disposable browser
uses the temporary HTTPS fixture at orbit.shaar.arcusis.com.

plates.py prepares native images and concept art. Profile chips, glass
symbols, the example Orbit extension and the generic prompt are editorial
illustrations. The scope links use the production ExtensionScopeControl
in two staged states. No extension is installed. The prompt illustrates
a user pasting a shortened excerpt and adding a request. No clipboard
or chat service is used. Global sign-in applies to compatible extensions
using shared chrome.storage in regular profiles. This film promotes the
direct Mac release. Do not use it as an App Store preview.

edit.json names the beats. render.swift maps both cuts to the Metal
camera in scene.metal. score.py fits the orchestral recording, adds
synthesized hits and ducks under the narrator. build.sh writes a 72-second
narrated UHD master, music alternate, narrated 1080p copy, 30-second
narrated portrait edit, poster and one-second sheets under output/.

## Verification

From marketing/film in the build venv, run python -B verify.py.
It checks streams, fully decodes all four files, measures movement at
the story beats and saves native-size midpoint frames to output/proof.
Inspect the frames and sheets, listen to each mix, transcribe both
narrated cuts and check the words against narration-v4.json before delivery.
