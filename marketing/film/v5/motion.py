# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Render contiguous frame ranges in the original Gate A sets."""

import sys
from math import cos, pi, sin
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import bpy
import stage as s
from mathutils import Vector

root = s.out / "motion"
root.mkdir(exist_ok=True)


def key(o, prop, v, f):
    setattr(o, prop, v)
    o.keyframe_insert(data_path=prop, frame=f)


def shoot(f, eye, target, lens, stop=3.2):
    cam = s.scene.camera
    pos = Vector(eye)
    ray = Vector(target) - pos
    key(cam, "location", pos, f)
    key(cam, "rotation_euler", ray.to_track_quat("-Z", "Y").to_euler(), f)
    key(cam.data, "lens", lens, f)
    key(cam.data.dof, "focus_distance", ray.length, f)
    cam.data.dof.aperture_fstop = stop


def animate(a, b, fn, samples=8):
    r = s.scene
    r.camera.animation_data_clear()
    r.render.use_persistent_data = True
    r.cycles.samples = (
        (16 if r.cycles.use_denoising else 8) if "final" in s.args else samples
    )
    r.cycles.max_bounces = 4 if r.cycles.use_denoising else 1
    r.cycles.use_animated_seed = False
    r.render.image_settings.color_depth = "8"
    r.render.image_settings.compression = 8
    r.render.filepath = str(root / "f")
    r.render.use_overwrite = False
    r.frame_start = a
    r.frame_end = b - 1
    for f in range(a - 1, b + 1):
        fn(f, (f - a) / (b - a - 1))
        if f in (83, 84, 140, 141, 491, 492, 519, 520, 533, 534):
            fn(
                f + (0.22 if f in (83, 140, 491, 519, 533) else -0.22),
                (f - a) / (b - a - 1),
            )
    if "test" in s.args:
        r.render.resolution_percentage = 40
        r.cycles.samples = 3
        r.render.filepath = str(s.out / "proof" / "move")
        r.render.use_overwrite = True
        r.frame_step = max(1, (b - a) // 5)
    if "still" in s.args:
        r.render.resolution_percentage = 40
        r.cycles.samples = 3
        r.render.filepath = str(s.out / "proof" / "still")
        r.render.use_overwrite = True
        r.frame_start = (a + b) // 2
        r.frame_end = r.frame_start
    if "range" in s.args or "patch" in s.args:
        idx = s.args.index("patch" if "patch" in s.args else "range")
        low = max(int(s.args[idx + 1]), a)
        high = min(int(s.args[idx + 2]), b)
        if low >= high:
            return
        r.frame_start = low
        r.frame_end = high - 1
    if "patch" in s.args:
        idx = s.args.index("patch")
        r.frame_start = max(int(s.args[idx + 1]), a)
        r.frame_end = min(int(s.args[idx + 2]), b) - 1
        r.render.filepath = str(s.out / "correction" / "f")
        r.render.use_overwrite = True
    if r.frame_start <= r.frame_end:
        if "final" in s.args:
            import quality

            quality.finish(r)
        bpy.ops.render.render(animation=True)


def fly():
    s.setup(3)
    s.threshold()
    s.halation()

    def move(f, t):
        u = t * 0.46 + t * t * 0.54
        shoot(
            f,
            (-1.62 * (1 - u) ** 2, -13.55 + 16.3 * u, 1.45 + 0.65 * t),
            (0.16 * (1 - t) + 0.42 * t, 1.2 + 12 * u, 2.58 + 0.74 * t),
            39 - 6 * t,
            4.0,
        )

    animate(352, 394, move)


if "fly" in s.args:
    fly()


def ramp(x, a, b):
    u = max(0, min(1, (x - a) / (b - a)))
    return u * u * (3 - 2 * u)


def launch():
    s.setup(2)
    if "portrait" in s.args:
        s.scene.render.resolution_x = 1080
        s.scene.render.resolution_y = 1920
    s.silk()
    s.halation()
    r = s.scene
    cloth = [o for o in r.objects if o.name.startswith("Satin")]
    logo = [r.objects[n] for n in ["app", "hebrew", "launch"]]
    # The launch orb is a breathing radial twelve-lobed surface.
    jade = s.mat("Inner light", "2adb91", 0.29, 0.56, 0.1, emit=1.6)
    nodes = jade.node_tree.nodes
    link = jade.node_tree.links.new
    edge = nodes.new("ShaderNodeLayerWeight")
    tint = nodes.new("ShaderNodeValToRGB")
    tint.color_ramp.elements[0].color = s.rgb("c4fd97")
    tint.color_ramp.elements.new(0.38).color = s.rgb("31db93")
    tint.color_ramp.elements[1].color = s.rgb("005540")
    link(edge.outputs["Facing"], tint.inputs[0])
    link(tint.outputs[0], nodes.get("Principled BSDF").inputs["Emission Color"])

    def orb(u, v):
        a = u * 2 * pi
        b = v * pi
        rho = sin(b) * (0.91 + 0.09 * cos(12 * a) * sin(b))
        return rho * cos(a), cos(b) * 0.95, rho * sin(a)

    sphere = s.grid("Breath", 192, 54, orb, jade)

    def move(f, t):
        flood = ramp(f, 268, 290)
        pulse = ramp(f, 228, 252)
        shoot(
            f, (0.12 * cos(t * pi), -12.9 + 1.63 * t, 2.35), (0, -0.25, 2.35), 46, 2.5
        )
        for k, o in enumerate(cloth):
            d = 1 if k % 2 == 0 else -1
            key(
                o,
                "location",
                (
                    0.48 * sin(3 * t + k * 0.53),
                    0.1 * cos(5 * t + k),
                    d * (0.25 * cos(t * 5 + k) + 0.62 * (1 - flood)) if k else 0,
                ),
                f,
            )
        for k, l in enumerate(r.objects):
            if l.type == "LIGHT":
                key(
                    l.data,
                    "energy",
                    (770 if l.location.x < 0 else 460) * (0.006 + 0.994 * flood),
                    f,
                )
        key(sphere, "location", (0, -1.13 + 12 * ramp(f, 284, 293), 2.35), f)
        size = 0.01 + 0.55 * pulse + 0.065 * sin(t * 28) + 7.0 * ramp(f, 271, 284)
        key(
            sphere,
            "scale",
            (max(0.002, size) * (1 - ramp(f, 288, 295)) + 0.001,) * 3,
            f,
        )
        key(sphere, "rotation_euler", (0, t * 1.4, 0), f)
        key(
            jade.node_tree.nodes.get("Principled BSDF").inputs["Emission Strength"],
            "default_value",
            0.01 + 1.42 * pulse + 1.1 * ramp(f, 274, 286),
            f,
        )
        for j, o in enumerate(logo):
            a = 291 + j * 6
            z = 1.95 if j == 2 else 2.83
            scale = (
                0.001
                + 0.999 * ramp(f, a, a + 12)
                + 0.045 * sin(pi * ramp(f, a + 12, a + 20))
            )
            key(o, "scale", (scale,) * 3, f)
            key(
                o,
                "location",
                (o.location.x, -0.31, z - 0.28 * (1 - ramp(f, a, a + 16))),
                f,
            )

    animate(225, 352, move, 6)


if "launch" in s.args:
    launch()


def gallery(index=5):
    """Cyclos with a baked long view beyond the near colonnade."""
    s.setup(index)
    r = s.scene
    r.world.color = (0.47, 0.59, 0.53)
    r.cycles.use_denoising = False
    # Keep the baked 160-sample distant garden far behind the freestanding
    # screens. The nearby architecture, glass, and screens cast and receive light.
    s.print_plane(
        "meadow-hero" if "final" in s.args else "frames/03",
        (0, 13, 3),
        38,
        brightness=1.37,
    )
    s.light("SUN", (3, -3, 7), (0, 0, 0), 2, "ffedc7", 5)
    for m in bpy.data.materials:
        if m.use_nodes:
            m.cycles.emission_sampling = "NONE"
    r.cycles.diffuse_bounces = 0
    r.cycles.glossy_bounces = 1
    r.render.motion_blur_shutter = 0.08
    r.world.color = (0.03, 0.04, 0.03)
    for m in (s.metal, s.stone, s.jade, s.brass, s.ink):
        m.node_tree.nodes.get("Principled BSDF").inputs[
            "Emission Strength"
        ].default_value = 0.55
    for sign in [-1, 1]:
        for i in range(4):
            x = sign * (4.94 + i * 0.1)
            y = 2.1 + 2.55 * i
            s.arch(x, y, 0, 1.38, 3.8, 0.36, 0.46, s.stone)
            s.box((x, y, 0.21), (1.15, 1, 0.42), s.jade)
        s.box((sign * 3.86, 0, 0.018), (0.04, 25, 0.034), s.brass)
    s.box((0, 0, -0.1), (29, 26, 0.2), s.stone)
    if "final" in s.args:
        r.world.color = (0.34, 0.41, 0.38)
        s.light("AREA", (-4, -2, 7), (0, 1, 1), 300, "fff0cf", 6)
        s.light("AREA", (4, -1, 5), (0, 1, 1), 135, "c8e6ff", 3)
        for surf in (s.metal, s.stone, s.jade, s.brass, s.ink):
            surf.node_tree.nodes.get("Principled BSDF").inputs[
                "Emission Strength"
            ].default_value = 0
    s.camera((0, -12, 2.8), (0, 0, 2.75), 45, 3)


def mount(name, x=0, y=0, z=2.76, w=7.9, angle=0, color=None):
    objects = set(s.scene.objects)
    s.panel(name, (x, y, z), w, angle)
    s.scene.objects[name].active_material.cycles.emission_sampling = "NONE"
    pivot = bpy.data.objects.new("Gimbal", None)
    s.scene.collection.objects.link(pivot)
    pivot.location = (x, y, z)
    for o in set(s.scene.objects) - objects - {pivot}:
        if color and o.active_material == s.metal:
            o.data.materials[0] = color
        o.parent = pivot
        o.location -= Vector((x, y, z))
    return pivot


def frame_screen(name, crop, w=7.9, offset=(0, 0, 2.76), yaw=0):
    # Artwork coordinates to a real point on the screen surface.
    width, height = s.texture(name).size
    u, v = crop
    x = (u - 0.5) * w
    a = yaw * pi / 180
    return Vector(offset) + Vector(
        (cos(a) * x, sin(a) * x, (0.5 - v) * w * height / width)
    )


def mouse():
    path = [
        (0, 0),
        (0.014, -0.236),
        (0.077, -0.18),
        (0.126, -0.283),
        (0.17, -0.26),
        (0.119, -0.159),
        (0.208, -0.158),
    ]
    pointer = s.mesh(
        "Pointer", [(x, 0, z) for x, z in path], [tuple(range(len(path)))], s.ink
    )
    bpy.ops.mesh.primitive_torus_add(
        major_radius=0.23,
        minor_radius=0.014,
        major_segments=48,
        minor_segments=8,
        rotation=(pi / 2, 0, 0),
    )
    ring = bpy.context.object
    ring.data.materials.append(s.mat("Pulse", "16b979", emit=0.58))
    return pointer, ring


def track(parts, f, at, pt, scale=1):
    pointer, ring = parts
    u = ramp(f, at - 12, at)
    v = ramp(f, at, at + 10)
    p = Vector(pt) + Vector((0.43 * (1 - u), -0.05, -0.17 * (1 - u)))
    key(pointer, "location", p, f)
    key(
        pointer,
        "scale",
        (scale * (1 - 0.26 * sin(pi * ramp(f, at - 2, at + 3))),) * 3,
        f,
    )
    key(ring, "location", Vector(pt) + Vector((0, -0.03, 0)), f)
    key(ring, "scale", ((0.35 + v) * scale if 0 < v < 1 else 0.0001,) * 3, f)


def focus(f, target, width, angle, height=0.16, lens=52, stop=3.8):
    dist = width * lens / 36
    v = Vector((sin(angle) * dist, -cos(angle) * dist, height))
    shoot(f, Vector(target) + v, target, lens, stop)


def direct_sun():
    # Sun key with baked diffuse fill, no volume across the screen face.
    r = s.scene
    r.cycles.use_denoising = False
    r.cycles.diffuse_bounces = 0
    r.cycles.glossy_bounces = 1
    r.render.motion_blur_shutter = 0.15
    for o in list(r.objects):
        if (
            o.type == "MESH"
            and o.active_material
            and o.active_material.name.startswith("Luminous air")
        ):
            bpy.data.objects.remove(o, do_unlink=True)
        elif o.type == "LIGHT" and o.data.type == "AREA":
            o.data.energy = 0
    for m in bpy.data.materials:
        if not m.use_nodes:
            continue
        m.cycles.emission_sampling = "NONE"
        p = m.node_tree.nodes.get("Principled BSDF")
        if (
            p
            and not p.inputs["Emission Color"].is_linked
            and p.inputs["Emission Strength"].default_value == 0
        ):
            if p.inputs["Base Color"].is_linked:
                m.node_tree.links.new(
                    p.inputs["Base Color"].links[0].from_socket,
                    p.inputs["Emission Color"],
                )
            p.inputs["Emission Strength"].default_value = 0.48


def desk():
    s.setup(1)
    panels = {}

    def place(name, pos, w, ang):
        panels[name] = mount(name, *pos, w, ang)

    s.workstation(place)
    s.print_plane("portal", (0.36, 0.108, 1.76), 3.64, brightness=0.94)
    ptr = mouse()
    direct_sun()

    def move(f, t):
        # Stagger the incoming windows over the first two beats.
        for window, a, b in [("schedule", 1, 16), ("portal", 12, 28)]:
            obj = s.scene.objects[window]
            u = ramp(f, a, b)
            key(obj, "scale", (0.001 + 0.999 * u,) * 3, f)
        # Start on the whole workspace, travel across the link, ride back up to the error.
        for name, a, b, start, delta in [
            ("accounts", 26, 48, (-2.05, -0.13, 2.74), (-1, 0.14, -1)),
            ("terminal", 73, 87, (-1.27, -0.46, 1.30), (0, 0.54, -0.9)),
            ("wrong", 121, 142, (1.19, -0.92, 2.91), (0.78, 0.77, -0.53)),
        ]:
            u = ramp(f, a, b)
            v = 1 - u
            key(panels[name], "location", Vector(start) + Vector(delta) * v, f)
            key(
                panels[name],
                "scale",
                (0.0001 + 0.9999 * u + 0.026 * sin(pi * ramp(f, b, b + 9)),) * 3,
                f,
            )
        if round(f) < 84:
            u = ramp(f, 30, 80)
            focus(
                f,
                (-1.94 * u, 0.24 - 0.38 * u, 2.52 + 0.2 * u),
                12.25 - 7.47 * u - 1.14 * f / 84,
                -0.37 + 0.39 * f / 84,
                1.68 - 1.38 * u,
                38,
                2.4,
            )
            track(
                ptr,
                f,
                76,
                (-2.48, -0.32, 2.97 - 0.72 * ramp(f, 43, 72)),
                0.59 if f > 35 else 0,
            )
        elif round(f) < 141:
            u = ramp(f, 114, 141)
            focus(
                f,
                (-1.28 + 0.85 * u, -0.5, 1.32 + 0.81 * u),
                5.57 - 0.91 * ramp(f, 84, 114) + 4 * u,
                -0.16 + 0.25 * (f - 84) / 57,
                0.58 - 0.5 * u,
                47,
                2.7,
            )
            track(ptr, f, 116, (-0.88, -0.46, 0.79), 0.6)
        else:
            u = ramp(f, 141, 189)
            v = ramp(f, 195, 230)
            focus(
                f,
                (0.02 + 1.12 * u - 0.12 * v, -0.83, 2.48 + 0.42 * u - 0.13 * v),
                10.3 - 4.84 * u - 0.36 * v,
                -0.24 + 0.47 * (f - 141) / 84,
                0.97 - 0.83 * u,
                39,
                2.6,
            )
            track(ptr, f, 198, (0.49, -1.12, 2.18), 0.62 if f < 207 else 0)
            for o in panels["wrong"].children:
                if o.name == "wrong":
                    bs = o.active_material.node_tree.nodes.get("Principled BSDF")
                    key(
                        bs.inputs["Emission Strength"],
                        "default_value",
                        1.38 * (1 - ramp(f, 209, 225)),
                        f,
                    )

    animate(0, 225, move, 5)


def finish():
    s.setup(8)
    s.workflow(8)
    direct_sun()
    r = s.scene
    positions = {
        n: r.objects[n].location.copy() for n in ["mark", "word", "tag", "free", "url"]
    }

    def move(f, t):
        shoot(
            f,
            (-0.49 * (1 - t), -12.69 + 0.69 * t, 2.61 - 0.09 * t),
            (0, 0, 2.52),
            43,
            2.1,
        )
        for n, a in zip(positions, [2140, 2149, 2163, 2192, 2202]):
            u = ramp(f, a, a + 13)
            o = r.objects[n]
            key(o, "location", positions[n] + Vector((0, 0, -0.17 * (1 - u))), f)
            key(o, "scale", (0.00001 + 0.99999 * u,) * 3, f)

    animate(2152, 2250, move, 6)


if "desk" in s.args:
    desk()
if "finish" in s.args:
    finish()
