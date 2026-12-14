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


def transitions(bus, cue, place):
    """Fill the smaller picture cuts between the long camera moves."""
    rng = np.random.default_rng(128)
    long_moves = set(cue["whooshes_land_on"])
    long_moves.update(frame for frame, _ in cue.get("logos", []))
    for frame, label in cue["cuts"]:
        if not frame or frame in long_moves:
            continue
        # Keep the end card and name clear. Adjacent camera moves already
        # have tails, so use a shorter, softer accent on their detail cuts.
        quiet = label.startswith(("Lockup /", "Homeward /", "The name /", "Launch /"))
        focus = any(
            word in label.lower()
            for word in (
                "space",
                "card",
                "selection",
                "drag",
                "drop",
                "global",
                "drawer",
                "tab",
                "copy",
                "paste",
                "switch",
                "focus",
                "pin",
                "smart mini",
            )
        )
        length = rng.uniform(0.12, 0.19) if focus else rng.uniform(0.075, 0.125)
        t = clock(length) / length
        air = band(rng.normal(size=len(t)), 900, rng.uniform(4400, 7400))
        # Close pass, then a shorter receding tail. Pan with the page motion.
        motion = np.tanh(5 * (t - 0.59))
        whip = air * (1 - motion**2) * (1 - 0.45 * motion)
        pan = rng.choice([-1, 1]) * 0.69 * motion
        if quiet:
            # Keep the final address hold inside the glass decay.
            whip = band(whip, 900, 2050)
        gain = -47 if quiet else (-28 if focus else -32)
        place(bus, frame / 30 - 0.61 * length, stereo(whip, pan), gain, 0.009, 0.018)


# Preview 2 pointer animation has finer timing than the locked sound sheet.
# Keep corrections local to that edit and retire them when the sheet catches up.
PRESS_OFFSETS = {553: 551, 1805: 1806}
LIVE_PRESSES = (
    (478, 502),  # Icon and color pickers
    (574, 589, 605, 641),  # Library cards and sidebar
    (755, 808),  # Split and drag
    (1041, 1067, 1083, 1153),  # Smart Mini and drawer
    (1258, 1267),  # Meeting controls
    (1813, 1841, 1869, 1891),  # Component inspection
    (1921, 1930, 1993, 2023, 2047, 2077, 2091),  # Permissions, private and RTL
)


