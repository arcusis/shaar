# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
"""A sunlit meadow with a swept footpath, wind-driven tufts and cypress sprays."""

from math import cos, exp, pi, sin

import bpy
import numpy as np
import stage as s


def trail(y):
    if s.frame == s.frames[7][0]:
        return 3.45 + 0.6 * sin(y * 0.55)
    return (
        1.1 * sin(y * 0.58) * min(1, abs(y) / 5) if y < 0 else 0.14 * y * sin(0.46 * y)
    )


def half(y):
    return max(0.20, 1.12 - 0.038 * y) + 0.027 * sin(y * 3) + 0.013 * cos(y * 8)


def height(x, y):
    slope = 0.035 * y + 0.33 * sin(y * 0.36) + 0.24 * cos(y * 0.66 + x * 0.32)
    edge = 1 - exp(-(((x - trail(y)) / 2.5) ** 2))
    turf = (
        -0.23
        + slope
        + edge
        * (0.44 + 0.37 * cos(x * 0.91 + y * 0.64) + 0.15 * sin(2.45 * x + y * 0.74))
        + 0.026 * sin(3 * x + 2 * y)
    )
    if s.frame == s.frames[7][0] and y < 3:
        t = max(0, (y - 1.4) / 1.6)
        apron = 0.04 - 0.38 * max(0, 1.1 - y)
        return apron + (t * t * (3 - 2 * t)) * (turf - apron)
    return turf


def surface(name, points, faces, materials, indices):
    data = bpy.data.meshes.new(name)
    data.vertices.add(len(points))
    data.vertices.foreach_set("co", np.asarray(points, dtype="f").ravel())
    data.loops.add(faces.size)
    data.loops.foreach_set("vertex_index", faces.astype("i").ravel())
    data.polygons.add(len(faces))
    data.polygons.foreach_set(
        "loop_start", np.arange(0, faces.size, faces.shape[1], dtype="i")
    )
    for material in materials:
        data.materials.append(material)
    data.polygons.foreach_set("material_index", np.asarray(indices, dtype="i"))
    data.update()
    obj = bpy.data.objects.new(name, data)
    s.scene.collection.objects.link(obj)
    return obj


