# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Opening day. Run with blender -b --factory-startup -P v5/stage.py -- [proof] 1 2 ..."""

import os
import json
import sys
from math import cos, exp, pi, radians, sin
from pathlib import Path
from random import Random

import bpy
from mathutils import Vector

base = Path(__file__).resolve().parents[1]
out = base / "output/v5"
args = sys.argv[sys.argv.index("--") + 1 :]
proof = "proof" in args
frames = json.loads(Path(os.environ["SHAAR_SOUND_SESSION"]).parent / "film-cues.json".read_text())[
    "style_frames"
]


def rgb(hexcode):
    return tuple((v / 255.0) ** 2.2 for v in bytes.fromhex(hexcode)) + (1.0,)


def mat(name, color, rough=0.43, metal=0.0, glass=0.0, grain=0.0, emit=0.0):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    n = m.node_tree.nodes
    bs = n.get("Principled BSDF")
    for key, val in [
        ("Base Color", rgb(color)),
        ("Metallic", metal),
        ("Roughness", rough),
        ("Transmission Weight", glass),
        ("Emission Color", rgb(color)),
        ("Emission Strength", emit),
    ]:
        bs.inputs[key].default_value = val
    if grain:
        noise = n.new("ShaderNodeTexNoise")
        noise.inputs["Scale"].default_value = grain
        noise.inputs["Detail"].default_value = 4.0
        tex = n.new("ShaderNodeTexCoord")
        bump = n.new("ShaderNodeBump")
        bump.inputs["Strength"].default_value = 0.24
        bump.inputs["Distance"].default_value = 0.018
        link = m.node_tree.links.new
        link(tex.outputs["Object"], noise.inputs["Vector"])
        link(noise.outputs["Fac"], bump.inputs["Height"])
        link(bump.outputs[0], bs.inputs["Normal"])
    return m


def mesh(name, verts, faces, m, loc=(0, 0, 0), smooth=False):
    data = bpy.data.meshes.new(name)
    data.from_pydata(verts, [], faces)
    data.update()
    obj = bpy.data.objects.new(name, data)
    scene.collection.objects.link(obj)
    obj.location = loc
    if m:
        data.materials.append(m)
    if smooth:
        data.polygons.foreach_set("use_smooth", [True] * len(faces))
    return obj


def finish(o, r):
    if r:
        bevel = o.modifiers.new("Polished edges", "BEVEL")
        bevel.width = r
        bevel.segments = 5
        bevel.harden_normals = True
        o.modifiers.new("Face normals", "WEIGHTED_NORMAL")
    return o


def box(pos, size, m, r=0.02):
    x, y, z = [d * 0.5 for d in size]
    return finish(
        mesh(
            m.name,
            [
                (a * x, b * y, c * z)
                for c in [-1, 1]
                for a, b in [(-1, -1), (1, -1), (1, 1), (-1, 1)]
            ],
            [
                (3, 2, 1, 0),
                (4, 5, 6, 7),
                (0, 1, 5, 4),
                (1, 2, 6, 5),
                (2, 3, 7, 6),
                (3, 0, 4, 7),
            ],
            m,
            pos,
        ),
        r,
    )


def ball(pos, size, m):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=40, ring_count=24, location=pos)
    o = bpy.context.object
    o.scale = size
    o.data.materials.append(m)
    for f in o.data.polygons:
        f.use_smooth = True
    return o


def tube(pos, r, h, m):
    bpy.ops.mesh.primitive_cylinder_add(vertices=64, radius=r, depth=h, location=pos)
    o = bpy.context.object
    o.data.materials.append(m)
    return finish(o, min(0.026, r * 0.13, h * 0.2))


def grid(name, nx, ny, fn, m):
    verts = [fn(i / nx, j / ny) for j in range(ny + 1) for i in range(nx + 1)]
    faces = [
        (a, a + 1, a + nx + 2, a + nx + 1)
        for j in range(ny)
        for i in range(nx)
        for a in [j * (nx + 1) + i]
    ]
    return mesh(name, verts, faces, m, smooth=True)


