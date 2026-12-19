# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
"""A continuous five seconds from the locked timeline, with sample-accurate audio."""

import shutil
import subprocess

from audit import audit
from deliver import ff, out, root, sound, video

first = 284
target = out / "quality-check"
target.mkdir(exist_ok=True)
movie = target / "Shaar-quality.mp4"
subprocess.run(
    ff
    + [
        "-framerate",
        "30",
        "-start_number",
        str(first),
        "-i",
        str(root / "f%04d.png"),
        "-i",
        str(sound / "film-mix.wav"),
        "-af",
        f"atrim=start_sample={first * 1600}:end_sample={(first + 150) * 1600},asetpts=PTS-STARTPTS",
        "-t",
        "5",
    ]
    + video
    + ["-c:a", "aac", "-b:a", "320k", "-movflags", "+faststart", str(movie)],
    check=True,
)
shutil.copyfile(out / "meadow-hero.png", target / "Shaar-quality.png")
subprocess.run(
    ff
    + [
        "-i",
        str(movie),
        "-vf",
        "fps=4,scale=300:-1,tile=4x5:padding=3",
        "-frames:v",
        "1",
        str(out / "quality-scan.png"),
    ],
    check=True,
)
if audit(movie, out / "quality-scan.csv", 150):
    raise SystemExit(1)
