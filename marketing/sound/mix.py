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
    (0, 3.59),
    (4.089, 6.245),
    (6.793, 7.59),
    (8.127, 10.59),
    (11.186, 13.23),
    (13.819, 15.97),
    (16.563, 19),
    (19.559, 22.69),
    (23.153, 25.58),
    (26.093, 29.56),
    (30.193, 32.3),
    (32.745, 34.55),
    (35.088, 38.08),
    (38.661, 42.21),
    (42.851, 47.58),
    (48.142, 50.89),
    (51.339, 54.31),
    (54.733, 57.72),
]


def envelope(x, hold, smooth):
    # Linked stereo detector. Centered windows give gain changes a short lookahead.
    peaks = ndimage.maximum_filter1d(np.max(abs(x), axis=1), round(R * hold))
    return ndimage.uniform_filter1d(peaks, round(R * smooth))[:, None]


def dialogue(vo, cue):
    lines = json.loads(Path(cue["narration_file"]).read_text())
    assert lines == cue["narration"] and len(lines) == len(EDITS)
    reel = read(root / "fast-full.wav")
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
        # Gentle top-end control across the reel. Only the flagged words
        # get the narrower notch, timed from their line's first consonant.
        x -= 0.12 * signal.sosfiltfilt(
            signal.butter(2, 5600, fs=R, btype="high", output="sos"), x, axis=0
        )
        words = {27.2: (0.91, 1.71), 43.75: (-0.035, 0.36), 19.65: (-0.035, 0.36)}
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


BEAT = 60 / 128