def arch(x, y, z, r, h, w, d, m):
    # Continuous half-round crown and upright jambs, four swept faces.
    verts = []
    for v in [None] + [pi * i / 96 for i in range(97)] + [4.0]:
        for offset, depth in [(0, -d / 2), (w, -d / 2), (w, d / 2), (0, d / 2)]:
            angle = 0 if v is None else min(pi, v)
            height = 0 if v is None or v > pi else h + (r + offset) * sin(angle)
            verts.append((x + (r + offset) * cos(angle), y + depth, z + height))
    faces = [
        (a + k, a + (k + 1) % 4, a + (k + 1) % 4 + 4, a + k + 4)
        for a in range(0, len(verts) - 4, 4)
        for k in range(4)
    ]
    faces.extend([(3, 2, 1, 0), tuple(range(len(verts) - 4, len(verts)))])
    o = mesh("Vault • " + m.name, verts, faces, m)
    return finish(o, min(0.055, w * 0.28, d * 0.28))


def texture(key):
    path = {
        "mark": base / "output/cache/logo.png",
        "app": base.parents[1] / "Branding/shaar-app-icon-1024.png",
    }.get(key, out / (key + ".png"))
    return bpy.data.images.load(str(path), check_existing=True)


def print_plane(key, pos, w, angle=0, lit=False, brightness=1.6):
    im = texture(key)
    h = w * im.size[1] / im.size[0]
    m = mat(key, "ffffff", 0.32)
    n = m.node_tree.nodes
    link = m.node_tree.links.new
    tex = n.new("ShaderNodeTexImage")
    tex.image = im
    tex.interpolation = "Cubic"
    bs = n.get("Principled BSDF")
    link(tex.outputs[0], bs.inputs["Base Color"])
    link(tex.outputs[1], bs.inputs["Alpha"])
    link(tex.outputs[0], bs.inputs["Emission Color"])
    bs.inputs["Emission Strength"].default_value = brightness
    bs.inputs["Specular IOR Level"].default_value = 0.023 if lit else 0.01
    bs.inputs["Base Color"].default_value = (0, 0, 0, 1)
    bs.inputs["Metallic"].default_value = 0
    if lit:
        attenuate = n.new("ShaderNodeMixRGB")
        attenuate.blend_type = "MULTIPLY"
        attenuate.inputs[0].default_value = 1.0
        attenuate.inputs[2].default_value = (0.16, 0.16, 0.16, 1)
        link(tex.outputs[0], attenuate.inputs[1])
        link(attenuate.outputs[0], bs.inputs["Base Color"])
    if not lit:
        link(tex.outputs[0], bs.inputs["Emission Color"])
        m.node_tree.links.remove(bs.inputs["Base Color"].links[0])
    o = mesh(
        key,
        [
            (-w / 2, 0, -h / 2),
            (w / 2, 0, -h / 2),
            (w / 2, 0, h / 2),
            (-w / 2, 0, h / 2),
        ],
        [(0, 1, 2, 3)],
        m,
        pos,
    )
    uv = o.data.uv_layers.new()
    for i, t in enumerate([(0, 0), (1, 0), (1, 1), (0, 1)]):
        uv.data[i].uv = t
    o.rotation_euler.z = angle
    o.visible_shadow = False
    return o


def panel(key, pos, w, ang=0):
    h = w * texture(key).size[1] / texture(key).size[0]
    a = radians(ang)
    for depth, extra, thick, material in [
        (0.086, 0.14, 0.14, metal),
        (0.044, 0.116, 0.078, glass),
        (0.017, 0.042, 0.032, ink),
    ]:
        p = (pos[0] - depth * sin(a), pos[1] + depth * cos(a), pos[2])
        box(
            p, (w + extra, thick, h + extra), material, thick * 0.46
        ).rotation_euler.z = a
    print_plane(key, pos, w, a, True, 1.38)


def aim(o, target):
    o.rotation_euler = (Vector(target) - o.location).to_track_quat("-Z", "Y").to_euler()


def light(kind, pos, target, power, col, size):
    data = bpy.data.lights.new(kind, kind)
    o = bpy.data.objects.new(kind, data)
    scene.collection.objects.link(o)
    o.location = pos
    aim(o, target)
    data.energy = power
    data.color = rgb(col)[:3]
    if kind == "AREA":
        data.shape = "DISK"
        data.size = size
    if kind == "SUN":
        data.angle = radians(size)


