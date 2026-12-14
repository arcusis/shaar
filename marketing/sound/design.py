# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Foley, tuned glass and camera motion."""

import numpy as np
from scipy import signal

R = 48000


def clock(seconds):
    return np.arange(round(R * seconds)) / R


def stereo(x, pan):
    return np.column_stack((x * np.sqrt(1 - pan), x * np.sqrt(1 + pan)))


def band(x, low, high):
    return signal.sosfilt(
        signal.butter(2, [low, high], fs=R, btype="band", output="sos"), x, axis=0
    ).astype("f")


def glass(freq):
    t = clock(1.9)
    return sum(
        g * np.cos(2 * np.pi * freq * k * t) * np.exp(-d * t)
        for k, g, d in [
            (1, 1, 3),
            (1.003, 0.45, 4),
            (2.01, 0.28, 6),
            (3.73, 0.17, 11),
            (5.21, 0.08, 17),
        ]
    )


def room(source, seconds, delay, seed):
    rng = np.random.default_rng(seed)
    t = clock(seconds)
    impulse = band(rng.normal(size=(len(t), 2)), 210, 6400)
    impulse *= np.exp(-6 * t[:, None] / seconds)
    impulse /= np.sqrt((impulse**2).sum(axis=0))
    impulse[: round(delay * R)] = 0
    return signal.oaconvolve(source, impulse, axes=0)[: len(source)]


