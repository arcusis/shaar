# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Check delivered WAVs independently of the mixer's loudness meter."""

import json
import subprocess
import sys
from pathlib import Path

import numpy as np
import soundfile as sf


def check(path, duration, master):
    info = sf.info(path)
    assert (info.channels, info.samplerate, info.subtype, info.frames) == (
        2,
        48000,
        "PCM_24",
        duration * 48000,
    ), path
    x, _ = sf.read(path, dtype="float32")
    assert 0 < np.max(abs(x)) < 1, path
    if not master:
        return
    result = subprocess.run(
        [
            "ffmpeg",
            "-nostats",
            "-i",
            str(path),
            "-af",
            "loudnorm=I=-14:TP=-1:print_format=json",
            "-f",
            "null",
            "-",
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    stats, _ = json.JSONDecoder().raw_decode(result.stderr[result.stderr.rindex("{") :])
    print(path.name, info.frames, stats["input_i"], "LUFS", stats["input_tp"], "dBTP")
    assert abs(float(stats["input_i"]) + 14) <= 0.1 and float(stats["input_tp"]) <= -1
    if path.name == "film-music-only.wav":
        for start, end in ((9.18, 295 / 30), (19.38, 605 / 30)):
            assert not x[round(start * 48000) : round(end * 48000)].any()


if __name__ == "__main__":
    root = Path(sys.argv[1])
    for name, duration in [("film", 75), ("preview", 30)]:
        for suffix in ("mix", "music-only"):
            check(root / f"{name}-{suffix}.wav", duration, True)
        for stem in ("design", "impacts", "strings", "motif", "pulse", "voice"):
            if stem == "voice" and name == "preview":
                continue
            check(root / "stems" / f"{name}-{stem}.wav", duration, False)
