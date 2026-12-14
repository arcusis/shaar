# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Conform Shaar sound to zero-based 30 fps picture cues."""

import json
import sys
from pathlib import Path

import numpy as np
import pyloudnorm as pyln
import soundfile as sf
from scipy import ndimage, signal

from design import band, design, glass, room, stereo

R = 48000
root = Path(sys.argv[1])
meter = pyln.Meter(R)


def read(path):
    x, rate = sf.read(path, dtype="float32", always_2d=True)
    return signal.resample_poly(x, R, rate, axis=0)


def level(db):
    return 10 ** (db / 20)


def place(bus, t, audio, db, attack=0.003, release=0.04):
    start = round(t * R)
    a = audio[max(0, -start) : len(bus) - start].copy()
    if not len(a):
        return
    a *= level(db) / max(0.00001, np.std(a))
    for view, duration in ((a, attack), (a[::-1], release)):
        count = min(len(a), round(duration * R))
        view[:count] *= np.linspace(0, 1, count)[:, None]
    start = max(0, start)
    bus[start : start + len(a)] += a


# First consonant and last release, seconds on the continuous Orus reel.
EDITS = [
    (0, 4.64),
    (6.096, 8.25),
    (9.31, 10.18),
    (11.234, 13.88),
    (14.529, 17.73),
    (18.733, 22.04),
    (23.025, 25.36),
    (26.273, 29.23),
    (30.335, 33.02),
    (34.264, 38.65),
    (39.48, 41.24),
    (42.075, 44.31),
    (45.274, 47.88),
    (49.059, 53.88),
    (54.983, 59.85),
    (60.837, 63.66),
    (64.777, 67.24),
    (68.264, 72),
]


def envelope(x, hold, smooth):
    # Linked stereo detector. Centered windows give gain changes a short lookahead.
    peaks = ndimage.maximum_filter1d(np.max(abs(x), axis=1), round(R * hold))
    return ndimage.uniform_filter1d(peaks, round(R * smooth))[:, None]


def dialogue(vo, cue):
    lines = json.loads(Path(cue["narration_file"]).read_text())
    assert lines == cue["narration"] and len(lines) == len(EDITS)
    reel = read(root / "continuous.wav")
    for (start, _), (a, b) in zip(lines, EDITS, strict=True):
        clip = reel[max(0, round((a - 0.065) * R)) : round(b * R)]
        x = band(clip, 74, 11000)
        x *= level(-19 - meter.integrated_loudness(x))
        edge = band(x, 3000, 5000)
        x -= edge * np.clip((envelope(edge, 0.036, 0.028) - 0.018) * 6, 0, 0.42)
        sibilance = band(x, 5100, 10400)
        x -= sibilance * np.clip(
            (envelope(sibilance, 0.017, 0.012) - 0.045) * 5, 0, 0.56
        )
        # Gentle top-end control across the reel. Only the two flagged words
        # get the narrower notch, timed from their line's first consonant.
        x -= 0.12 * signal.sosfiltfilt(
            signal.butter(2, 5600, fs=R, btype="high", output="sos"), x, axis=0
        )
        words = {34.7: (0.69, 1.35), 54.15: (-0.035, 0.36)}
        if start in words:
            left, right = words[start]
            t = np.arange(len(x)) / R - 0.065
            window = np.clip(np.minimum(t - left, right - t) / 0.025, 0, 1)
            hiss = signal.sosfiltfilt(
                signal.butter(2, [6200, 7000], fs=R, btype="band", output="sos"),
                x,
                axis=0,
            )
            depth = np.clip((envelope(hiss, 0.028, 0.020) - 0.009) * 10, 0, 0.45)
            x -= hiss * depth * window[:, None]
        x *= np.maximum(1, envelope(x, 0.062, 0.042) / 0.265) ** (-0.48)
        place(vo, start - min(a, 0.065), x, -19, 0.002, 0.017)
    for delay, pan, amp in [
        (0.013, -0.58, 0.053),
        (0.023, 0.65, 0.036),
        (0.039, -0.31, 0.029),
    ]:
        offset = round(delay * R)
        vo[offset:] += stereo(vo[:-offset, 0], pan) * amp
    vo += room(vo, 0.56, 0.019, 11) * 0.077
    air = np.random.default_rng(34).standard_normal(vo.shape, dtype="f")
    place(vo, 0, band(air, 92, 890), -58, 0.18, 0.75)


