<!-- This Source Code Form is subject to the terms of the Mozilla Public
     License, v. 2.0. If a copy of the MPL was not distributed with this
     file, You can obtain one at https://mozilla.org/MPL/2.0/. -->

# Shaar launch film

## Opening day · v5

Use Apple silicon with Blender 5.3 on PATH, Xcode, FFmpeg, ImageMagick,
OpenSSL 3, rsvg-convert and an active Python 3.15 virtual environment.
Run from repository root. Gate A writes the shared sound cues and eight
Cycles studies. The first build fetches brand fonts and the pinned engine.

```sh
python -m pip install -r marketing/film/requirements.txt
bash marketing/film/v5/gate-a.sh
bash marketing/film/v5/final.sh
```

The sound team supplies film-mix.wav, film-music-only.wav and a matching
REPORT.md in the sound session directory (`SHAAR_SOUND_SESSION`, the same directory as `SESSION` in `marketing/sound`; its parent holds `film-cues.json`). Check the gateway still and
five seconds of continuous footage in `marketing/film/output/v5/quality-check`
before continuing.

```sh
bash marketing/film/v5/final.sh --finish
```

The headless verification host samples disposable profiles at 2× with a
loopback HTTPS fixture. Record recovery before the Mini sequence to keep
the two sessions independent. Accounts, extension content and framework
labels are staged. The call crosses two physical displays in Blender.
The screen pass uses Standard at fixed exposure over the AgX environment.
Cycles uses Metal for every final scene. Existing takes and PNG frames are
reused on restart. Move stale output/v5 caches aside before changing inputs.

The finish step renders missing frames serially, validates the master and
copies it to `SHAAR_FILM_PUBLISH_DIR`, when set, before encoding the extras.
Review delivery files, full-size luma CSVs and 4 fps sheets in output/v5.
Check every shot and write delivery/REPORT.md before running
`python -B v5/deliver.py --publish` from marketing/film. This copies the
verified package into output and, when set, `SHAAR_FILM_PUBLISH_DIR`.
For the archived EEVEE review path, use v5/preview2.sh after Gate A.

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