def grass(close):
    rng = np.random.default_rng(17)
    n = 95000 if close else 37000
    x = rng.uniform(-11, 11, n)
    y = rng.uniform(-8 if close else 2, 15, n)
    margin = np.array([abs(a - trail(b)) - half(b) for a, b in zip(x, y)])
    keep = (margin > 0) & (abs(x) < 8 + y * 0.39)
    x, y, margin = [np.repeat(a[keep], 3) for a in (x, y, margin)]
    n = len(x)
    z = np.array([height(a, b) for a, b in zip(x, y)]) - 0.035
    phase = x * 1.9 + y * 1.4
    h = (
        (0.27 + 0.057 * np.sin(phase) + 0.054 * np.cos(4 * x - 2.2 * y))
        * rng.uniform(0.54, 1.35, n)
        * np.clip(margin * 3, 0.3, 1)
    )
    bend = h * (0.22 + rng.normal(0, 0.4, n))
    w = rng.uniform(0.006, 0.017, n)
    p = np.array([x, y, z]).T[:, None, :] + np.zeros((n, 5, 3))
    p[:, :, 0] += w[:, None] * [-1, 1, -0.62, 0.62, 0] + bend[:, None] * [
        0,
        0,
        0.31,
        0.31,
        1,
    ]
    p[:, :, 1] += rng.normal(0, 0.12, n)[:, None] * [0, 0, 0.23, 0.23, 1]
    p[:, :, 2] += h[:, None] * [0, 0, 0.61, 0.61, 1]
    t = np.arange(n)[:, None, None] * 5 + np.array([[0, 1, 2], [2, 1, 3], [2, 3, 4]])
    shades = [
        s.mat("Meadow", c, 0.65)
        for c in ("235626", "438933", "8daf31", "cddd50", "fff4a0")
    ]
    for mat in shades:
        nodes = mat.node_tree.nodes
        bs = nodes.get("Principled BSDF")
        trans = nodes.new("ShaderNodeBsdfTranslucent")
        trans.inputs[0].default_value = bs.inputs[0].default_value
        blend = nodes.new("ShaderNodeMixShader")
        blend.inputs[0].default_value = 0.36
        link = mat.node_tree.links.new
        link(bs.outputs[0], blend.inputs[1])
        link(trans.outputs[0], blend.inputs[2])
        link(blend.outputs[0], nodes.get("Material Output").inputs[0])
    idx = np.clip(rng.normal(1.6 + 0.55 * np.sin(phase), 0.72), 0, 3).astype(int)
    obj = surface(
        "Bent rye",
        p.reshape(-1, 3),
        t.reshape(-1, 3),
        shades,
        (idx[:, None] + [0, 0, 1]).ravel(),
    )
    obj.shape_key_add(name="Root")
    for i, fn in enumerate((np.sin, np.cos)):
        key = obj.shape_key_add(name="Breeze")
        key.slider_min = -1
        q = p.copy()
        q[:, :, 0] += (h * fn(phase) * 0.18)[:, None] * [0, 0, 0.27, 0.27, 1]
        key.data.foreach_set("co", q.astype("f").ravel())
        key.driver_add(
            "value"
        ).driver.expression = f"{'cos' if i == 0 else 'sin'}(frame*1.55/30)"
    # Flowers sit slightly above the canopy in loose drifts.
    petals = [
        s.mat("Petal", c, 0.52, emit=0.2)
        for c in ("fffbed", "ffe6a6", "d8b4f9", "ffbb39")
    ]
    verts = []
    faces = []
    indices = []
    for j in np.where(
        (rng.random(n) < 0.013) & (margin > 0.12) & (np.cos(x * 2.2 + y * 3.1) > 0.0)
    )[0]:
        a, b, c = x[j], y[j], z[j] + h[j] + 0.086
        r = rng.uniform(0.029, 0.064)
        color = int(rng.choice([0, 1, 2], p=[0.61, 0.22, 0.17]))
        k = len(verts)
        verts.extend(
            [
                (a - 0.005, b, c - h[j] - 0.1),
                (a + 0.005, b, c - h[j] - 0.1),
                (a + 0.004, b, c),
                (a - 0.004, b, c),
            ]
        )
        faces.append((k, k + 1, k + 2, k + 3))
        indices.append(4)
        turn = rng.uniform(-0.7, 0.7)
        for m in range(8):
            ang = m * pi / 4
            k = len(verts)
            for u, v in ((0.12, 0), (0.75, -0.3), (1, 0), (0.75, 0.3)):
                dx, dz = (
                    r * (u * cos(ang) - v * sin(ang)),
                    r * (u * sin(ang) + v * cos(ang)),
                )
                verts.append((a + dx, b + dz * 0.51, c + dz * 0.85 + turn * dx))
            faces.append((k, k + 1, k + 2, k + 3))
            indices.append(color)
        k = len(verts)
        for u, v in ((-1, -1), (1, -1), (1, 1), (-1, 1)):
            verts.append((a + u * r * 0.23, b + v * r * 0.1 - 0.006, c + v * r * 0.22))
        faces.append((k, k + 1, k + 2, k + 3))
        indices.append(3)
    surface("Chamomile", verts, np.array(faces), petals + [shades[1]], indices)


def trees():
    rng = np.random.default_rng(39)
    mats = [
        s.mat("Cypress", c, 0.74, emit=0.21, grain=70)
        for c in ("094031", "0f6137", "3f842e", "91b642")
    ]
    for a, b, h in [
        (-4.6, 2.8, 5.4),
        (-5.6, 3.2, 3.9),
        (4.3, 2.5, 4.5),
        (5.4, 3.5, 5.7),
        (6.2, 4.7, 3.2),
        (-6.4, 11, 3.4),
        (-5.4, 12.2, 2.8),
        (7, 15, 3.2),
        (8, 17, 4.1),
        (-9, 19, 2.4),
    ]:
        if s.frame == s.frames[7][0] and a > 0:
            a += 2.5
        z = height(a, b)
        s.tube((a, b, z + h * 0.38), h * 0.018, h * 0.78, s.wood)
        n = 12400 if b < 6 else 4300
        # Branchlets grow in tufts, with a lit ridge and two folded sides per tip.
        t = rng.uniform(0.055, 1, n)
        theta = rng.uniform(-pi, pi, n)
        radius = (
            h * 0.085 * np.sin(pi * t) ** 0.64 * (1.48 - t) * rng.uniform(0.35, 1.05, n)
        )
        radius *= (
            1 + 0.055 * np.sin(9 * theta + t * 13) + 0.042 * np.cos(37 * t + theta)
        )
        count = 5
        dx, dy = np.cos(theta) * radius, np.sin(theta) * radius
        v = np.repeat(np.stack((a + dx, b + dy, z + h * t), axis=1), count, axis=0)
        phi = np.repeat(theta, count) + rng.normal(0, 0.55, len(v))
        side = np.stack((-np.sin(phi), np.cos(phi), np.zeros(len(v))), axis=1)
        radial = np.stack((np.cos(phi), np.sin(phi), np.zeros(len(v))), axis=1)
        up = np.array([0, 0, 1])
        length = h * rng.uniform(0.012, 0.033, (len(v), 1))
        length *= np.clip((1 - np.repeat(t, count)[:, None]) * 10, 0.16, 1)
        w = h * rng.uniform(0.001, 0.0029, (len(v), 1))
        tip = v + length * (
            up
            + radial * rng.uniform(0.12, 0.8, (len(v), 1))
            + side * rng.normal(0, 0.32, (len(v), 1))
        )
        basal = v - 0.48 * length * (up + radial)
        p = np.stack(
            (basal - side * w, basal + radial * w, basal + side * w, tip), axis=1
        )
        idx = np.clip(
            np.repeat(rng.normal(1.45 + 0.83 * np.cos(theta - 0.14), 0.45), count)
            + rng.normal(0, 0.30, len(v)),
            0,
            3,
        ).astype(int)
        faces = 4 * np.arange(len(v))[:, None, None] + np.array([[0, 1, 3], [1, 2, 3]])
        obj = surface(
            "Cypress sprigs",
            p.reshape(-1, 3),
            faces.reshape(-1, 3),
            mats,
            np.repeat(idx, 2),
        )
        obj.shape_key_add(name="Root")
        key = obj.shape_key_add(name="Wind")
        key.slider_min = -1
        p[:, :, 0] += 0.007 * h * np.repeat(t**2, count)[:, None]
        key.data.foreach_set("co", p.astype("f").ravel())
        key.driver_add("value").driver.expression = f"sin(frame*.046+{a + b:.3f})"