def arrange(tracks, film):
    pad, rhythm, piano, impact = tracks

    def reel(part):
        return read(root / "takes" / (part + ".mp3"))

    strings, air = reel("bed1"), reel("bed0")
    # D pedal. The sparse front of the bowed take bridges the two denser sections.
    beds = (
        [
            (0, 5.25, strings, 0, -29),
            (6, 12, air, 0, -25),
            (12.5, 16, strings, 0, -23),
            (16, 25, strings, 16, -22),
            (25.75, 40, air, 0, -22),
            (40, 58.5, strings, 16, -21),
            (57.8, 62, strings, 0, -24),
            (62, 76, air, 0, -28),
            (75.5, 86, strings, 39, -20),
            (86, 91.8, strings, 54, -24),
        ]
        if film
        else [
            (0, 8, strings, 16, -21),
            (8, 15, air, 0, -21),
            (15.5, 24.5, strings, 32, -21),
            (24.5, 28.1, strings, 44, -20),
            (28.5, 30, strings, 56, -24),
        ]
    )
    for start, end, source, offset, db in beds:
        x = source[offset * R : offset * R + round((end - start) * R)]
        place(pad, start, x, db, 0.24, 0.38 if end < 90 else 2.2)
    kick = reel("pulse0")[3600:15000]
    brush = reel("pulse1")[2150:10000]
    bass = reel("drive1")[3400:15000]
    # Build pulse from separate attacks. Free-running takes drift from picture.
    sections = (
        [
            (0, 5, 0),
            (9, 12, 1),
            (16, 24.9, 2),
            (26, 39.5, 2),
            (41, 50, 3),
            (50, 58, 2),
            (62, 75.5, 1),
            (76, 86, 3),
        ]
        if film
        else [(0, 5, 2), (5, 8, 1), (8, 15, 3), (15.5, 22, 2), (22, 28, 3)]
    )
    for start, end, density in sections:
        for j, t in enumerate(np.arange(start, end, 0.25)):
            if j % 8 == 0 or (density >= 2 and j % 8 in (3, 4, 6)):
                place(rhythm, t, kick, -33 + density * 3, 0.002, 0.05)
            if density and j % 8 in (1, 4, 7):
                place(
                    rhythm,
                    t,
                    stereo(brush.mean(axis=1), 0.28 * (-1) ** j),
                    -44 + density * 2,
                    0.001,
                    0.03,
                )
            if density >= 2 and j % 8 in (1, 2, 5, 7):
                place(rhythm, t, bass, -34 + density * 2, 0.01, 0.055)
            if density == 3 and j % 4 == 3:
                place(rhythm, t + 0.125, brush, -43, 0.002, 0.04)
    bloom = reel("hit1")[2400:22000]
    for t in (
        [10, 14.5, 16, 31, 41, 55, 62, 77, 82, 86, 87.5]
        if film
        else [0, 8, 15.5, 22, 25, 28.5]
    ):
        place(impact, t, bloom, -27, 0.004, 0.22)
    key = reel("lead0")[2250:25800]
    # Open D-A, reach above the octave, resolve by a step. Return in diminution.
    phrases = (
        [
            (10, 0.5, -30),
            (12.5, 1, -23),
            (25.75, 1, -26),
            (41, 0.5, -27),
            (53.5, 1, -26),
            (76, 1, -25),
            (82, 0.5, -24),
            (87.5, 2, -21),
        ]
        if film
        else [
            (0, 1, -22),
            (8, 0.5, -24),
            (15.5, 1, -23),
            (22, 0.5, -25),
            (28.5, 0.5, -21),
        ]
    )
    for start, scale, db in phrases:
        for j, (freq, beat) in enumerate(
            zip([293.66, 440, 659.25, 587.33], [0, 0.5, 0.75, 1.25])
        ):
            note = signal.resample(key, round(len(key) * 523.25 / freq))
            t = start + scale * beat
            place(piano, t, note, db - (j % 3), 0.003, 0.19)
            place(piano, t, stereo(glass(freq), 0.17 * j - 0.27), db - 10, 0.007, 0.48)
    piano += room(piano, 2.55, 0.028, 41) * 0.43
    if film:
        a, b = 58 * R, 62 * R
        fade = np.linspace(0, 1, b - a, dtype="f")[:, None]
        pad[a:b] += fade * (band(pad[a:b], 48, 390) - pad[a:b])
        for bus in tracks:
            for stop, resume in [(12, 12.5), (24.9, 25.5)]:
                cut = round(stop * R)
                bus[cut - 2400 : cut] *= np.linspace(1, 0, 2400)[:, None]
                bus[cut : round(resume * R)] = 0