def camera(pos, target, lens=52, stop=2.0, velocity=(0.32, 0.75, 0.02)):
    bpy.ops.object.camera_add(location=pos)
    cam = bpy.context.object
    scene.camera = cam
    aim(cam, target)
    cam.data.lens = lens
    cam.data.dof.use_dof = True
    cam.data.dof.focus_distance = (Vector(target) - Vector(pos)).length
    cam.data.dof.aperture_fstop = stop
    cam.data.dof.aperture_blades = 9
    for k in [-1, 1]:
        cam.location = Vector(pos) + Vector(velocity) * k / 30
        cam.keyframe_insert(data_path="location", frame=frame + k)
    scene.frame_set(frame)


def atmosphere(density):
    fog = bpy.data.materials.new("Luminous air")
    fog.use_nodes = True
    nodes = fog.node_tree.nodes
    nodes.remove(nodes.get("Principled BSDF"))
    vol = nodes.new("ShaderNodeVolumeScatter")
    vol.inputs["Density"].default_value = density
    vol.inputs["Anisotropy"].default_value = 0.42
    fog.node_tree.links.new(
        vol.outputs[0], nodes.get("Material Output").inputs["Volume"]
    )
    box((0, 5, 6), (56, 48, 23), fog, 0)


def daylight():
    w = scene.world
    w.use_nodes = True
    n = w.node_tree.nodes
    link = w.node_tree.links.new
    bg = n.get("Background")
    tc = n.new("ShaderNodeTexCoord")
    sep = n.new("ShaderNodeSeparateXYZ")
    link(tc.outputs["Normal"], sep.inputs[0])
    ramp = n.new("ShaderNodeValToRGB")
    mul = n.new("ShaderNodeMath")
    mul.operation = "MULTIPLY"
    mul.inputs[1].default_value = -4.8
    link(sep.outputs[2], mul.inputs[0])
    link(mul.outputs[0], ramp.inputs[0])
    ramp.color_ramp.elements[0].color = rgb("ffe9b4")
    ramp.color_ramp.elements[1].color = rgb("2596bf")
    link(ramp.outputs[0], bg.inputs["Color"])
    bg.inputs[1].default_value = 0.75
    light("SUN", (7, 6, 4), (0, 0, 0), 6.5, "ffdfac", 1.2)
    light("AREA", (-4, -3, 7), (0, 1, 2), 260, "ecfbff", 5)
    atmosphere(0.0023)


def setup(i):
    global scene, frame, rng, metal, glass, ink, stone, jade, brass, pearl, wood, leaf
    bpy.ops.wm.read_factory_settings(use_empty=True)
    prefs = bpy.context.preferences.addons["cycles"].preferences
    prefs.compute_device_type = "METAL"
    prefs.refresh_devices()
    for dev in prefs.devices:
        dev.use = dev.type == "METAL"
    assert any(d.use for d in prefs.devices)
    scene = bpy.context.scene
    scene.world = bpy.data.worlds.new("Morning")
    frame = frames[i - 1][0]
    scene.frame_end = 2249
    scene.render.engine = "CYCLES"
    scene.cycles.device = "GPU"
    scene.cycles.samples = 18 if proof else 160
    scene.cycles.use_denoising = True
    scene.cycles.denoiser = "OPENIMAGEDENOISE"
    scene.cycles.adaptive_threshold = 0.06 if proof else 0.009
    scene.cycles.max_bounces = 8
    scene.cycles.volume_bounces = 1
    scene.cycles.sample_clamp_indirect = 5
    scene.render.resolution_x = 1920
    scene.render.resolution_y = 1080
    scene.render.resolution_percentage = 40 if proof else 100
    scene.render.fps = 30
    scene.render.use_motion_blur = True
    scene.render.motion_blur_shutter = 0.32
    scene.render.image_settings.file_format = "PNG"
    scene.render.image_settings.color_mode = "RGB"
    scene.render.image_settings.color_depth = "16"
    scene.view_settings.view_transform = "AgX"
    scene.view_settings.look = "AgX - Medium High Contrast"
    rng = Random(314)
    metal = mat("Brushed silver", "c0ccc4", 0.27, 0.82, grain=72.0)
    glass = mat("Low iron glass", "c2f7e9", 0.092, 0.02, 0.94)
    ink = mat("Obsidian", "102724", 0.26, 0.34)
    stone = mat("Honed limestone", "e3d6b8", 0.55, grain=17.0)
    jade = mat("Enamel", "016349", 0.19, 0.32)
    brass = mat("Sun gold", "dcb066", 0.23, 0.84)
    pearl = mat("Porcelain", "f6eee1", 0.26)
    wood = mat("Oak", "ac774c", 0.49, grain=35)
    leaf = mat("Laurel", "337541", 0.49)