def design(bus, cue, place):
    rng = np.random.default_rng(46)
    film = "clicks" in cue

    def key(frame, kind, pan, *, extra=False):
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
            "Alder",
            "sidebar switch",
            "switch tab",
            "Spaces",
        )
        t = clock(0.096)
        # The same terminal link sounds identical before and after the reveal.
        link = kind in ("terminal link", "same link")
        if link:
            pan = -0.16
        source = np.random.default_rng(154) if link else rng
        if extra:
            # Independent seeds preserve every existing pan, contact and sweep.
            source = np.random.default_rng(frame)
        # Keycap contact, sprung return and the weight of the switch below it.
        f = source.uniform(180, 255) if typed else source.uniform(105, 145)
        phase = 2 * np.pi * (f * t - 0.58 * np.exp(-122 * t))
        body = (np.sin(phase) + 0.24 * np.sin(2 * phase)) * np.exp(
            -t * (74 if typed else 61)
        )
        tip = band(source.normal(size=len(t)), 2100, 9700) * np.exp(-365 * t)
        click = body + tip * (1.5 if typed else 1.08)
        click += np.roll(tip, round(R * source.uniform(0.019, 0.037))) * 0.32
        gain = source.uniform(-36, -32) if typed else (-25 if snap else -28)
        if extra:
            gain -= 4 if frame == 605 else 2
        # Retain the original low mechanical travel. Double the level of
        # the contact above 850 Hz without raising the sub or vocal body.
        click += signal.sosfiltfilt(
            signal.butter(2, 850, fs=R, btype="high", output="sos"), click
        )
        place(bus, frame / 30, stereo(click, pan), gain + 2, 0.00016, 0.016)
        if snap or kind in (
            "close",
            "Shift-Command-T",
            "back to tab",
            "Command-T",
            "Make Global",
            "paste",
        ):
            t = clock(0.045)
            strike = band(
                np.random.default_rng(frame).normal(size=len(t)), 3000, 9200
            ) * np.exp(-175 * t)
            place(bus, frame / 30 + 0.018, stereo(strike, -pan), -28, 0.0003, 0.008)
        if not typed:
            ring = source.choice([880, 1174.66, 1318.51, 1760])
            tail = glass(ring)[: len(t)] * np.exp(-37 * t)
            place(bus, frame / 30 + 0.004, stereo(tail, pan), gain - 4, 0.001, 0.025)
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
                -32,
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
    if film:
        clicks = [(PRESS_OFFSETS.get(f, f), kind) for f, kind in clicks]
    cuts = {name.split(" / ")[0]: frame for frame, name in reversed(cue["cuts"])}
    actions = {name: frame for frame, name in clicks}
    inspector = cuts["Inspect"] if film else 750
    control = cuts["Control"] if film else 855
    reveals = (
        [cuts["The name"], cuts["Homeward"], cuts["Lockup"]]
        if film
        else [0, cue["logo_frame"]]
    )
    for frame, kind in clicks:
        key(frame, kind, rng.uniform(-0.45, 0.45))
        if inspector <= frame < control:
            # A short, damped chassis resonance underneath the Inspector switch.
            t = clock(0.22)
            body = np.sin(2 * np.pi * 174 * t) + 0.35 * np.sin(2 * np.pi * 261 * t)
            place(bus, frame / 30, (body * np.exp(-23 * t))[:, None], -31, 0.005, 0.07)
    if film:
        for group in LIVE_PRESSES:
            for frame in group:
                if frame not in actions.values():
                    key(frame, "tap", 0.2 if frame % 2 else -0.2, extra=True)
    # At this point only the click layer has been printed. Clear the hats
    # without brightening typing, speech or adjacent camera moves.
    contacts = bus[19 * R : 26 * R]
    contact = signal.sosfiltfilt(
        signal.butter(4, [2400, 4150], fs=R, btype="band", output="sos"),
        contacts,
        axis=0,
    )
    contacts += contact * (10 ** (1.5 / 20) - 1)
    for span in cue["typing"]:
        frames = [span]
        if film:
            frames = [span[0]]
            while frames[-1] < span[1]:
                frames.append(min(span[1], frames[-1] + rng.choice([2, 3, 3, 4, 5])))
        for frame in frames:
            key(frame, "typing", rng.uniform(-0.32, 0.32))
    if film:
        for frame in (11, 15, 19, 24, 40, 43, 46, 65, 68):
            key(frame, "typing", -0.42 + frame / 120)
        for frame, side in [(7, -1), (28, 1), (56, -1), (76, 1)]:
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
        for at, f in [(5.64, 440), (5.80, 329.63)]:
            place(bus, at, stereo(glass(f)[:24000], -0.16), -34, 0.018, 0.29)

    # The crosshair searches upward, then settles into a two-note confirmation.
    pick = actions["lock heading"] if film else 750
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
        [frame for frame, _ in clicks if inspector <= frame < control]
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
    for k in range(int((control - inspector) / 30 * 128 / 30)):
        t = clock(0.072)
        data = band(rng.normal(size=len(t)), 780, 2650) * np.exp(-90 * t)
        place(
            bus,
            inspector / 30 + k * 30 / 128,
            stereo(data, 0.54 * np.sin(k * 0.56)),
            -46 if k % 4 else -41,
            0.001,
            0.02,
        )

    # A switch closes on one side and seats in the other, with a short
    # resonant slide in between. Match the two sizes of window movement.
    for frame, direction in (
        [(605, 1), (622, -1), (1308, -1), (1350, 1)]
        if film
        else [(90, 1), (120, -1), (660, 1)]
    ):
        t = clock(0.185)
        travel = t / 0.185
        slide = band(rng.normal(size=len(t)), 310, 2800) * np.sin(np.pi * travel) ** 2
        slide += (
            np.sin(2 * np.pi * (198 * t + 290 * t * t))
            * np.sin(np.pi * travel) ** 3
            * 0.36
        )
        place(
            bus,
            frame / 30 - 0.157,
            stereo(slide, direction * (travel - 0.5) * 1.55),
            -31,
            0.007,
            0.015,
        )
        detent = np.sin(2 * np.pi * (164 * t - 0.62 * np.exp(-88 * t))) * np.exp(
            -45 * t
        )
        place(bus, frame / 30, stereo(detent, direction * 0.43), -29, 0.001, 0.06)
        place(
            bus,
            frame / 30 + 0.025,
            stereo(glass(1174.66)[:8500], direction * 0.55),
            -35,
            0.002,
            0.14,
        )

    for reveal in reveals:
        at = reveal / 30
        # Draw the gate inwards with reversed overtones of the four-note
        # signature. They converge on the sub attack with a short gap.
        if at:
            for j, hz in enumerate([293.66, 440, 659.25, 587.33]):
                span = 0.79 - 0.112 * j
                reflection = glass(hz)[: round(R * span)][::-1]
                place(
                    bus,
                    at - span - 0.05,
                    stereo(reflection, (-1) ** j * (0.72 - 0.16 * j)),
                    -39 + j * 0.6,
                    0.1,
                    0.05,
                )
        t = clock(1.27)
        phase = 2 * np.pi * (43 * t - 2.2 * np.exp(-7 * t))
        sub = (np.sin(phase) + 0.2 * np.sin(phase * 2)) * np.exp(-3.25 * t)
        place(bus, at, sub[:, None], -24 if reveal == reveals[-1] else -22, 0.009, 0.18)
    for i, frame in enumerate(cue["whooshes_land_on"]):
        gate = frame in ((225, 287, 352, *reveals) if film else (855,))
        lead = 0.52 if gate else rng.uniform(0.19, 0.39)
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
            stereo((wind if gate else band(wind, 650, 8000)) / distance**2, pan),
            (-39 if frame in (287, 2152) else -34)
            if gate
            else (-29 if frame in (605, 731, 1350, 240) else -31),
            0.04,
            0.1,
        )
    for frame in cue["hits"]:
        if frame in reveals:
            continue
        hero = film and frame == cuts["Through"]
        t = clock(1.35 if hero else 0.56)
        wave = np.sin(2 * np.pi * (36.71 * t - 2.8 * np.exp(-28 * t))) * np.exp(
            (-4 if hero else -11) * t
        )
        place(bus, frame / 30, wave[:, None], -26 if hero else -32, 0.002, 0.09)
    if film:
        for frame, hz in [
            (306, 880),
            (315, 1320),
            (605, 587),
            (739, 880),
            (1246, 1175),
            (1282, 880),
            (2198, 1175),
            (2206, 1760),
        ]:
            place(bus, frame / 30, stereo(glass(hz), 0.25), -44, 0.006, 0.3)
    transitions(bus, cue, place)
    bus += room(bus, 0.74, 0.014, 23) * 0.24
    # Round only the hottest stacked switch attacks before printing PCM.
    hot = abs(bus) > 0.6
    bus[hot] = np.sign(bus[hot]) * (0.6 + 0.31 * np.tanh((abs(bus[hot]) - 0.6) / 0.31))
