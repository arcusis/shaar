# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
"""Assemble the review export, then inspect the encoded delivery and movie textures."""

import os
import json
import subprocess
from pathlib import Path

import numpy as np

out = Path("output/v5")
root = out / "preview2"
destination = out / "Shaar-film-v5-preview2.mp4"
music = Path(os.environ["SHAAR_SOUND_SESSION"]) / "film-mix.wav"


def frame(f):
    return root / f"f{f:04d}.png"


def check_texture(first, stop, folder=out):
    movie = folder / f"reel{first}.mp4"
    raw = subprocess.check_output(
        [
            "ffmpeg",
            "-v",
            "error",
            "-i",
            movie,
            "-vf",
            "scale=320:180",
            "-pix_fmt",
            "gray",
            "-f",
            "rawvideo",
            "-",
        ]
    )
    frames = np.frombuffer(raw, dtype=np.uint8).reshape((-1, 180, 320))
    assert len(frames) == stop - first
    samples = frames[7::15].astype("int16")
    # Check actual screen, excluding any change from the 3D camera.
    masks = np.abs(np.diff(samples, axis=0)) > 20
    changed = (masks[1:] | masks[:-1]).sum(axis=(1, 2))
    print(
        movie,
        "least motion in three consecutive 2fps samples",
        int(changed.min()),
        "at",
        first + 7 + int(changed.argmin()) * 15,
    )
    assert min(changed) > 40


def assemble():
    for f in range(2109, 2152):
        if not frame(f).exists():
            frame(f).hardlink_to(frame(max(352, 393 - (f - 2109))))
    missing = [f for f in range(2250) if not frame(f).is_file()]
    if missing:
        raise ValueError(f"Missing {len(missing)} frames beginning at {missing[0]}")
    for span in [(394, 984), (984, 1308), (1392, 2109)]:
        check_texture(*span)
    subprocess.run(
        [
            "ffmpeg",
            "-y",
            "-v",
            "error",
            "-xerror",
            "-framerate",
            "30",
            "-start_number",
            "0",
            "-i",
            str(root / "f%04d.png"),
            "-i",
            str(music),
            "-c:v",
            "libx264",
            "-preset",
            "veryfast",
            "-crf",
            "15",
            "-pix_fmt",
            "yuv420p",
            "-vf",
            "scale=out_color_matrix=bt709",
            "-color_primaries",
            "bt709",
            "-color_trc",
            "bt709",
            "-colorspace",
            "bt709",
            "-c:a",
            "aac",
            "-b:a",
            "320k",
            "-movflags",
            "+faststart",
            str(destination),
        ],
        check=True,
    )
    streams = json.loads(
        subprocess.check_output(
            ["ffprobe", "-v", "error", "-show_streams", "-of", "json", str(destination)]
        )
    )["streams"]
    video, audio = streams
    assert (
        video["width"],
        video["height"],
        video["nb_frames"],
        video["avg_frame_rate"],
    ) == (1920, 1080, "2250", "30/1")
    assert audio["sample_rate"] == "48000" and audio["channels"] == 2
    assert all(abs(float(stream["duration"]) - 75) < 0.001 for stream in streams)
    subprocess.run(
        [
            "ffmpeg",
            "-v",
            "error",
            "-xerror",
            "-y",
            "-i",
            str(destination),
            "-an",
            "-vf",
            "fps=2,scale=240:135,tile=5x5:padding=2",
            "-q:v",
            "2",
            str(out / "sheet-%02d.jpg"),
            "-map",
            "0:a",
            "-f",
            "null",
            "-",
        ],
        check=True,
    )
    print("2250 frames, 1080p30, 48kHz stereo, 75.000 seconds")


if __name__ == "__main__":
    assemble()