def cypress(x, y, z, h):
    tube((x, y, z + h * 0.19), h * 0.021, h * 0.38, wood)
    verts = []
    faces = []
    for j in range(36):
        u = j / 35
        for k in range(28):
            a = k * 2 * pi / 28
            r = (
                h
                * (0.006 + 0.078 * sin(u * pi) ** 0.48 * (1.35 - 0.76 * u))
                * rng.uniform(0.77, 1.23)
            )
            verts.append(
                (
                    x + r * cos(a),
                    y + r * sin(a),
                    z + h * (0.14 + 0.86 * u + 0.019 * rng.random()),
                )
            )
            if j:
                b = j * 28 + k
                c = j * 28 + (k + 1) % 28
                faces.append((b - 28, c - 28, c, b))
    mesh("Cypress", verts, faces, leaf, smooth=True)


def meadow(x, y):
    t = min(1, max(0, (y - 3) / 10))
    h = (
        -0.17
        + 0.084 * (y - 4)
        + t
        * (
            1.16 * sin(x * 0.38 + y * 0.31)
            + 0.81 * sin(x * 0.63 - y * 0.43)
            + 0.84 * cos(0.6 * y)
            + 0.43 * cos(x * 0.84 + y * 0.23)
            + 0.095 * sin(2 * x + y)
        )
    )

    if frame != frames[2][0]:
        return h
    v = max(0, (y - 5.0) / 24.0)
    center = v * 5.7 * sin(8.4 * v)
    camber = 0.056 + v * 2.1 + 0.16 * sin(9 * v)
    weight = exp(-(((x - center) / 2.4) ** 4))
    return weight * camber + (1 - weight) * h


def garden(final=False):
    green = mat("Grass", "85ab43", 0.74, grain=6.0)
    n = green.node_tree.nodes
    link = green.node_tree.links.new
    noise = n.new("ShaderNodeTexNoise")
    noise.inputs["Scale"].default_value = 0.64
    noise.inputs["Detail"].default_value = 6.0
    link(n.new("ShaderNodeTexCoord").outputs["Object"], noise.inputs[0])
    ramp = n.new("ShaderNodeValToRGB")
    ramp.color_ramp.elements[0].color = rgb("254b2d")
    ramp.color_ramp.elements[1].color = rgb("d4e66b")
    link(noise.outputs[0], ramp.inputs[0])
    link(ramp.outputs[0], n.get("Principled BSDF").inputs[0])

    def hillside(u, v):
        x = (u - 0.5) * 95
        y = 3.5 + v * 43
        return x, y, meadow(x, y)

    grid("Orchard hills", 380, 246, hillside, green)
    for j in range(52):
        x = rng.uniform(-19, 19)
        y = rng.uniform(9, 33)
        if abs(x - 0.11 * y) > 2 and (
            frame != frames[7][0] or abs(x - 0.257 * y - 3.1) > 2.8
        ):
            cypress(x, y, meadow(x, y) - 0.24, rng.uniform(1.2, 4.4))
    if not final or frame == frames[7][0]:
        pos = (14.39, 44, 4.32) if final else (5.2, 44, 8.2)
        ball(pos, (2.24,) * 3, mat("Sun", "ffd279", emit=35))
    if frame == frames[7][0]:
        cypress(5.2, 7.4, -0.28, 2.74)
        cypress(6.0, 8.0, -0.28, 2.11)
        box((0, 17, -0.38), (58, 15, 0.49), leaf)
    if final:
        return
    for x, y, h in [(-5.1, 4, 6.8), (5, 4, 5.9), (5.9, 4.2, 4.7), (-4.3, 4.8, 4.8)]:
        cypress(x, y, -0.4, h)

    def walk(u, v):
        y = 5.0 + v * 24
        x = (u - 0.5) * (2.83 - 2.49 * v) + v * 5.7 * sin(8.4 * v)
        return x, y, meadow(x, y) + 0.026

    grid("Path", 24, 180, walk, stone)