def design(bus, cue, place):
    rng = np.random.default_rng(46)
    film = "clicks" in cue

    def key(frame, kind, pan):
        typed = kind == "typing"
        snap = kind in (
            "pin",
            "Tidy",
            "split",
            "folder drop",
            "drawer",
            "Space drop",
            "lock heading",
            "copy",
            "allow devices",
            "profile toggle",
        )
        t = clock(0.096)
        # The same terminal link sounds identical before and after the reveal.
        link = kind in ("terminal link", "same link")
        if link:
            pan = -0.16
        source = np.random.default_rng(154) if link else rng
        # Keycap contact, sprung return and the weight of the switch below it.
        f = source.uniform(180, 255) if typed else source.uniform(105, 145)
        phase = 2 * np.pi * (f * t - 0.58 * np.exp(-122 * t))
        body = (np.sin(phase) + 0.24 * np.sin(2 * phase)) * np.exp(
            -t * (74 if typed else 61)
        )
        tip = band(source.normal(size=len(t)), 2100, 9700) * np.exp(-365 * t)
        click = body + tip * (1.5 if typed else 1.08)
        click += np.roll(tip, round(R * source.uniform(0.019, 0.037))) * 0.32
        gain = source.uniform(-38, -34) if typed else (-28 if snap else -31)
        place(bus, frame / 30, stereo(click, pan), gain, 0.00016, 0.016)
        if not typed:
            ring = source.choice([880, 1174.66, 1318.51, 1760])
            tail = glass(ring)[: len(t)] * np.exp(-37 * t)
            place(bus, frame / 30 + 0.004, stereo(tail, pan), gain - 10, 0.001, 0.025)
        if kind in ("allow devices", "profile toggle", "rejoin"):
            latch = clock(0.12)
            tone = np.sin(2 * np.pi * (360 * latch + 420 * latch**2)) * np.exp(
                -38 * latch
            )
            place(bus, frame / 30 + 0.042, stereo(tone, -pan), -34, 0.002, 0.03)
        if kind == "split" or (not film and frame in (240, 285)):
            for side in (-1, 1):
                place(
                    bus,
                    frame / 30 + 0.045 + 0.015 * side,
                    stereo(click, 0.76 * side),
                    -35,
                    0.001,
                    0.01,
                )
        if snap:
            place(
                bus,
                frame / 30 + 0.018,
                stereo(glass(880)[:16800], pan),
                -40,
                0.003,
                0.23,
            )

    clicks = (
        cue["clicks"]
        if film
        else [
            (f, "pin" if f in (240, 285, 360, 630, 814) else "tap")
            for f in cue["ui_clicks"]
        ]
    )
    for frame, kind in clicks:
        key(frame, kind, rng.uniform(-0.45, 0.45))
        if film and 64 * 30 <= frame <= 74 * 30:
            # A short, damped chassis resonance underneath the Inspector switch.
            t = clock(0.22)
            body = np.sin(2 * np.pi * 174 * t) + 0.35 * np.sin(2 * np.pi * 261 * t)
            place(bus, frame / 30, (body * np.exp(-23 * t))[:, None], -35, 0.005, 0.07)
    for span in cue["typing"]:
        frames = [span]
        if film:
            frames = [span[0]]
            while frames[-1] < span[1]:
                frames.append(min(span[1], frames[-1] + rng.choice([2, 3, 3, 4, 5])))
        for frame in frames:
            key(frame, "typing", rng.uniform(-0.32, 0.32))
    if film:
        for frame in (21, 24, 29, 37, 62, 64, 69, 98, 101):
            key(frame, "typing", -0.42 + frame / 120)
        for frame, side in [(10, -1), (47, 1), (80, -1), (111, 1)]:
            t = clock(0.27)
            shuffle = (
                band(rng.normal(size=len(t)), 330, 2200) * np.sin(np.pi * t / 0.27) ** 3
            )
            place(
                bus,
                frame / 30 - 0.19,
                stereo(shuffle, side * np.linspace(-0.7, 0.7, len(t))),
                -35,
                0.01,
                0.06,
            )
            key(frame, "window", side * 0.5)
        for at, f in [(5.27, 440), (5.44, 329.63)]:
            place(bus, at, stereo(glass(f)[:24000], -0.16), -34, 0.018, 0.29)

    # The crosshair searches upward, then settles into a two-note confirmation.
    pick = 1904 if film else 750
    t = clock(0.14)
    scan = signal.chirp(t, 660, 0.14, 1760) * np.sin(np.pi * t / 0.14) ** 2
    place(
        bus,
        pick / 30 - 0.14,
        stereo(scan, np.linspace(-0.55, 0.55, len(t))),
        -38,
        0.006,
        0.015,
    )
    packets = (
        (1871, 1904, 1956, 1987, 2073, 2097, 2122, 2152, 2170, 2193, 2225, 2256, 2286)
        if film
        else (750, 780, 814)
    )
    for start in packets:
        for j, f in enumerate([1175, 1760, 1320, 880]):
            t = clock(0.088)
            x = np.sin(2 * np.pi * f * t) * np.exp(-58 * t)
            place(
                bus,
                start / 30 + 0.035 + j * 0.051,
                stereo(x, j * 0.33 - 0.5),
                -39 - j * 1.8,
                0.001,
                0.015,
            )
    for k in range(52 if film else 12):
        t = clock(0.072)
        data = band(rng.normal(size=len(t)), 780, 2650) * np.exp(-90 * t)
        place(
            bus,
            (62.5 if film else 25) + k * 0.25,
            stereo(data, 0.54 * np.sin(k * 0.56)),
            -46 if k % 4 else -41,
            0.001,
            0.02,
        )

    for at in [12.5, 86, 87.5] if film else [0, 28.5]:
        if at:
            t = clock(0.92)
            lift = band(rng.normal(size=(len(t), 2)), 240, 3900) * np.exp(
                5 * (t[:, None] - 0.92)
            )
            place(bus, at - 0.94, lift, -34 if at == 87.5 else -31, 0.09, 0.045)
        t = clock(1.27)
        phase = 2 * np.pi * (43 * t - 2.2 * np.exp(-7 * t))
        sub = (np.sin(phase) + 0.2 * np.sin(phase * 2)) * np.exp(-3.25 * t)
        place(bus, at, sub[:, None], -24 if at == 87.5 else -22, 0.009, 0.18)
    for i, frame in enumerate(cue["whooshes_land_on"]):
        gate = frame in ((300, 366, 435, 2580, 2625) if film else (855,))
        lead = 1.05 if gate else rng.uniform(0.19, 0.39)
        t = clock(lead * 1.7) - lead
        distance = np.sqrt(1 + (t * 5 / lead) ** 2)
        # Variable propagation delay shifts both pitched resonance and air.
        phase = t - distance * 0.022 * lead
        air = band(
            rng.normal(size=len(t)),
            140 if gate else rng.uniform(310, 610),
            2300 if gate else rng.uniform(1950, 5700),
        )
        wind = np.interp(phase, t, air) + 0.28 * np.sin(
            2 * np.pi * (147 if gate else 294) * phase
        )
        pan = (-1) ** i * 0.82 * np.tanh(4 * t / lead)
        place(
            bus,
            frame / 30 - lead,
            stereo(wind / distance**2, pan),
            (-35 if frame in (366, 2625) else -32)
            if gate
            else (-36 if frame in (765, 930, 1650, 240) else -39),
            0.04,
            0.1,
        )
    for frame in cue["hits"]:
        if frame in ((375, 2580, 2625) if film else (0, 855)):
            continue
        hero = film and frame == 435
        t = clock(1.35 if hero else 0.56)
        wave = np.sin(2 * np.pi * (36.71 * t - 2.8 * np.exp(-28 * t))) * np.exp(
            (-4 if hero else -11) * t
        )
        place(bus, frame / 30, wave[:, None], -26 if hero else -32, 0.002, 0.09)
    if film:
        for frame, hz in [
            (386, 880),
            (395, 1320),
            (765, 587),
            (938, 880),
            (1528, 1175),
            (1573, 880),
            (2688, 1175),
            (2700, 1760),
        ]:
            place(bus, frame / 30, stereo(glass(hz), 0.25), -44, 0.006, 0.3)
    bus += room(bus, 0.74, 0.014, 23) * 0.24
