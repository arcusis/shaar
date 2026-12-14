# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Decode the exports and save native-size proof frames for visual inspection."""

import json
import subprocess
from pathlib import Path

from PIL import Image

out = Path("output")
edit = json.loads(Path("edit.json").read_text())
proof = out / "proof"
proof.mkdir(exist_ok=True)


def check(name, w, h, duration):
    file = out / f"shaar-{name}.mp4"
    streams = json.loads(
        subprocess.check_output(
            ["ffprobe", "-v", "error", "-show_streams", "-of", "json", file]
        )
    )["streams"]
    video, audio = streams
    assert (video["width"], video["height"], video["profile"]) == (w, h, "High")
    assert (video["codec_name"], video["r_frame_rate"]) == ("h264", "30/1")
    assert int(video["nb_frames"]) == duration * 30
    assert float(video["duration"]) == float(audio["duration"]) == duration
    assert (audio["codec_name"], audio["channels"], audio["sample_rate"]) == (
        "aac",
        2,
        "48000",
    )
    shots = edit["social" if h > w else "film"]
    if w == 3840 and name != "film-60s-music" or h > w:
        midpoints = [
            (a[0] + b[0]) * 15 for a, b in zip(shots, shots[1:] + [[duration]])
        ]
        select = "+".join(f"eq(n\\,{n})" for n in midpoints)
        subprocess.run(
            [
                "ffmpeg",
                "-y",
                "-v",
                "error",
                "-xerror",
                "-i",
                file,
                "-vf",
                f"select={select}",
                "-fps_mode",
                "vfr",
                proof / f"{name}-%02d.png",
            ],
            check=True,
        )
        for i, shot in enumerate(shots, 1):
            with Image.open(proof / f"{name}-{i:02d}.png") as image:
                assert image.size == (w, h)
            print(i, shot[0], shot[1])
    subprocess.run(
        ["ffmpeg", "-v", "error", "-xerror", "-i", file, "-f", "null", "-"], check=True
    )
    print(name, "seconds per shot", int(video["nb_frames"]) / 30 / len(shots))


check("film-60s", 3840, 2160, 60)
check("film-60s-music", 3840, 2160, 60)
check("film-60s-1080p", 1920, 1080, 60)
check("social-30s", 1080, 1920, 30)


def measure_cuts():
    """Compare picture change on each edit with nearby in-shot motion."""
    import numpy as np

    raw = subprocess.check_output(
        [
            "ffmpeg",
            "-v",
            "error",
            "-i",
            out / "shaar-film-60s.mp4",
            "-vf",
            "scale=160:90:flags=area",
            "-pix_fmt",
            "rgb24",
            "-f",
            "rawvideo",
            "-",
        ]
    )
    frames = np.frombuffer(raw, dtype=np.uint8).reshape(1800, -1)
    diff = np.abs(np.diff(frames.astype(np.int16), axis=0)).mean(axis=1)
    for shot in edit["film"][1:]:
        index = shot[0] * 30 - 1
        motion = np.median(diff[index - 10 : index])
        print(
            f"{shot[0]:2d}s  {shot[1]:15}  cut {diff[index]:.2f}  preceding motion {motion:.2f}"
        )


measure_cuts()