def border(x, y, scale):
    # Bundled tapered blades and wildflower heads, one mesh per border.
    verts = []
    faces = []
    colors = []
    for _ in range(12500):
        dx = rng.uniform(-1, 1)
        dy = rng.uniform(-1, 1)
        d = dx * dx + dy * dy
        if d > 1:
            continue
        a = x + dx * scale
        b = y + dy * scale * 1.45
        h = (1 - d) * 0.56 + 0.14 * sin(5 * a + 4 * b) + rng.uniform(0.05, 0.31)
        for j in range(3):
            l = len(verts)
            rot = rng.random() * 6.28
            r = 0.016
            verts.extend(
                [
                    (a - r, b, -0.12),
                    (a + r, b, -0.12),
                    (a + 0.095 * cos(rot), b + 0.095 * sin(rot), h),
                ]
            )
            faces.append((l, l + 1, l + 2))
            colors.append(rng.randrange(3))
        if rng.random() < 0.05:
            l = len(verts)
            for j in range(5):
                verts.append(
                    (
                        a + 0.046 * cos(j * 1.256),
                        b + 0.044 * sin(j * 1.256),
                        h + 0.05 + 0.021 * sin(j * 2),
                    )
                )
            faces.append(tuple(range(l, l + 5)))
            colors.append(rng.choice([3, 3, 4]))
    o = mesh("Wildflowers", verts, faces, leaf)
    for m in [
        mat("Tips", "a2bf3f"),
        mat("Fern", "507736"),
        mat("Petals", "fffdee", emit=0.44),
        mat("Pollen", "ffbf36", emit=0.33),
    ]:
        o.data.materials.append(m)
    o.data.polygons.foreach_set("material_index", colors)


def court():
    daylight()
    garden(True)
    pool = mat("Ripple", "458b83", 0.145, 0.34, 0.19, grain=2.4)
    box((0, 1, -0.185), (38, 22, 0.27), pool, 0)
    for sign in [-1, 1]:
        for j in range(6):
            y = 7 - j * 3.4
            x = sign * 7.35
            box((x, y, 3.1), (0.84, 0.81, 6.3), stone, 0.055)
            arch(x, y, 0, 1.21, 4.2, 0.45, 0.72, stone)
            box((x, y, 0.18), (1.05, 1.0, 0.36), stone)
        box((sign * 7.35, -1, 6.27), (1.4, 19, 0.53), stone)
    for side in [-1, 1]:
        border(side * 5.3, 0.3, 1.1)
    for j in range(15):
        box((0, 7.0 - j * 1.23, 0.012), (3.45, 1.215, 0.165), stone, 0.018)
    for j in range(12):
        box((0, 7.0 - j * 1.35, 6.42), (16, 0.23, 0.27), wood)
    for sign in [-1, 1]:
        box((sign * 1.72, -1, 0.11), (0.038, 18, 0.03), brass, 0.01)


def threshold():
    daylight()
    garden()
    pool = mat("Still water", "338379", 0.115, 0.32, 0.22, grain=1.8)
    box((0, 1, -0.12), (54, 32, 0.2), pool)
    for j in range(16):
        box((0, 6.0 - j * 0.98, 0.038), (2.82, 0.962, 0.16), stone)
    colors = ["053c38", "156151", "29895e", "66ab70", "bcdc77"]
    for j, col in enumerate(colors):
        surf = mat("Glazed arch", col, 0.21, 0.31, 0, grain=45)
        arch(0, -0.43 + j * 0.39, 0.03, 2.33 - j * 0.195, 2.64, 0.235, 0.53, surf)
        arch(0, -0.69 + j * 0.39, 0.04, 2.335 - j * 0.195, 2.64, 0.026, 0.045, brass)
    for x in [-1.43, 1.43]:
        box((x, -1, 0.105), (0.036, 14, 0.036), brass, 0.01)
    for side in [-1, 1]:
        border(side * 4.2, -2.6, 1.95)
        border(side * 4.0, 2.8, 2.3)
    camera((-1.42, -12.4, 1.62), (0.03, 0.44, 2.55), 39, 2.4, (0.27, 2.1, 0.18))


