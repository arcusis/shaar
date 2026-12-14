# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Two arrangements of an original 120 BPM score. No sampled instruments."""

import json
import wave
from pathlib import Path

import numpy as np
from scipy import signal
from scipy.io import wavfile

rate = 48000
tau = np.pi * 2


def hz(midi):
    return 440 * 2 ** ((midi - 69) / 12)


def seconds(length):
    return np.arange(round(length * rate)) / rate


def envelope(t, attack, decay):
    return (
        (1 - np.exp(-t / attack)) * np.exp(-t / decay) * np.clip((t[-1] - t) * 24, 0, 1)
    )


def arrange(social):
    rng = np.random.default_rng(234)
    length = 30 if social else 60
    start, lift, stop = (3, 19, 27) if social else (5, 41, 56)
    edit = json.loads(Path("edit.json").read_text())["social" if social else "film"]
    cuts = [shot[0] for shot in edit[1:]]
    mix = np.zeros((length * rate, 2))

    def add(at, mono, pan=0):
        pos = round(at * rate)
        end = min(len(mix), pos + len(mono))
        if pos < end:
            mix[pos:end] += mono[: end - pos, None] * np.sqrt([1 - pan, 1 + pan])

    def air(at, duration, low, high, level, pan=0):
        t = seconds(duration)
        band = signal.butter(3, [low, high], fs=rate, btype="bandpass", output="sos")
        x = signal.sosfilt(band, rng.standard_normal(len(t)))
        add(at, level * x / x.std() * np.sin(np.pi * t / duration) ** 2, pan)

    def glass(at, note, level, pan, decay):
        t = seconds(decay * 5)
        for ratio, amp in [(1, 1), (2.003, 0.37), (3.01, 0.16), (5.19, 0.055)]:
            phase = tau * hz(note) * ratio * t
            wave = np.sin(phase + 0.85 * np.exp(-t * 33) * np.sin(2 * phase))
            add(at, level * amp * wave * envelope(t, 0.006, decay / ratio**0.7), pan)

    # Wide bowed harmonics, slight drift between channels.
    chords = [
        (38, 45, 52, 57, 65),
        (34, 41, 50, 57, 60),
        (41, 48, 55, 60, 69),
        (36, 43, 50, 55, 64),
    ]
    for bar, at in enumerate(range(0, stop, 4)):
        t = seconds(min(6, stop - at + 0.08))
        for j, note in enumerate(chords[bar % 4]):
            for side in (-1, 1):
                phase = tau * hz(note) * (1 + side * 0.0018) * t + 0.27 * np.sin(
                    2.7 * t + j
                )
                pad = (
                    np.sin(phase) + 0.26 * np.sin(2 * phase) + 0.11 * np.sin(3 * phase)
                )
                shape = np.clip(t / 1.7, 0, 1) * np.clip((t[-1] - t) / 1.8, 0, 1)
                add(at, (0.038 if j < 2 else 0.021) * shape * pad, side * 0.72)
    air(0, start, 310, 2100, 0.013)
    for at, note in [
        (1, 74),
        (2.5, 81),
        (3, 76),
        (stop, 74),
        (stop + 0.5, 81),
        (stop + 1, 76),
    ]:
        glass(at, note, 0.083, -0.22 if note == 74 else 0.25, 1.2)

    # Accelerate the ostinato into the return through the gateway.
    for i, at in enumerate(np.arange(start, stop, 0.25)):
        root, fifth, third, high, top = chords[int(at // 4) % 4]
        if not social and 32 <= at < 35:
            continue
        if i % 2 == 0:
            t = seconds(0.43)
            add(
                at,
                0.31
                * np.sin(tau * (48 * t + 2.8 * (1 - np.exp(-t * 43))))
                * envelope(t, 0.002, 0.095),
            )
        if i % 2 == 1:
            t = seconds(0.24)
            phase = tau * hz(root - 12) * t
            add(
                at,
                0.158
                * (np.sin(phase) + 0.48 * np.sin(2 * phase) + 0.24 * np.sin(3 * phase))
                * envelope(t, 0.012, 0.125),
            )
        if i % 8 in (0, 3, 6) or at >= lift:
            note = [high, third, fifth, top, third, high, top, fifth][i % 8]
            glass(
                at, note + (12 if i % 8 in (3, 6) else 0), 0.071, 0.47 * np.sin(i), 0.31
            )
        if at >= lift or (at >= start + 3 and i % 2 == 1):
            air(
                at + 0.09,
                0.068,
                6800,
                12000,
                0.016 if i % 2 else 0.008,
                0.38 * (-1) ** i,
            )

    for n, at in enumerate(cuts):
        if at in (start, lift, stop):
            air(at - 1.36, 1.93, 155, 980, 0.032)
            air(at - 0.44, 0.78, 1800, 6000, 0.008, 0.37)
        elif n % 4 == 1:
            air(at - 0.35, 0.56, 410, 2250, 0.016, -0.45)
        elif n % 4 == 2:
            glass(at - 0.25, 76, 0.046, 0.36, 0.12)
        t = seconds(1.6)
        add(
            at,
            (0.29 if at in (start, lift, stop) else 0.14)
            * np.sin(tau * (36.7 * t + 1.8 * (1 - np.exp(-t * 21))))
            * envelope(t, 0.004, 0.42),
        )
        if n % 3 == 0:
            glass(at, [86, 69, 76, 81, 74, 76, 69][n % 7], 0.039, -0.25, 0.48)
    for at in [11, 11.09] if social else [18, 18.4, 18.8, 19.2, 22, 24]:
        air(at, 0.048, 1200, 4800, 0.054)

    for ch in range(2):
        t = seconds(2.8)
        impulse = rng.standard_normal(len(t)) * envelope(t, 0.025, 0.43)
        impulse = signal.sosfilt(
            signal.butter(2, [270, 7300], fs=rate, btype="bandpass", output="sos"),
            impulse,
        )
        wet = signal.fftconvolve(mix[:, ch], impulse / np.linalg.norm(impulse))
        mix[:, ch] += wet[: len(mix)] * 0.19
    mix *= np.clip((length - seconds(length))[:, None] / 1.25, 0, 1)
    master = 0.905 * np.tanh(1.88 * mix)
    wavfile.write(f"output/cache/{length}.wav", rate, master.astype("float32"))
    if not social:
        narrate(master)


def narrate(master):
    script = json.loads(Path("narration.json").read_text())
    voice = np.zeros(len(master))
    gain = np.ones(len(master))
    for i, (at, _) in enumerate(script):
        with wave.open(f"output/cache/take-Sulafat-{i:02d}.wav") as source:
            assert source.getsampwidth() == 2 and source.getnchannels() == 1
            sr = source.getframerate()
            line = np.frombuffer(source.readframes(source.getnframes()), dtype="<i2")
        line = signal.resample_poly(line.astype(float), rate, sr)
        line = signal.sosfilt(
            signal.butter(2, 80, fs=rate, btype="high", output="sos"), line
        )
        active = np.flatnonzero(abs(line) > 0.02 * max(abs(line)))
        line = line[max(0, active[0] - 2400) : active[-1] + 5000]
        line *= np.clip(seconds(len(line) / rate) / 0.006, 0, 1)
        line *= np.clip(seconds(len(line) / rate)[::-1] / 0.032, 0, 1)
        pos = round(at * rate)
        end = pos + len(line)
        limit = script[i + 1][0] - 0.2 if i + 1 < len(script) else 59.85
        assert end / rate < limit, f"Check line {i} timing"
        voice[pos:end] = 0.75 * np.tanh(0.195 * line / np.std(line))
        before, after = round(0.2 * rate), min(round(0.38 * rate), len(gain) - end)
        gain[pos - before : pos] = np.minimum(
            gain[pos - before : pos], np.linspace(1, 0.40, before)
        )
        gain[pos:end] = 0.40
        gain[end : end + after] = np.linspace(0.40, 1, after)
    mixed = master * gain[:, None] + voice[:, None]
    wavfile.write(
        "output/cache/voice.wav", rate, (0.79 * np.tanh(mixed / 0.79)).astype("float32")
    )


arrange(False)
arrange(True)
