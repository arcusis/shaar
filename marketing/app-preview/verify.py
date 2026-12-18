# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Check both delivery streams, identical picture and exact poster selection."""

import json
import subprocess

from capture import check_origin, language, out
from poster import poster_frame


def ffmpeg(*args):
    return subprocess.check_output(["ffmpeg", "-v", "error", "-xerror", *args])


manifest = json.loads((out / f"{language}.json").read_text())
check_origin(manifest)
assert not manifest["extensions"]
prompt = (out / "prompt.txt").read_text()
assert (
    "שיתוף הדוח" if language == "he" else "Share report"
) in prompt and "#publish" in prompt
assert "Screenshot:" not in prompt and "localhost" not in prompt
assert (out / "before.png").read_bytes() != (out / "pinned.png").read_bytes()
hashes = []
for variant in ("", "-alternate"):
    path = out / f"shaar-app-preview-v4-30s{variant}.mp4"
    data = json.loads(
        subprocess.check_output(
            [
                "ffprobe",
                "-v",
                "error",
                "-show_streams",
                "-show_format",
                "-of",
                "json",
                path,
            ]
        )
    )
    v, a = data["streams"]
    assert "mp4" in data["format"]["format_name"].split(",")
    print(path, data["format"]["size"], v["bit_rate"], a["bit_rate"])
    assert int(data["format"]["size"]) < 500_000_000
    assert float(data["format"]["duration"]) == 30
    assert (v["codec_name"], v["profile"], v["level"]) == ("h264", "High", 40)
    assert (v["width"], v["height"], v["pix_fmt"]) == (1920, 1080, "yuv420p")
    assert v["field_order"] == "progressive" and v["sample_aspect_ratio"] == "1:1"
    assert v["avg_frame_rate"] == v["r_frame_rate"] == "30/1"
    assert v["nb_frames"] == "900" and 10000000 <= int(v["bit_rate"]) <= 12000000
    assert (a["codec_name"], a["channels"], a["channel_layout"]) == ("aac", 2, "stereo")
    assert a["sample_rate"] == "48000" and abs(int(a["bit_rate"]) - 256000) < 1000
    for stream in (v, a):
        assert stream["disposition"]["default"] == 1
        assert float(stream["duration"]) == 30 and float(stream["start_time"]) == 0
    ffmpeg("-i", path, "-f", "null", "-")
    hashes.append(ffmpeg("-i", path, "-map", "0:v", "-c", "copy", "-f", "hash", "-"))
assert (
    hashes[0]
    == hashes[1]
    == ffmpeg(
        "-i", out / "v4-picture.mp4", "-map", "0:v", "-c", "copy", "-f", "hash", "-"
    )
)
frames = ffmpeg("-i", path, "-an", "-f", "framemd5", "-").splitlines()
assert len({row.split(b",")[-1] for row in frames if row.startswith(b"0,")}) == 900
raw = ["-frames:v", "1", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"]
poster = ffmpeg("-i", out / "poster.png", *raw)
assert len(poster) == 1920 * 1080 * 3
frame = poster_frame()
assert poster == ffmpeg("-i", path, "-vf", rf"select=eq(n\,{frame})", *raw)
print(f"Verified 900 frames, identical video streams and frame {frame} poster.")