def silk():
    scene.world.color = (0.02, 0.065, 0.05)
    for j, col in enumerate(
        ["014539", "087755", "018467", "17b486", "53dbaa", "cdf4bc"]
    ):
        m = mat("Woven jade", col, 0.54, 0.24, grain=65)
        bs = m.node_tree.nodes.get("Principled BSDF")
        bs.inputs["Sheen Weight"].default_value = 0.32

        def fabric(u, v, j=j):
            x = 26 * (u - 0.5)
            h = 11 * (v - 0.5)
            z = 2.2 + h
            y = 2.9 + 0.53 * sin(x * 0.68 + 0.74 * h) + 0.39 * cos(0.83 * x - 0.63 * h)
            if j:
                z = 2.1 + (-1 if j % 2 else 1) * (
                    1.49
                    + j * 0.29
                    + v * 6
                    + 0.65 * cos(0.84 * x + 0.42 * j + v * 1.3)
                    + 0.29 * sin(1.6 * x + 0.8 * j)
                )
                y = 1.0 - j * 0.59 + 0.19 * sin(x * 0.65 + v * 3.0 + j * 0.78)
            return x, y, z

        cloth = grid("Satin", 210, 72, fabric, m)
        cloth.modifiers.new("Hem", "SOLIDIFY").thickness = 0.026
    light("AREA", (-5, -3, 5), (0, 0, 1.4), 770, "e3fff2", 4)
    light("AREA", (5, -1, 1), (1, 1, 3), 460, "a9eade", 3)
    print_plane("app", (-0.48, -0.31, 2.83), 0.73, brightness=2)
    print_plane("hebrew", (0.43, -0.31, 2.83), 0.87, brightness=3)
    print_plane(
        "launch", (0, -0.31, 1.95), 4.16 if "portrait" in args else 5.7, brightness=3
    )
    camera((0, -12.0, 2.35), (0, -0.31, 2.35), 46, 1.5)


def halation():
    tree = bpy.data.node_groups.new("Sun diffusion", "CompositorNodeTree")
    scene.compositing_node_group = tree
    tree.interface.new_socket(
        name="Image", in_out="OUTPUT", socket_type="NodeSocketColor"
    )
    dest = tree.nodes.new("NodeGroupOutput")
    raw = tree.nodes.new("CompositorNodeRLayers")
    glow = tree.nodes.new("CompositorNodeGlare")
    glow.inputs["Type"].default_value = "Bloom"
    glow.inputs["Quality"].default_value = "High"
    glow.inputs["Strength"].default_value = 0.36
    glow.inputs["Threshold"].default_value = 2.45
    glow.inputs["Size"].default_value = 0.75
    tree.links.new(raw.outputs["Image"], glow.inputs["Image"])
    tree.links.new(glow.outputs["Image"], dest.inputs["Image"])


def render(i):
    setup(i)
    if i == 2:
        silk()
    elif i == 3:
        threshold()
    else:
        workflow(i)
    halation()
    scene.render.filepath = str(out / ("proof" if proof else "frames") / f"{i:02}.png")
    print("Rendering", i, scene.render.filepath, flush=True)
    bpy.ops.render.render(write_still=True)


