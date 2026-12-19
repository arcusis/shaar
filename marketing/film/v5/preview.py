# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
"""Render locked movie textures for EEVEE review or Cycles delivery."""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import bpy
import motion as m
import stage as s

setup = s.setup


def preview(i):
    setup(i)
    r = s.scene
    r.render.engine = "BLENDER_EEVEE"
    r.eevee.taa_render_samples = 3
    r.render.use_motion_blur = False


if "final" in s.args:
    import quality

    quality.enable()
else:
    s.setup = preview
    s.atmosphere = lambda *args: None
    m.root = s.out / "preview2"
m.root.mkdir(exist_ok=True)
if "portrait" in s.args:
    m.root = s.out / ("portrait" if "final" in s.args else "testportrait")
    m.root.mkdir(exist_ok=True)
    m.launch()
if "intro" in s.args:
    m.fly()
    m.launch()
    m.finish()

from math import pi, sin

from mathutils import Vector

texture = s.texture


def movies(mapping):
    def load(key):
        if key not in mapping:
            return texture(key)
        filename, _start = mapping[key]
        im = bpy.data.images.load(
            str(
                (
                    s.out / "retina"
                    if "final" in s.args and "probe" not in s.args
                    else s.out
                )
                / (filename + ".mp4")
            ),
            check_existing=True,
        )
        assert im.source == "MOVIE" and im.size[0] > 0
        return im

    s.texture = load


def sync(mapping):
    for name, (_, start) in mapping.items():
        mat = s.scene.objects[name].active_material
        node = next(n for n in mat.node_tree.nodes if n.type == "TEX_IMAGE")
        user = node.image_user
        user.frame_start = start
        user.frame_duration = node.image.frame_duration
        user.use_auto_refresh = True
        print("MOVIE", name, start, user.frame_duration, flush=True)


def opening():
    mapping = {
        "accounts": ("accounts", 26),
        "terminal": ("terminal", 73),
        "wrong": ("wrong", 121),
        "inbox": ("left", 0),
        "schedule": ("right", 0),
        "portal": ("room", 0),
    }
    movies(mapping)
    original = s.workstation

    def workstation(place):
        original(place)
        sync({k: v for k, v in mapping.items() if k != "portal"})

    s.workstation = workstation
    m.desk()
    s.workstation = original


def displays():
    mapping = {
        "studio": ("left", 1308),
        "brief": ("right", 1308),
        "meeting": ("room", 1308),
    }
    movies(mapping)
    s.setup(6)
    s.studio()
    sync(mapping)
    m.direct_sun()
    assembly = [
        o
        for o in s.scene.objects
        if o.type == "MESH"
        and (
            o.name == "meeting"
            or (2.98 < o.location.x < 3.36 and abs(o.location.z - 1.67) < 0.05)
        )
    ]
    pivot = bpy.data.objects.new("Call", None)
    s.scene.collection.objects.link(pivot)
    pivot.location = (3.2, -0.6, 1.67)
    for o in assembly:
        o.parent = pivot
        o.location -= pivot.location
    saved = [(pivot, pivot.location.copy())]

    def move(f, t):
        u = m.ramp(t, 0, 1)
        for o, loc in saved:
            v = m.ramp(f, 1337, 1359)
            m.key(
                o,
                "location",
                loc
                + Vector(
                    (
                        -5.18 * (1 - v),
                        -0.29 * (1 - v) - sin(pi * v),
                        0.56 * (1 - v) + 0.46 * sin(pi * v),
                    )
                ),
                f,
            )
            m.key(
                o,
                "scale",
                (1.65 - 0.65 * v + 0.67 * (1 - m.ramp(f, 1308, 1326)),) * 3,
                f,
            )
        m.focus(
            f,
            (-0.14 + 3.26 * u, -0.33 - 0.27 * u, 2.29 - 0.64 * u),
            10.44 - 7.32 * u,
            0.29 - 0.11 * u,
            1.12 - 0.89 * u,
            41,
            3.5,
        )

    m.animate(1308, 1392, move)


def product(a, b, name, cuts):
    mapping = {"live": (name, a)}
    movies(mapping)
    m.gallery()
    pivot = m.mount("live", color=s.metal)
    sync(mapping)
    s.box((0, 0.11, 0.29), (1.07, 0.21, 0.65), s.metal, 0.07)
    s.box((0, 0, 0.064), (2.13, 1.08, 0.124), s.metal, 0.05)

    def move(f, t):
        j = max([0] + [j for j, start in enumerate(cuts[:-1]) if start <= f])
        u = m.ramp(f, cuts[j], cuts[j + 1])
        yaw = (-1 if j % 2 else 1) * (0.155 - 0.21 * u)
        span = (9.56 - 0.96 * u) if j % 3 else (8.73 + 0.85 * u)
        m.key(pivot, "rotation_euler", (0, 0, 0.036 * sin(pi * u)), f)
        m.focus(
            f,
            (0.13 * sin(pi * u), 0, 2.76 + 0.055 * sin(pi * u)),
            span,
            yaw,
            0.51 - 0.59 * u,
            49,
            2.8,
        )

    m.animate(a, b, move)


if "opening" in s.args:
    opening()
if "displays" in s.args:
    displays()
for seq in [
    [394, 464, 534, 605, 661, 731, 802, 844, 910, 984],
    [984, 1013, 1097, 1125, 1209, 1223, 1247, 1308],
    [
        1392,
        1434,
        1519,
        1553,
        1617,
        1688,
        1772,
        1800,
        1884,
        1913,
        1941,
        1969,
        2011,
        2062,
        2109,
    ],
]:
    name = "reel" + str(seq[0])
    if name in s.args:
        product(seq[0], seq[-1], name, seq)