def master(x):
    x = x * np.maximum(1, envelope(x, 0.08, 0.065) / 0.46) ** (-0.2)
    x *= level(-14 - meter.integrated_loudness(x))
    for _ in range(3):
        # Fourfold intersample detector and linked lookahead limiter.
        high = signal.resample_poly(x, 4, 1, axis=0)
        peaks = np.max(abs(high.reshape(-1, 8)), axis=1)
        del high
        gain = np.minimum(
            1, level(-1.08) / ndimage.maximum_filter1d(np.maximum(peaks, 1e-6), 1201)
        )
        x *= ndimage.uniform_filter1d(gain, 721)[:, None]
        delta = -14 - meter.integrated_loudness(x)
        if abs(delta) < 0.03:
            break
        x *= level(delta)
    return x


def render(name):
    film = name == "film"
    cue = json.loads((root.parent / f"{name}-cues.json").read_text())
    assert (cue["fps"], cue["bpm"], cue["frame_origin"], cue["frames"]) == (
        30,
        120,
        0,
        2760 if film else 900,
    )
    n = cue["frames"] * 1600
    tracks = np.zeros((6, n, 2), np.float32)
    vo, fx = tracks[-2:]
    arrange(tracks[:4], film)
    if film:
        dialogue(vo, cue)
    design(fx, cue, place)
    tracks[:, -12000:] *= np.linspace(1, 0, 12000)[:, None]
    out = root / "render"
    (out / "stems").mkdir(parents=True, exist_ok=True)
    for label, bus in zip(
        ["strings", "pulse", "motif", "impacts", "voice", "design"], tracks
    ):
        if not film and label == "voice":
            continue
        assert abs(bus).max() < 1, (label, abs(bus).max())
        sf.write(out / "stems" / f"{name}-{label}.wav", bus, R, subtype="PCM_24")
    music = tracks[:4].sum(axis=0)
    if film:
        # Leave the reveal sub on the effects bus untouched. Ease into the
        # music cut outside the 86–88 s overlap to avoid a step at the logo.
        tail = music[85 * R :]
        t = np.arange(len(tail)) / R + 85
        blend = np.interp(t, [85.8, 86, 88, 88.3], [0, 1, 1, 0])
        bass = signal.sosfiltfilt(
            signal.butter(3, [77, 124], fs=R, btype="band", output="sos"), tail, axis=0
        )
        tail -= (1 - level(-1.5)) * bass * blend[:, None]
        music = music * level(-1.9)
    active = np.clip(envelope(vo, 0.68, 0.48) * 5, 0, 1)
    carved = music - active * (
        0.5 * band(music, 200, 400) + 0.46 * band(music, 2000, 3500)
    )
    mix = vo + fx + carved
    for label, x in [("mix", mix), ("music-only", music)]:
        sf.write(out / f"{name}-{label}.wav", master(x), R, subtype="PCM_24")


if __name__ == "__main__":
    for project in ("preview", "film"):
        render(project)