def objects(x, y, z):
    # Ceramic planter, stems with curved blades, a notebook and a pencil.
    tube((x, y, z + 0.32), 0.39, 0.65, pearl)
    tube((x, y, z + 0.648), 0.346, 0.014, ink)
    for j in range(22):
        angle = rng.uniform(0, 2 * pi)
        dist = rng.uniform(0.34, 1.12)
        h = rng.uniform(0.56, 1.54)

        def shoot(u, v, dist=dist, angle=angle, h=h):
            a = v * dist
            b = (u - 0.5) * sin(pi * v) * 0.38
            return (
                x + a * cos(angle) - b * sin(angle),
                y + a * sin(angle) + b * cos(angle),
                z
                + 0.64
                + h * v
                + 0.32 * sin(pi * v)
                + 0.09 * (2 * u - 1) ** 2 * sin(pi * v),
            )

        grid("Leaf", 6, 22, shoot, leaf)
    for j, m in enumerate([jade, pearl, brass]):
        book = box((-x * 0.96, y - 0.64, z + 0.045 + j * 0.091), (1.38, 1.71, 0.085), m)
        book.rotation_euler.z = -0.18 + j * 0.12


def keycaps(chars, start, step):
    for i, glyph in enumerate(chars):
        curve = bpy.data.curves.new("Key legend", "FONT")
        curve.body = glyph
        curve.align_x = "CENTER"
        curve.align_y = "CENTER"
        curve.size = 0.082
        curve.materials.append(ink)
        o = bpy.data.objects.new("Legend", curve)
        o.location = (start[0] + step * i, start[1], start[2])
        scene.collection.objects.link(o)


def workstation(mounted=panel):
    daylight()
    garden(True)
    box((0, -0.32, 0.04), (14, 6, 0.24), wood, 0.1)
    objects(4.2, 0.05, 0.16)
    for a in range(5):
        box((-4.65 + a * 2.5, 3.2, 3.35), (0.11, 0.25, 8), stone)
    box((0, 0.46, 2.54), (7.28, 0.23, 4.25), metal, 0.11)
    box((0, 0.46, 0.47), (1.07, 0.28, 0.72), metal, 0.08)
    box((0, 0.22, 0.195), (2.05, 1.28, 0.075), metal, 0.035)
    box((0, 0.32, 2.6), (7.16, 0.055, 4.01), ink)
    print_plane("inbox", (-1.35, 0.23, 3.31), 4.0, brightness=0.57)
    print_plane("schedule", (1.45, 0.17, 2.83), 3.86, brightness=0.62)
    mounted("accounts", (-2.05, -0.13, 2.74), 3.09, 8)
    mounted("terminal", (-1.27, -0.46, 1.30), 4.15, 5)
    mounted("wrong", (1.19, -0.92, 2.91), 4.53, -8)
    box((-0.46, -1.94, 0.22), (4.12, 1.34, 0.11), metal, 0.055)
    for j in range(5):
        for k in range(15):
            if j == 0 and 4 < k < 10:
                continue
            box(
                (
                    -2.32 + 0.266 * k + (0.665 if j == 0 and k == 4 else 0),
                    -2.44 + 0.25 * j,
                    0.31,
                ),
                (1.53 if j == 0 and k == 4 else 0.239, 0.222, 0.08),
                pearl,
                0.032,
            )
    keycaps("1234567890", (-1.8, -1.44, 0.352), 0.266)
    keycaps("QWERTYUIOP", (-1.8, -1.69, 0.352), 0.266)
    keycaps("ASDFGHJKL", (-1.8, -1.94, 0.352), 0.266)
    keycaps("ZXCVBNM", (-1.8, -2.19, 0.352), 0.266)
    ball((2.58, -1.82, 0.263), (0.43, 0.66, 0.136), pearl)
    camera((-2.97, -10.45, 3.55), (0.19, -0.44, 2.46), 36, 1.45)


