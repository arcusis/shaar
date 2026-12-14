# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Conform reviewed Hebrew takes to the approved 30-second music master."""

import hashlib
import json
import subprocess
import sys
from pathlib import Path

import numpy as np
import soundfile as sf
from hebrew_voice import cues, root, words
from scipy import ndimage

# The shared mixer and its design module live alongside the preview pipeline.
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "sound"))
from mix import R, band, envelope, level, master, meter, read

bed = Path(sys.argv[1]) / "preview-music-only.wav"
assert (
    hashlib.sha256(bed.read_bytes()).hexdigest()
    == "cd54b3256dfbb9e4c655bf483e43475fc1b1c3ed9de7930f623030a16eb24fbe"
)
music = read(bed)
assert music.shape == (30 * R, 2)
speech = np.zeros_like(music)
for i, (start, line) in enumerate(cues):
    take = root / f"{i:02}.wav"
    receipt = json.loads(take.with_suffix(".json").read_text())
    if words(receipt["text"]) != words(line) or receipt["issues"]:
        raise ValueError(f"Review line {i}: {receipt}")
    clip = read(take)
    if line == "שער.":
        if receipt["phonetic"].strip(" .") != "sha-AR":
            raise ValueError("Review brand stress before mixing")
        # Join the two recorded syllables across the quiet interval.
        if len(clip) < R or abs(clip[round(0.44 * R) : round(0.52 * R)]).max() > 0.012:
            raise ValueError("Review the new take and adjust the brand edit")
        first = clip[: round(0.39 * R)].copy()
        first[-960:] *= np.linspace(1, 0, 960)[:, None]
        last = clip[round(0.55 * R) :].copy()
        last[:240] *= np.linspace(0, 1, 240)[:, None]
        # Keep the final resh audible over the closing music accent.
        last *= level(
            np.interp(
                np.arange(len(last)) / R, [0.26, 0.35, 0.65, 0.76], [0, 11, 11, 0]
            )
        )[:, None]
        clip = np.concatenate([first, last])
    active = np.flatnonzero(abs(clip[:, 0]) > level(-54))
    clip = clip[max(0, active[0] - 2400) : active[-1] + 3600]
    offset = round(start * R)
    end = cues[i + 1][0] if i + 1 < len(cues) else 30
    available = round((end - 0.1) * R) - offset
    if len(clip) > available:
        tempo = len(clip) / (available - 1200)
        if tempo > 1.17:
            raise ValueError(f"Line {i} needs a shorter take ({tempo:.2f}x)")
        data = subprocess.check_output(
            [
                "ffmpeg",
                "-v",
                "error",
                "-f",
                "f32le",
                "-ar",
                str(R),
                "-ac",
                "1",
                "-i",
                "-",
                "-af",
                f"atempo={tempo}",
                "-f",
                "f32le",
                "-",
            ],
            input=clip.astype("<f4").tobytes(),
        )
        clip = np.frombuffer(data, "<f4")[:, None]
    assert len(clip) <= available
    x = band(clip, 74, 11000)
    x *= level(-18 - meter.integrated_loudness(x))
    hiss = band(x, 5100, 10400)
    x -= hiss * np.clip((envelope(hiss, 0.017, 0.012) - 0.045) * 5, 0, 0.56)
    x[:480] *= np.linspace(0, 1, 480)[:, None]
    x[-1440:] *= np.linspace(1, 0, 1440)[:, None]
    speech[offset : offset + len(x)] = x
    print(i, start, round(start + len(x) / R, 3))

duck = ndimage.uniform_filter1d(
    np.clip(envelope(speech, 0.36, 0.15) * 9, 0, 1), round(R * 0.18), axis=0
)
music *= level(
    np.interp(np.arange(len(music)) / R, [28.12, 28.32, 29.5, 29.9], [0, -7, -7, 0])
)[:, None]
mix = master(speech + music * level(-6 - 3 * duck), -13.93)
sf.write(root / "preview-mix.wav", mix, R, subtype="PCM_24")
