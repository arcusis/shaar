<!-- This Source Code Form is subject to the terms of the Mozilla Public
     License, v. 2.0. If a copy of the MPL was not distributed with this
     file, You can obtain one at https://mozilla.org/MPL/2.0/. -->

# Shaar launch film

From repository root on a Metal Mac, run this command.

```sh
bash marketing/film/build.sh
```

Requires Swift command line tools, Python 3.15 with venv, rsvg-convert and
FFmpeg with libx264 and AAC. The build uses an active virtual environment
or creates one inside the ignored output cache. It fetches the site's
Cabinet Grotesk, Switzer and Geist Mono fonts on first use.

For the spoken alternate, export GEMINI_API_KEY in the shell before the
first build. A missing output/cache/Algieba-line.wav triggers a paid
Gemini speech request for the tagline only. A cached mono 16-bit WAV
avoids that call. Keep the original take and cached fonts for exact reuse.
Generated performances can differ. Review each new take for wording,
timing and spoken directions. AUDITION_ALL=1 with python voice.py also
generates the other two auditions.

## Picture and sound

- plates.py converts the master SVG and crops existing website captures.
  The two sidebars compare writing directions. Native player controls
  overlay the moving landscape. The toolbar icons and profile rows are
  separate detail shots composited together.
- render.swift defines two edits at 30 fps. scene.metal projects the
  website meadow and gateway over procedural hills and renders the
  typography, product planes, lighting and poster offscreen.
- score.py synthesizes a stereo 120 BPM score at 48 kHz with two
  arrangements. The voice enters at 55 seconds in the alternate.
- build.sh exports H.264 High MP4 files, a dedicated PNG poster and
  contact sheets sampled every two seconds under output/. The 30-second
  portrait edit condenses privacy to site controls. The Global Extensions
  chapter is for the direct download release. Keep these cuts out of
  Mac App Store previews.

For a quick picture check after building, pass preview to
output/cache/render and pipe raw RGBA frames to FFmpeg at one frame
per second. Add social for 1080 × 1920 instead of 1920 × 1080.