def studio():
    daylight()
    garden(True)
    box((0, 0, 0.04), (13, 4.2, 0.24), stone, 0.07)
    objects(-4.9, 0.34, 0.16)
    for j in [-1, 1]:
        x = j * 2.24
        box((x, 0.27, 0.62), (0.67, 0.26, 0.97), metal)
        box((x, 0.27, 0.205), (1.6, 1.32, 0.08), metal)
        panel("studio" if j == -1 else "brief", (x, 0, 2.33), 4.22, -j * 6)
    panel("meeting", (3.2, -0.6, 1.67), 1.93, -9)
    box((0.22, -1.4, 0.23), (3.53, 1.11, 0.11), metal, 0.055)
    for j in range(4):
        for k in range(13):
            box(
                (-1.32 + 0.256 * k, -1.77 + 0.25 * j, 0.306),
                (0.234, 0.222, 0.064),
                pearl,
                0.027,
            )
    for j, row in enumerate(["ZXCVBNM", "ASDFGHJKL", "QWERTYUIOP", "1234567890"]):
        keycaps(row, (-1.064, -1.77 + 0.25 * j, 0.339), 0.256)
    ball((2.82, -1.56, 0.27), (0.37, 0.54, 0.143), pearl)
    tube((5.24, -0.42, 0.65), 0.35, 0.98, jade)
    bpy.ops.mesh.primitive_torus_add(
        major_radius=0.24,
        minor_radius=0.052,
        location=(4.89, -0.42, 0.62),
        rotation=(pi / 2, 0, 0),
    )
    bpy.context.object.data.materials.append(jade)
    tube((5.24, -0.42, 1.15), 0.32, 0.022, ink)
    for x in [-6, -3, 0, 3, 6]:
        box((x, 4, 3), (0.18, 0.3, 8), stone)
    camera((3.7, -10.8, 3.83), (0.43, 0, 2.22), 39, 3.4)


def workflow(i):
    if i == 1:
        return workstation()
    if i == 6:
        return studio()
    if i == 8:
        daylight()
        arch(3.46, 1.36, 0, 1.57, 2.24, 0.28, 0.41, jade)
        for j, m in enumerate([brass, glass, jade, pearl]):
            arch(3.46, 1.5 + j * 0.31, 0, 1.57 - 0.115 * j, 2.24, 0.15, 0.33, m)
        box((0, 0, -0.13), (65, 26, 0.24), stone)
        garden(True)
        # A broad stone return gives the typography a quiet, solid backdrop.
        box(
            (-5.08, 0.4, 2.66),
            (11.42, 0.35, 8.44),
            mat("Gesso", "fffee9", 0.84, emit=1.48),
            0.145,
        )
        border(5.18, 1.0, 1.24)
        border(1.31, 1.9, 0.69)
        camera((0, -12, 2.52), (0, 0, 2.52), 43, 1.34)
        print_plane("mark", (-3.29, -1, 3.39), 1.02, brightness=1.5)
        print_plane("word", (-1.49, -1, 3.39), 2.05, brightness=1.5)
        print_plane("tag", (-2.04, -1, 2.36), 3.97, brightness=1.3)
        print_plane("free", (-2.10, -1, 1.58), 1.62, brightness=1.6)
        print_plane("url", (-2.10, -1, 1.07), 2.52, brightness=1.5)
        return
    court()
    if i == 4:
        for j in range(3):
            x = j - 1
            panel(
                f"space{j}",
                (x * 3.28, 0.12 + abs(x) * 0.69, 2.47 - 0.21 * abs(x)),
                2.76,
                -x * 15,
            )
            tube(
                (x * 3.28, 0.12 + abs(x) * 0.69, 0.6 - 0.105 * abs(x)),
                1.01,
                1.2 - 0.21 * abs(x),
                jade,
            )
            tube(
                (x * 3.28, 0.12 + abs(x) * 0.69, 1.185 - 0.21 * abs(x)),
                1.03,
                0.065,
                brass,
            )
            box(
                (x * 3.28, 0.12 + abs(x) * 0.69, 1.24 - 0.21 * abs(x)),
                (1.21, 0.23, 0.11),
                brass,
                0.03,
            ).rotation_euler.z = radians(-x * 15)
        camera((-0.61, -11.52, 3.04), (0, 0.45, 2.17), 40, 3.8)
    elif i == 5:
        panel("split", (0, 0, 2.83), 7.4, 0)
        for j in [-1, 1]:
            box((j * 2.8, 0.09, 0.28), (0.46, 0.48, 0.49), brass)
        camera((1.35, -12.85, 3.4), (0, 0, 2.82), 48, 4.6)
    elif i == 7:
        panel("inspect", (0, 0, 2.85), 7.54, -3)
        box((0, 0.12, 0.235), (7.81, 0.85, 0.43), stone, 0.045)
        camera((3.62, -12.8, 3.96), (0.22, 0.08, 2.82), 48, 4.2)


if __name__ == "__main__":
    for index in args:
        if index.isdigit():
            render(int(index))
