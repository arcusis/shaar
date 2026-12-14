# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Two instrumental arrangements on a common half-second beat grid."""

import numpy as np
from scipy.io import wavfile
from scipy.signal import butter, fftconvolve, sosfilt

rate = 48000
tau = 2 * np.pi


def clock(duration):
    return np.arange(round(duration * rate)) / rate


def score(soft):
    rng = np.random.default_rng(145)
    bus = np.zeros((rate * 30, 2))
    wet = bus.copy()

    def place(start, wave, pan=0, send=0.18):
        offset = round(start * rate)
        end = min(offset + len(wave), len(bus))
        if end <= offset:
            return
        stereo = wave[: end - offset, None] * np.sqrt([1 - pan, 1 + pan])
        bus[offset:end] += stereo
        wet[offset:end] += stereo * send

    def tone(start, key, gain, decay, pan=0, pad=False):
        t = clock(decay * 4)
        f = 440 * 2 ** ((key - 69) / 12)
        p = tau * f * t
        env = (1 - np.exp(-t / (0.32 if pad else 0.006))) * np.exp(-t / decay)
        if pad:
            wave = (
                np.sin(p * 0.997)
                + np.sin(p * 1.003)
                + 0.38 * np.sin(2 * p + 0.3 * np.sin(3 * t))
            ) / 2
        else:
            wave = np.sin(
                p + 1.3 * np.exp(-16 * t) * np.sin(2.003 * p)
            ) + 0.22 * np.sin(2.01 * p) * np.exp(-6 * t)
        place(start, gain * env * wave, pan, 0.44 if key > 54 else 0.06)

    # Open fifths with a suspended upper voice. Resolve at the return to daylight.
    harmony = [
        (38, 57, 64, 66, 73),
        (35, 54, 62, 66, 69),
        (31, 55, 59, 62, 69),
        (33, 52, 59, 62, 69),
        (35, 54, 61, 66, 69),
        (31, 55, 59, 62, 71),
        (33, 57, 62, 64, 71),
        (38, 54, 57, 64, 69),
    ]
    for bar, chord in enumerate(harmony):
        onset = bar * 4 if bar < 7 else 27
        for i, note in enumerate(chord):
            tone(
                onset + i * 0.024,
                note,
                0.19 if not i else 0.071,
                1.48 if bar < 7 else 0.74,
                [0, -0.7, 0.65, -0.4, 0.5][i],
                True,
            )
        if bar == 7:
            break
        for i in range(16):
            pos = onset + i * 0.25
            if pos >= 27:
                break
            if i in (0, 3, 6, 8, 11, 14) and (bar or i in (0, 6)):
                k = chord[[2, 3, 4, 1, 3, 2][(0, 3, 6, 8, 11, 14).index(i)]]
                tone(
                    pos,
                    k + (12 if soft else 0),
                    0.079 if soft else 0.071,
                    0.46 if soft else 0.21,
                    0.54 * np.sin(pos * 4),
                )
            if not soft and pos >= 3 and i in (0, 2, 5, 8, 10, 13):
                tone(pos, chord[0] + (12 if i in (5, 13) else 0), 0.165, 0.146)
            if not soft and pos >= 5 and (i % 4 == 0 or (bar in (4, 5) and i == 11)):
                t = clock(0.48)
                place(
                    pos,
                    0.38
                    * np.sin(tau * (48 * t + 2.6 * (1 - np.exp(-50 * t))))
                    * np.exp(-11 * t),
                    send=0.02,
                )
            if pos >= 8 and (i % 4 == 2 or (16 <= pos < 26 and i % 2)):
                t = clock(0.11)
                hat = sosfilt(
                    butter(2, 6200, fs=rate, btype="high", output="sos"),
                    rng.normal(size=len(t)),
                )
                place(
                    pos,
                    hat * np.exp(-t * 48) * (0.005 if soft else 0.017),
                    0.4 * (-1) ** (i // 2),
                )

    # Bowed upper voices enter after the private window. Break on the last downbeat.
    if not soft:
        for start, notes in [
            (12, [57, 64]),
            (16, [59, 66, 73]),
            (20, [55, 62, 71]),
            (24, [57, 64, 74]),
        ]:
            t = clock(min(4.4, 27 - start))
            envelope = np.sin(np.pi * np.linspace(0, 1, len(t))) ** 0.72
            for voice, note in enumerate(notes):
                f = 440 * 2 ** ((note - 69) / 12)
                p = tau * f * t + 0.17 * np.sin(31 * t + voice)
                string = sum(
                    np.sin(k * p + 0.03 * k * np.sin(5 * t)) / (k**1.38)
                    for k in range(1, 10)
                )
                place(start, 0.042 * string * envelope, [-0.68, 0.55, 0.2][voice], 0.55)
        for i in range(64):
            t = clock(0.085)
            tick = rng.normal(size=len(t)) * np.exp(-85 * t)
            place(18 + i * 0.125, 0.012 * tick * (1 + i / 36), 0.48 * (-1) ** i, 0.12)
    for pos in [3, 6, 9, 12, 16, 18, 23, 27]:
        t = clock(1.3)
        air = sosfilt(
            butter(2, [380, 2650], fs=rate, btype="bandpass", output="sos"),
            rng.normal(size=len(t)),
        )
        place(
            pos - 0.85,
            air * (0.048 if pos in (3, 18, 27) else 0.013) * np.exp(-abs(t - 0.8) * 6),
            -0.23,
            0.32,
        )
        tone(pos, 38 if pos in (3, 27) else 45, 0.21, 0.4)
    for i, frame in enumerate([192, 198, 203, 209, 215]):
        t = clock(0.075)
        place(
            frame / 30,
            0.031 * np.sin(tau * (960 + i * 85) * t) * np.exp(-155 * t),
            -0.3 + i * 0.15,
        )
    for at in (0, 9, 18, 27):
        for j, k in enumerate((74, 81, 76)):
            tone(at + [0, 0.25, 0.75][j], k, 0.105, 0.62, [-0.25, 0.34, 0][j])
    for channel in range(2):
        t = clock(3)
        impulse = sosfilt(
            butter(2, 4500, fs=rate, output="sos"), rng.normal(size=len(t))
        )
        impulse *= np.exp(-t * 2.8) * (1 - np.exp(-60 * t))
        impulse /= np.linalg.norm(impulse)
        bus[:, channel] += fftconvolve(wet[:, channel], impulse)[: len(bus)]
    bus *= np.minimum(1, (30 - clock(30))[:, None] / 0.55)
    mix = np.tanh(1.42 * bus)
    wavfile.write(
        "output/" + ("air" if soft else "pulse") + ".wav",
        rate,
        (0.83 * mix / np.max(abs(mix))).astype("float32"),
    )


for soft in (False, True):
    score(soft)