def fields(j, base):
    mat = s.mat("Pasture", base, 0.88, grain=12, emit=0.12)
    nodes = mat.node_tree.nodes
    link = mat.node_tree.links.new
    pos = nodes.new("ShaderNodeTexCoord").outputs["Object"]
    broad = nodes.new("ShaderNodeTexNoise")
    broad.inputs["Scale"].default_value = 0.24
    broad.inputs["Detail"].default_value = 2
    link(pos, broad.inputs[0])
    rows = nodes.new("ShaderNodeTexWave")
    rows.inputs["Scale"].default_value = 1.45
    rows.inputs["Distortion"].default_value = 3.7
    rows.inputs["Detail Scale"].default_value = 0.23
    link(pos, rows.inputs[0])
    fleck = nodes.new("ShaderNodeTexNoise")
    fleck.inputs["Scale"].default_value = 6.5
    link(pos, fleck.inputs[0])
    factor = broad.outputs["Fac"]
    for layer, amount in [(rows, 0.034), (fleck, 0.24)]:
        mix = nodes.new("ShaderNodeMath")
        mix.operation = "MULTIPLY_ADD"
        link(layer.outputs["Fac"], mix.inputs[0])
        mix.inputs[1].default_value = amount
        link(factor, mix.inputs[2])
        factor = mix.outputs[0]
    ramp = nodes.new("ShaderNodeValToRGB")
    tones = ramp.color_ramp.elements
    tones[0].position = 0.39
    tones[1].position = 0.88
    for el, color in zip(
        [tones[0], tones.new(0.60), tones.new(0.70), tones[-1]],
        ["245a33", "6b9c32", "a2ba4d", "ede480"],
    ):
        blend = 0.13 + 0.18 * j
        el.color = tuple(
            a * (1 - blend) + b * blend for a, b in zip(s.rgb(color), s.rgb(base))
        )
    link(factor, ramp.inputs[0])
    bs = nodes.get("Principled BSDF")
    link(ramp.outputs[0], bs.inputs[0])
    # Haze increases continuously in valleys and across successive ridgelines.
    depth = nodes.new("ShaderNodeMapRange")
    depth.inputs[1].default_value = 18
    depth.inputs[2].default_value = 65
    depth.inputs[3].default_value = 0.015
    depth.inputs[4].default_value = 0.39
    link(nodes.new("ShaderNodeCameraData").outputs["View Distance"], depth.inputs[0])
    bs.inputs["Emission Color"].default_value = s.rgb("c5e7ef")
    link(depth.outputs[0], bs.inputs["Emission Strength"])
    return mat


def grove(j, ridge):
    rng = np.random.default_rng(88 + j)
    mats = [
        s.mat("Olive", tone, 0.78, emit=0.12 + j * 0.13)
        for tone in ("2e623e", "4d763d", "779851")
    ]
    import bmesh

    template = bmesh.new()
    bmesh.ops.create_icosphere(template, subdivisions=2, radius=1)
    template.verts.index_update()
    base = np.array([tuple(v.co) for v in template.verts])
    tri = np.array([[v.index for v in f.verts] for f in template.faces])
    template.free()
    verts, faces, colors = [], [], []

    def crown(pos, size, mat):
        faces.append(tri + len(verts) * len(base))
        verts.append(
            base * np.array(size) * rng.uniform(0.64, 1.32, (len(base), 1)) + pos
        )
        colors.extend([mats.index(mat)] * len(tri))

    for x0 in [-17, -9.5, -4.6, 3.1, 10, 16]:
        x0 += rng.uniform(-2, 2)
        for _ in range(rng.integers(5, 13)):
            x = x0 + rng.normal(0, 1.04)
            _, y, z = ridge(x / 135 + 0.5, rng.uniform(0.32, 0.57))
            h = rng.uniform(0.34, 0.94)
            s.tube((x, y, z + 0.19 * h), 0.014, h * 0.56, s.wood)
            for k in range(18):
                r = h * rng.uniform(0.085, 0.19)
                crown(
                    (
                        x + rng.normal(0, 0.088 * h),
                        y + rng.normal(0, 0.088 * h),
                        z + h * (0.32 + 0.025 * k),
                    ),
                    (r, r, r * 1.56),
                    mats[rng.integers(3)],
                )

    surface("Olives", np.vstack(verts), np.vstack(faces), mats, colors)