def arrange(tracks, film):
    pad, rhythm, piano, impact = tracks

    def reel(part, seconds=20):
        x, rate = sf.read(
            root / "takes" / (part + ".mp3"),
            dtype="float32",
            always_2d=True,
            stop=seconds * 48000,
        )
        return signal.resample_poly(x, R, rate, axis=0)

    strings, air = reel("bed1", 64), reel("bed0")
    # Each scene has its own pickup. Keep the final beat free for the lockup.
    beds = (
        [
            (0, 8, strings, 0, -29),
            (8, 20, air, 0, -25),
            (21, 28, strings, 0, -22),
            (28, 42, strings, 16, -23),
            (43, 70, air, 0, -24),
            (70, 102, strings, 16, -23),
            (102, 108, strings, 0, -25),
            (108, 126, air, 0, -27),
            (126, 150, strings, 37, -21),
            (150, 160, strings, 55, -23),
        ]
        if film
        else [
            (0, 16, strings, 16, -23),
            (16, 32, air, 0, -23),
            (33, 48, strings, 32, -22),
            (48, 60, strings, 43, -21),
            (61, 64, strings, 56, -22),
        ]
    )
    for start, end, source, offset, db in beds:
        x = source[offset * R : offset * R + round((end - start) * BEAT * R)]
        place(pad, start * BEAT, x, db, 0.12, 1.65 if end == 160 else 0.29)
    # Resample individual notes from the isolated plucks to play a moving
    # bass and a staggered sixteenth-note answer in the opposite register.
    pluck = reel("motor0")[round(15.375 * R) : round(15.474 * R)]
    bass = reel("drive1")[3400:14500]
    kit = reel("kit0")
    kick = reel("pulse0")[3600:15000]
    hats = reel("pulse1")[2150:9500]
    rim = kit[3640:9900]
    roll = kit[round(7.57 * R) : round(9.445 * R)]
    bow = band(reel("lift0")[round(1.85 * R) : round(5.6 * R)], 155, 6700)
    roots = [146.83, 116.54, 98, 130.81]
    notes = [146.83, 220, 329.63, 293.66, 440, 587.33]

    def pitch(sample, from_hz, to_hz):
        return signal.resample(sample, round(len(sample) * from_hz / to_hz))

    lows = [pitch(bass, 146, f / 2) for f in roots]
    arp = [pitch(pluck, 219, f) for f in notes]
    # Energy changes on picture beats, subdivisions remain sample-accurate.
    sections = (
        [
            (0, 8, 1),
            (8, 16, 2),
            (16, 20, 3),
            (25, 28, 2),
            (28, 42, 3),
            (43, 52, 2),
            (52, 69, 3),
            (70, 86, 3),
            (86, 102, 4),
            (102, 107, 1),
            (108, 120, 2),
            (120, 132, 3),
            (132, 144, 4),
            (144, 150, 5),
        ]
        if film
        else [
            (0, 10, 3),
            (10, 17, 2),
            (17, 32, 4),
            (33, 43, 3),
            (43, 54, 4),
            (54, 60, 5),
        ]
    )
    for start, end, energy in sections:
        for beat in range(start, end):
            t = beat * BEAT
            bar = beat % 4
            if energy >= 3 or bar in (0, 2):
                place(rhythm, t, kick, -29 + 1.55 * energy, 0.001, 0.045)
            if bar % 2 and energy >= 2:
                place(rhythm, t, rim, -36 + energy, 0.001, 0.025)
            if energy >= 2:
                place(
                    rhythm,
                    t + BEAT / 2,
                    stereo(hats.mean(axis=1), (-1) ** beat * 0.32),
                    -40 + energy,
                    0.001,
                    0.025,
                )
                root_index = (beat // 4) % 4 if energy >= 3 else 0
                place(
                    rhythm,
                    t + BEAT * (0.5 if bar != 3 else 0.25),
                    lows[root_index][:12600],
                    -30 + 1.15 * energy,
                    0.008,
                    0.078,
                )
            for step in range(4):
                j = 4 * bar + step
                if j not in (0, 3, 6, 10, 12, 15) and (energy < 4 or j % 2 == 1):
                    continue
                if energy == 1 and j not in (0, 6, 12):
                    continue
                i = [0, 1, 3, 1, 2, 1, 3, 0, 1, 3, 2, 3, 1, 2, 4, 3][j]
                if energy >= 4 and j in (6, 12):
                    i = 5
                place(
                    rhythm,
                    t + step * BEAT / 4,
                    stereo(arp[i].mean(axis=1), 0.46 * (-1) ** i),
                    -38 + 1.6 * energy,
                    0.003,
                    0.026,
                )
            if energy >= 3 and beat % 4 == 0:
                place(
                    rhythm,
                    t,
                    roll[: round(min(4, end - beat) * BEAT * R)],
                    -39 + energy,
                    0.006,
                    0.07,
                )
        if energy >= 4:
            for beat in range(start, end, 8):
                place(
                    pad,
                    beat * BEAT,
                    bow[: round((end - beat) * BEAT * R)],
                    -32 + energy,
                    0.095,
                    0.23,
                )
    bloom = reel("hit1")[2400:22000]
    for frame in (
        [225, 352, 394, 605, 731, 1009, 1350, 1519, 1800, 1913, 2011, 2109, 2152]
        if film
        else [0, 240, 465, 660, 750, 855]
    ):
        place(impact, frame / 30, bloom, -26, 0.004, 0.19)
    key = reel("lead0")[2250:25800]
    phrases = (
        [
            (0, 1, -22),
            (197, 1, -20),
            (295, 1, -18.5),
            (605, 1, -25),
            (1009, 0.5, -25),
            (1308, 1, -25),
            (1800, 1, -25),
            (2011, 0.5, -23),
            (2152, 1.5, -17.5),
        ]
        if film
        else [
            (0, 1, -20),
            (240, 0.5, -24),
            (465, 1, -23),
            (660, 0.5, -24),
            (855, 0.5, -18.5),
        ]
    )
    for frame, scale, lead_db in phrases:
        for j, (freq, offset_beats) in enumerate(
            zip([293.66, 440, 659.25, 587.33], [0, 1, 1.5, 2.5])
        ):
            note = pitch(key, 523.25, freq)
            t = frame / 30 + scale * BEAT * offset_beats
            place(piano, t, note, lead_db - [0, 1, 0, 0][j], 0.003, 0.19)
            place(
                piano, t, stereo(glass(freq), 0.17 * j - 0.27), lead_db - 8, 0.007, 0.48
            )
    # The last D lands after the logo onset. Follow that note, not the
    # cut, and keep the low fundamental centered for mono playback.
    logo, scale, _ = phrases[-1]
    resolve = logo / 30 + scale * BEAT * 2.5
    decay = np.arange(round(0.72 * R)) / R
    phase = 2 * np.pi * (36.71 * decay - 0.79 * np.exp(-32 * decay))
    thud = (np.sin(phase) + 0.19 * np.sin(phase * 2)) * np.exp(-7 * decay)
    place(impact, resolve, thud[:, None], -25, 0.005, 0.18)
    piano += room(piano, 2.55, 0.028, 41) * 0.43
    piano *= np.minimum(1, 0.91 / np.maximum(envelope(piano, 0.045, 0.02), 1e-6))
    if film:
        # Make room in the strings alone. Keep the lead and low pulse intact.
        tail = pad[68 * R :]
        elapsed = np.arange(len(tail)) / R
        warmth = signal.sosfiltfilt(
            signal.butter(3, [245, 510], fs=R, btype="band", output="sos"), tail, axis=0
        )
        tail -= (
            warmth * np.clip((elapsed - 0.55) / 0.45, 0, 1)[:, None] * (1 - level(-4))
        )
        a, b = round(102 * BEAT * R), round(108 * BEAT * R)
        pad[a:b] += np.linspace(0, 1, b - a, dtype="f")[:, None] * (
            band(pad[a:b], 48, 390) - pad[a:b]
        )
    for stop, resume in (
        [(9.18, 295 / 30), (19.38, 605 / 30)] if film else [(15, 15.5), (28.125, 28.5)]
    ):
        cut = round(stop * R)
        tracks[:, cut - 2400 : cut] *= np.linspace(1, 0, 2400)[:, None]
        tracks[:, cut : round(resume * R)] = 0


def master(x, target):
    x = x * np.maximum(1, envelope(x, 0.08, 0.065) / 0.46) ** (-0.2)
    x *= level(target - meter.integrated_loudness(x))
    for _ in range(3):
        # Fourfold intersample detector and linked lookahead limiter.
        high = signal.resample_poly(x, 4, 1, axis=0)
        peaks = np.max(abs(high.reshape(-1, 8)), axis=1)
        del high
        gain = np.minimum(
            1, level(-1.08) / ndimage.maximum_filter1d(np.maximum(peaks, 1e-6), 1201)
        )
        x *= ndimage.uniform_filter1d(gain, 721)[:, None]
        delta = target - meter.integrated_loudness(x)
        if abs(delta) < 0.03:
            break
        x *= level(delta)
    return x


def render(name):
    film = name == "film"
    cue = json.loads((root.parent / f"{name}-cues.json").read_text())
    assert (cue["fps"], cue["bpm"], cue["frame_origin"], cue["frames"]) == (
        30,
        128 if film else 120,
        0,
        2250 if film else 900,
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
        # music cut outside the 70–72 s overlap to avoid a step at the logo.
        tail = music[69 * R :]
        t = np.arange(len(tail)) / R + 69
        blend = np.interp(t, [69.8, 70, 72.2, 72.5], [0, 1, 1, 0])
        bass = signal.sosfiltfilt(
            signal.butter(3, [77, 124], fs=R, btype="band", output="sos"), tail, axis=0
        )
        tail -= (1 - level(-1.5)) * bass * blend[:, None]
        music = music * level(-1.9)
    active = np.clip(envelope(vo, 0.68, 0.48) * 5, 0, 1)
    carved = music - active * (
        0.5 * band(music, 200, 400) + 0.46 * band(music, 2000, 3500)
    )
    if film:
        # Only cut the bed during the dense extension and call narration.
        # Preserve the logo lead, effects, and unvoiced music-only export.
        span = slice(35 * R, 47 * R)
        bed = tracks[0, span] + tracks[1, span]
        presence = signal.sosfiltfilt(
            signal.butter(3, [1000, 2500], fs=R, btype="band", output="sos"),
            bed,
            axis=0,
        )
        t = np.arange(len(bed)) / R + 35
        blend = np.interp(t, [35.8, 36, 46, 46.2], [0, 1, 1, 0])
        carved[span] -= (
            presence * level(-1.9) * (1 - level(-3)) * blend[:, None] * active[span]
        )
        # Cut only the music in the full mix. Leave the unvoiced alternate
        # at unity. The earlier presence carve remains active through the move.
        span = slice(59 * R, 66 * R)
        low_mid = signal.sosfiltfilt(
            signal.butter(3, [250, 500], fs=R, btype="band", output="sos"),
            carved[span],
            axis=0,
        )
        t = np.arange(len(low_mid)) / R + 59
        blend = np.interp(t, [59.8, 60, 65, 65.2], [0, 1, 1, 0])
        carved[span] -= low_mid * (1 - level(-2)) * blend[:, None] * active[span]
    # Picture-in-picture moves between displays at 43–46 s in the film,
    # and folds over the notes at 22 s in the preview.
    move = [42.85, 43, 46, 46.2] if film else [21.55, 21.7, 22.25, 22.45]
    t = np.arange(n) / R
    carved *= np.interp(t, move, [1, level(-1.5), level(-1.5), 1])[:, None]
    mix = vo + fx + carved
    # Compensate for the measured offset between the render meter and
    # FFmpeg's independent BS.1770 pass for each program.
    targets = (
        {"mix": -14.05, "music-only": -14.19}
        if film
        else {"mix": -14.19, "music-only": -14.19}
    )
    for label, x in [("mix", mix), ("music-only", music)]:
        sf.write(
            out / f"{name}-{label}.wav",
            master(x, targets[label]),
            R,
            subtype="PCM_24",
        )


if __name__ == "__main__":
    for project in ("preview", "film"):
        render(project)
