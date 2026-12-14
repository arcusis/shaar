# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Original 120 BPM score, with and without narration."""

import numpy as np
from scipy.io import wavfile
from scipy.signal import butter, fftconvolve, sosfilt

from narration import dialogue

rate = 48000
tau = 2 * np.pi


def clock(duration):
    return np.arange(round(duration * rate)) / rate


def score():
    rng = np.random.default_rng(145)
    bus = np.zeros((rate * 28, 2))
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
        (35, 54, 61, 66, 69),
        (31, 55, 59, 62, 69),
        (33, 57, 62, 64, 71),
        (33, 57, 61, 64, 69),
        (38, 54, 57, 64, 69),
    ]
    for bar, chord in enumerate(harmony):
        onset = bar * 4 if bar < 7 else 25
        for i, note in enumerate(chord):
            tone(
                onset + i * 0.024,
                note,
                0.19 if not i else 0.071,
                1.48 if bar < 7 else 0.48,
                [0, -0.7, 0.65, -0.4, 0.5][i],
                True,
            )
        if bar == 7:
            break
        for i in range(16):
            pos = onset + i * 0.25
            if pos >= 25:
                break
            if i in (0, 3, 6, 8, 11, 14) and (bar or i in (0, 6)):
                k = chord[[2, 3, 4, 1, 3, 2][(0, 3, 6, 8, 11, 14).index(i)]]
                tone(
                    pos,
                    k,
                    0.071,
                    0.21,
                    0.54 * np.sin(pos * 4),
                )
            if pos >= 1 and i in (0, 2, 5, 8, 10, 13):
                tone(pos, chord[0] + (12 if i in (5, 13) else 0), 0.165, 0.146)
            if pos >= 2 and (i % 4 == 0 or (bar in (2, 3) and i == 11)):
                t = clock(0.48)
                place(
                    pos,
                    0.38
                    * np.sin(tau * (48 * t + 2.6 * (1 - np.exp(-50 * t))))
                    * np.exp(-11 * t),
                    send=0.02,
                )
            if pos >= 4 and (i % 4 == 2 or (14 <= pos < 24 and i % 2)):
                t = clock(0.11)
                hat = sosfilt(
                    butter(2, 6200, fs=rate, btype="high", output="sos"),
                    rng.normal(size=len(t)),
                )
                place(
                    pos,
                    hat * np.exp(-t * 48) * 0.017,
                    0.4 * (-1) ** (i // 2),
                )

    # Bowed upper voices build through Inspector. Break on the last downbeat.
    for start, notes in [
        (8, [55, 62, 71]),
        (12, [59, 66, 73]),
        (16, [55, 62, 71]),
        (20, [57, 64, 74]),
    ]:
        t = clock(min(4.4, 25 - start))
        envelope = np.sin(np.pi * np.linspace(0, 1, len(t))) ** 0.72
        for voice, note in enumerate(notes):
            f = 440 * 2 ** ((note - 69) / 12)
            p = tau * f * t + 0.17 * np.sin(31 * t + voice)
            string = sum(
                np.sin(k * p + 0.03 * k * np.sin(5 * t)) / (k**1.38)
                for k in range(1, 10)
            )
            place(start, 0.042 * string * envelope, [-0.68, 0.55, 0.2][voice], 0.55)
    for i in range(56):
        t = clock(0.085)
        tick = rng.normal(size=len(t)) * np.exp(-85 * t)
        place(17.5 + i * 0.125, 0.012 * tick * (1 + i / 36), 0.48 * (-1) ** i, 0.12)
    for pos in [2, 4, 5.5, 7, 8.5, 10, 13, 16, 19.5, 22, 25]:
        t = clock(1.3)
        air = sosfilt(
            butter(2, [380, 2650], fs=rate, btype="bandpass", output="sos"),
            rng.normal(size=len(t)),
        )
        place(
            pos - 0.85,
            air
            * (0.048 if pos in (2, 7, 16, 25) else 0.013)
            * np.exp(-abs(t - 0.8) * 6),
            -0.23,
            0.32,
        )
        tone(pos, 38 if pos in (2, 25) else 45, 0.21, 0.4)
    for i, frame in enumerate([120, 165, 255, 330, 420, 450, 495, 585, 690]):
        t = clock(0.075)
        place(
            frame / 30,
            0.031 * np.sin(tau * (960 + (i % 3) * 85) * t) * np.exp(-155 * t),
            -0.3 + (i % 4) * 0.15,
        )
    for at in (0, 7, 16, 25):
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
    bus *= np.minimum(1, (28 - clock(28))[:, None] / 0.55)
    mix = np.tanh(1.42 * bus)
    return 0.80 * mix / np.max(abs(mix))


music = score()
wavfile.write("output/music.wav", rate, music.astype("float32"))
voice = dialogue(rate, len(music))
t = clock(28)
gain = np.interp(t, [0, 1.45, 1.95, 24.2, 25.0], [0.85, 0.85, 0.31, 0.31, 0.96])
master = music * gain[:, None] + voice[:, None]
wavfile.write("output/voice.wav", rate, (0.90 * np.tanh(master)).astype("float32"))