def garden(final=False):
    if s.frame == s.frames[7][0]:
        # Keep landscape behind the lockup and stone apron.
        for obj in s.scene.objects:
            if obj.type == "MESH" and obj.dimensions.x > 60:
                obj.hide_render = True
    soil = s.mat("Meadow floor", "74972d", 0.74, grain=22)
    s.grid(
        "Folded turf", 335, 296, lambda u, v: ground((u - 0.5) * 43, v * 39 - 10), soil
    )

    def path(u, v):
        y = v * 37 - 10
        x = trail(y) + (2 * u - 1) * half(y)
        return x, y, height(x, y) + 0.018

    dust = s.mat("Sand", "ead7ad", 0.88, grain=63)
    n = dust.node_tree.nodes
    link = dust.node_tree.links.new
    noise = n.new("ShaderNodeTexNoise")
    noise.inputs["Scale"].default_value = 7
    noise.inputs["Detail"].default_value = 7
    link(n.new("ShaderNodeTexCoord").outputs["Object"], noise.inputs[0])
    ramp = n.new("ShaderNodeValToRGB")
    ramp.color_ramp.elements[0].color = s.rgb("9d784d")
    ramp.color_ramp.elements[1].color = s.rgb("ffecc0")
    link(noise.outputs[0], ramp.inputs[0])
    link(ramp.outputs[0], n.get("Principled BSDF").inputs[0])
    s.grid("Limestone dust", 37, 435, path, dust)
    vertices = []
    faces = []
    for i in range(4200):
        y = s.rng.uniform(-7, 14)
        x = trail(y) + s.rng.choice([-1, 1]) * half(y) * (1 - s.rng.random() ** 2)
        z = height(x, y) + 0.022
        r = 0.005 + 0.024 * s.rng.random() ** 4
        k = len(vertices)
        vertices.extend(
            (
                (x - r, y, z),
                (x, y - r, z),
                (x + r, y, z),
                (x, y + r, z),
                (x, y, z + 0.5 * r),
            )
        )
        faces.extend((k + j, k + (j + 1) % 4, k + 4) for j in range(4))
    surface(
        "Gravel",
        vertices,
        np.array(faces),
        [s.mat("Ochre", "aa8866"), dust],
        np.repeat(np.arange(4200) % 2, 4),
    )
    for j, c in enumerate(("639144", "84ae65", "93b991", "adc9b0", "b9cfbc")):

        def ridge(u, v, j=j):
            x = (u - 0.5) * 135
            y = 15 + 6 * j + 9 * v
            return (
                x,
                y,
                -1.6
                + (sin(pi * v) ** 0.8)
                * (
                    3.4
                    + 0.61 * j
                    + 0.72 * sin(0.32 * x + 2.1 * j)
                    + 0.57 * cos(0.51 * x - 1.3 * j)
                ),
            )

        s.grid("Foothills", 232, 32, ridge, fields(j, c))
        if j < 3:
            grove(j, ridge)
    trees()
    grass(not final)
    pos = (14.39, 44, 4.32) if s.frame == s.frames[7][0] else (5.2, 44, 8.2)
    s.ball(pos, (2.18,) * 3, s.mat("Sol", "ffcb62", emit=9))


def ground(x, y):
    return x, y, height(x, y)


def gateway():
    s.daylight()
    garden()
    for j, c in enumerate(["013c3c", "076650", "199962", "86cb48", "d8ed72"]):
        m = s.mat("Enamel", c, 0.24, 0.32, emit=0.18)
        s.arch(0, -0.43 + j * 0.39, -0.27, 2.33 - j * 0.195, 2.91, 0.253, 0.53, m)
        s.arch(
            0, -0.70 + j * 0.39, -0.26, 2.335 - j * 0.195, 2.91, 0.022, 0.043, s.brass
        )
    s.camera((-1.42, -12.4, 1.62), (0.03, 0.44, 2.55), 39, 2.4)
