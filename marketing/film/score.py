# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Synchronize the orchestral performance, Foley and spoken cues."""

import json
import subprocess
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


cache = Path("output/cache")


def pcm(path, channels=2, filters="anull"):
    raw = subprocess.check_output(
        [
            "ffmpeg",
            "-v",
            "error",
            "-i",
            path,
            "-af",
            filters,
            "-f",
            "f32le",
            "-ac",
            str(channels),
            "-ar",
            str(rate),
            "-",
        ]
    )
    return np.frombuffer(raw, "<f4").reshape(-1, channels).astype(float)


def score():
    path = cache / "dawn.mp3"
    if not path.exists():
        subprocess.run(["python", "music.py"], check=True)
    # Retain pitch through both crescendos. Use overlapping handles to
    # avoid hard splices at the two transients.
    music = np.zeros((72 * rate, 2))
    for a, b, start, end in [
        (0, 16.20, 0, 14),
        (16.20, 64.13, 14, 66),
        (64.13, 72, 66, 72),
    ]:
        pad = 0.12 if a else 0
        speed = (b - a) / (end - start)
        raw = pcm(
            path,
            2,
            f"atrim=start={a - pad * speed}:end={b + 0.2},asetpts=PTS-STARTPTS,atempo={speed}",
        )
        x = round((start - pad) * rate)
        seg = raw[: min(len(music) - x, round((end - start + pad) * rate))]
        if pad:
            ramp = np.linspace(0, 1, round(pad * rate))[:, None]
            music[x : x + len(ramp)] *= 1 - ramp
            seg[: len(ramp)] *= ramp
        music[x : x + len(seg)] += seg
    return music


def arrange(music, social):
    rng = np.random.default_rng(234)
    length = 30 if social else 72
    lift, stop = (6, 27) if social else (14, 66)
    mix = music.copy()
    if social:
        # Match downbeats and dissolve between phrases.
        mix = np.concatenate(
            (music[8 * rate : 20 * rate], music[51 * rate : 69 * rate])
        )
        for point in [12]:
            i = point * rate
            ramp = np.linspace(0, 1, rate // 2)[:, None]
            mix[i : i + len(ramp)] = mix[i : i + len(ramp)] * ramp + music[
                20 * rate : 20 * rate + len(ramp)
            ] * (1 - ramp)
    mix *= 0.164 / mix.std()
    mix[: rate // 2] *= np.linspace(0, 1, rate // 2)[:, None]
    mix[-rate * 2 :] *= np.linspace(1, 0, rate * 2)[:, None] ** 1.5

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

    for at in [lift, stop]:
        air(at - 1.5, 1.6, 190, 2800, 0.052)
        t = seconds(2.4)
        add(
            at,
            0.24
            * np.sin(tau * (48 * t - 0.86 * np.exp(-31 * t)))
            * envelope(t, 0.009, 0.46),
        )
        glass(at, 81, 0.038, -0.35, 1.4)
    for at in (
        [10.8, 15, 19.5, 23.6, 24]
        if social
        else [21.1, 26, 29.7, 35.4, 35.76, 36.12, 41, 45, 52.6, 58, 60.65, 61.3]
    ):
        air(at - 0.23, 0.24, 470, 3510, 0.024)
        air(at, 0.034, 900, 5500, 0.065)
        glass(at, 74, 0.045, rng.uniform(-0.5, 0.5), 0.074)
    master = 0.87 * np.tanh(mix * 1.23)
    wavfile.write(cache / f"{length}.wav", rate, master.astype("float32"))
    narrate(master, social)


def narrate(master, social):
    script = json.loads(Path("narration-v4.json").read_text())
    voice = np.zeros(len(master))
    gain = np.ones(len(master))
    cues = (
        [(0, 0.35), (2, 5.25), (3, 7.7), (5, 14), (6, 18), (11, 25.25)]
        if social
        else [(i, c[0]) for i, c in enumerate(script)]
    )
    for j, (i, at) in enumerate(cues):
        path = cache / f"brand-{i:02d}.wav"
        if not path.exists():
            path = cache / f"journey-Charon-{i:02d}.wav"
        limit = cues[j + 1][1] - 0.35 if j + 1 < len(cues) else len(master) / rate - 0.3
        line = pcm(
            path,
            1,
            "silenceremove=start_periods=1:start_threshold=-48dB:start_silence=0.06,areverse,silenceremove=start_periods=1:start_threshold=-48dB:start_silence=0.10,areverse",
        )[:, 0]
        speed = max(1.0, len(line) / rate / (limit - at))
        print("cue", i, round(len(line) / rate, 2), "tempo", round(speed, 3))
        assert speed < 1.32
        if speed > 1:
            wavfile.write(cache / "timing.wav", rate, line.astype("float32"))
            line = pcm(cache / "timing.wav", 1, f"atempo={speed}")[:, 0]
        line = signal.sosfilt(
            signal.butter(2, 64, fs=rate, btype="high", output="sos"), line
        )
        line *= np.clip(seconds(len(line) / rate) / 0.006, 0, 1)
        line *= np.clip(seconds(len(line) / rate)[::-1] / 0.032, 0, 1)
        pos = round(at * rate)
        end = pos + len(line)
        assert end / rate < limit + 0.16, f"Check line {i} timing"
        voice[pos:end] = 0.75 * np.tanh(0.195 * line / np.std(line))
        before, after = round(0.2 * rate), min(round(0.38 * rate), len(gain) - end)
        gain[pos - before : pos] = np.minimum(
            gain[pos - before : pos], np.linspace(1, 0.31, before)
        )
        gain[pos:end] = 0.31
        gain[end : end + after] = np.linspace(0.31, 1, after)
    mixed = master * gain[:, None] + voice[:, None]
    wavfile.write(
        cache / ("short.wav" if social else "voice.wav"),
        rate,
        (0.79 * np.tanh(mixed / 0.79)).astype("float32"),
    )


music = score()
arrange(music, False)
arrange(music, True)
