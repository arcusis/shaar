# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
"""Encode locked pictures, check decoded masters and generate review sheets."""

import os
import hashlib
import json
import shutil
import subprocess
import sys
import time
import wave
from pathlib import Path

from audit import audit
from check_preview import check_texture
from PIL import Image
from social import cues, frames, out, portrait

sound = Path(os.environ["SHAAR_SOUND_SESSION"])
root = out / "quality"
dest = out / "delivery"
dest.mkdir(exist_ok=True)
film = "shaar-film-75s"
music = film + "-music"
short = "shaar-social-30s-v5"
poster = "shaar-poster-v5.png"
audio = {
    film: "film-mix.wav",
    music: "film-music-only.wav",
    short: (out / "social-cut.wav").resolve(),
}
ff = ["ffmpeg", "-nostdin", "-v", "error", "-y", "-xerror"]
video = [
    "-c:v",
    "libx264",
    "-profile:v",
    "high",
    "-preset",
    "fast",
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
]


def sha(path):
    with path.open("rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def source(f):
    return root / f"f{f:04d}.png"


def check_sound():
    receipt = (sound / "REPORT.md").read_text()
    for path in (out / "film-cues.json", sound / audio[film], sound / audio[music]):
        assert sha(path) in receipt, f"Sound lock changed for {path}"
    with (
        wave.open(str(sound / audio[film])) as full,
        wave.open(str(sound / audio[short]), "wb") as cut,
    ):
        cut.setparams(full.getparams())
        for start, stop in cues["vertical_source_frames"]:
            full.setpos(start * 1600)
            n = (stop - start) * 1600
            cut.writeframesraw(full.readframes(n))
        assert cut.tell() == cut.getnframes() == 1440000


def encode(name):
    inputs = ["-framerate", "30", "-start_number", "0", "-i", str(root / "f%04d.png")]
    if name == music:
        inputs = ["-i", str(dest / (film + ".mp4"))]
    if name == short:
        inputs = [
            "-f",
            "rawvideo",
            "-pix_fmt",
            "rgb24",
            "-s",
            "1080x1920",
            "-r",
            "30",
            "-i",
            "pipe:0",
        ]
    cmd = (
        ff + inputs + ["-i", str(sound / audio[name]), "-map", "0:v:0", "-map", "1:a:0"]
    )
    cmd += ["-c:v", "copy"] if name == music else video
    cmd += [
        "-c:a",
        "aac",
        "-b:a",
        "320k",
        "-movflags",
        "+faststart",
        str(dest / (name + ".mp4")),
    ]
    if name != short:
        subprocess.run(cmd, check=True)
        return
    with subprocess.Popen(cmd, stdin=subprocess.PIPE) as encoder:
        for f in frames:
            with Image.open(source(f)) as shot:
                im = portrait(f, shot.convert("RGB"))
                assert im.size == (1080, 1920)
                encoder.stdin.write(im.tobytes())
        encoder.stdin.close()
        if encoder.wait():
            raise RuntimeError("Portrait encode failed")


def inspect(name, master_only=False):
    path = dest / (name + ".mp4")
    info = json.loads(
        subprocess.check_output(
            ["ffprobe", "-v", "error", "-show_streams", "-of", "json", str(path)]
        )
    )
    v, a = info["streams"]
    w, h, n = (1080, 1920, 900) if name == short else (1920, 1080, 2250)
    assert (v["width"], v["height"], v["nb_frames"], v["avg_frame_rate"]) == (
        w,
        h,
        str(n),
        "30/1",
    )
    assert (
        v["profile"] == "High"
        and v["pix_fmt"] == "yuv420p"
        and a["codec_name"] == "aac"
    )
    assert a["channels"] == 2 and a["sample_rate"] == "48000"
    assert all(abs(float(s["duration"]) - n / 30) < 0.001 for s in (a, v))
    if master_only:
        if audit(path, out / (name + ".csv"), n):
            raise RuntimeError(f"Review spikes in {name}")
        return
    subprocess.run(ff + ["-i", str(path), "-f", "null", "-"], check=True)
    tile = "6x5" if name == short else "5x15"
    width = 216 if name == short else 352
    subprocess.run(
        ff
        + [
            "-i",
            str(path),
            "-an",
            "-vf",
            f"fps=1,scale={width}:-1,tile={tile}:padding=3:color=0x09241b",
            "-frames:v",
            "1",
            str(dest / (name + "-sheet.png")),
        ],
        check=True,
    )
    if name == film:
        subprocess.run(
            ff
            + [
                "-i",
                str(path),
                "-an",
                "-vf",
                "fps=4,scale=240:135,tile=5x5:padding=2",
                "-q:v",
                "2",
                str(out / "cycles-sheet-%02d.jpg"),
            ],
            check=True,
        )
    if name == short:
        subprocess.run(
            ff
            + [
                "-i",
                str(path),
                "-an",
                "-vf",
                "fps=4,scale=162:288,tile=6x5:padding=2",
                "-q:v",
                "2",
                str(out / "social-sheet-%02d.jpg"),
            ],
            check=True,
        )
    if audit(path, out / (name + ".csv"), n):
        raise RuntimeError(f"Review spikes in {name}")
    print("Verified", path, n, "frames", sha(path), flush=True)


def build(master_only=False, resume=False):
    check_sound()
    for f in range(2109, 2152):
        if not source(f).exists():
            shutil.copyfile(source(max(352, 393 - (f - 2109))), source(f))
    for i in range(2250):
        if not source(i).exists():
            raise RuntimeError(f"Missing frame {i}")
    if master_only:
        encode(film)
        inspect(film, master_only=True)
        path = dest / (film + ".mp4")
        folder = publish_folder()
        if folder is None:
            print("Master verified", sha(path), flush=True)
            return
        pending = folder / ("." + path.name + ".partial")
        shutil.copyfile(path, pending)
        assert sha(pending) == sha(path)
        pending.replace(folder / path.name)
        print("Master verified", sha(path), flush=True)
        return
    for span in [(394, 984), (984, 1308), (1392, 2109)]:
        check_texture(*span, folder=out / "retina")
    for name in audio:
        if name != film or not resume:
            encode(name)
        inspect(name)
    shutil.copyfile(out / "poster.png", dest / poster)
    shutil.copyfile(out / "film-cues.json", dest / "film-cues.json")
    (out / "elapsed").write_text(
        str(int(time.time()) - int((out / "start").read_text()))
    )
    (dest / "SHA256SUMS-v5").write_text(
        "".join(
            f"{sha(p)}  {p.name}\n"
            for p in sorted(dest.iterdir())
            if p.suffix in {".json", ".mp4", ".png"}
        )
    )


def publish_folder():
    """Optional extra copy of the delivery, for example a shared review folder."""
    value = os.environ.get("SHAAR_FILM_PUBLISH_DIR")
    if not value:
        return None
    folder = Path(value).expanduser()
    folder.mkdir(exist_ok=True, parents=True)
    return folder


def publish():
    folder = publish_folder()
    for target in (out.parent, folder) if folder else (out.parent,):
        target.mkdir(exist_ok=True, parents=True)
        for filename in ("REPORT.md", "SHA256SUMS"):
            old = target / filename
            if old.exists() and not (target / (old.stem + "-v4" + old.suffix)).exists():
                shutil.copyfile(old, target / (old.stem + "-v4" + old.suffix))
        for p in dest.iterdir():
            if p.is_file():
                shutil.copyfile(p, target / p.name)
                assert sha(target / p.name) == sha(p)
        shutil.copyfile(dest / "SHA256SUMS-v5", target / "SHA256SUMS")


if __name__ == "__main__":
    if "--publish" in sys.argv:
        publish()
    else:
        build(master_only="--master" in sys.argv, resume="--extras" in sys.argv)
