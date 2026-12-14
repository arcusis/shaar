# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
"""Final lighting, materials and camera settings, independent of the locked edit."""

import meadow
import motion as m
import stage as s


def daylight():
    w = s.scene.world
    w.use_nodes = True
    n = w.node_tree.nodes
    link = w.node_tree.links.new
    bg = n.get("Background")
    tex = n.new("ShaderNodeTexCoord")
    xyz = n.new("ShaderNodeSeparateXYZ")
    link(tex.outputs["Normal"], xyz.inputs[0])
    height = n.new("ShaderNodeMath")
    height.operation = "MULTIPLY"
    height.inputs[1].default_value = -2.8
    link(xyz.outputs[2], height.inputs[0])
    color = n.new("ShaderNodeValToRGB")
    ramp = color.color_ramp
    ramp.elements[0].color = s.rgb("fff6cb")
    ramp.elements[1].color = s.rgb("79cde9")
    ramp.elements.new(0.4).color = s.rgb("dff4ed")
    link(height.outputs[0], color.inputs[0])
    link(color.outputs[0], bg.inputs["Color"])
    bg.inputs[1].default_value = 1.28
    s.light("SUN", (7, 7, 5), (0, 0, 0), 5.4, "ffe5b5", 3.2)
    s.light("AREA", (-6, -5, 9), (0, 0, 2), 440, "e7faff", 8)
    s.atmosphere(0.0017)


def finish(scene):
    c = scene.cycles
    c.use_denoising = True
    c.denoiser = "OPENIMAGEDENOISE"
    c.denoising_input_passes = "RGB_ALBEDO_NORMAL"
    c.use_animated_seed = False
    c.seed = 17
    c.samples = 48 if "hero" in s.args else 24
    c.max_bounces = 4
    c.diffuse_bounces = 2
    c.glossy_bounces = 2
    c.volume_bounces = 1
    c.use_adaptive_sampling = True
    c.adaptive_threshold = 0.018
    if scene.objects.get("live") is not None and "hero" not in s.args:
        # Full-screen UI bypasses path lighting through DisplayRGB. Only the
        # narrow architectural surround needs indirect-light sampling.
        c.samples = 4
        c.adaptive_min_samples = 2
        c.adaptive_threshold = 0.02
    elif (
        scene.objects.get("wrong") is not None
        or scene.objects.get("meeting") is not None
    ):
        # The physical desk and moving call inset show more reflected light.
        c.samples = 8
        c.adaptive_min_samples = 3
        c.adaptive_threshold = 0.02
    scene.render.resolution_x, scene.render.resolution_y = (
        (1080, 1920) if "portrait" in s.args else (3840, 2160)
    )
    scene.render.resolution_percentage = (
        100 if "hero" in s.args or "portrait" in s.args else 50
    )
    scene.render.image_settings.compression = 12
    scene.render.motion_blur_shutter = 0.25
    scene.view_settings.exposure = 0.22
    scene.view_settings.look = "AgX - Medium High Contrast"
    displays(scene)


def enable():
    s.daylight = daylight
    s.garden = meadow.garden
    s.threshold = meadow.gateway
    m.direct_sun = lambda: None
    m.root = s.out / "quality"
    m.root.mkdir(exist_ok=True)


def displays(scene):
    # Keep the filtered primary ray emission separate from indirect light,
    # noisy reflections and the denoised, tone-mapped environment.
    import bpy

    mats = []
    for material in bpy.data.materials:
        if material.use_nodes:
            for n in material.node_tree.nodes:
                if n.type == "TEX_IMAGE" and n.image and n.image.source == "MOVIE":
                    mats.append((material, n))
    if not mats:
        return
    layer = scene.view_layers[0]
    for name, kind in (("DisplayRGB", "COLOR"), ("Coverage", "VALUE")):
        channel = layer.aovs.add()
        channel.name = name
        channel.type = kind
    layer.update_render_passes()
    for material, tex in mats:
        n = material.node_tree.nodes
        link = material.node_tree.links.new
        tex.interpolation = "Smart"
        color = n.new("ShaderNodeOutputAOV")
        color.aov_name = "DisplayRGB"
        rgb = tex.outputs["Color"]
        if material.name == "portal":
            tex.image_user.frame_start = 0
            tex.image_user.frame_duration = tex.image.frame_duration
            tex.image_user.use_auto_refresh = True
        if material.name == "wrong":
            # Preserve the intentional fade before the launch cut.
            fade = n.new("ShaderNodeVectorMath")
            fade.operation = "SCALE"
            link(rgb, fade.inputs[0])
            for f in range(209, 226):
                m.key(fade.inputs["Scale"], "default_value", 1 - m.ramp(f, 209, 225), f)
            rgb = fade.outputs[0]
        link(rgb, color.inputs["Color"])
        mask = n.new("ShaderNodeOutputAOV")
        mask.aov_name = "Coverage"
        mask.inputs["Value"].default_value = 1
        bs = n.get("Principled BSDF")
        if material.name != "wrong":
            bs.inputs["Emission Strength"].default_value = 1
    tree = bpy.data.node_groups.new(
        "Linear display over AgX environment", "CompositorNodeTree"
    )
    scene.compositing_node_group = tree
    tree.interface.new_socket(
        name="Image", in_out="OUTPUT", socket_type="NodeSocketColor"
    )
    node = tree.nodes.new
    link = tree.links.new
    end = node("NodeGroupOutput")
    raw = node("CompositorNodeRLayers")
    scene.view_settings.look = "None"
    scene.view_settings.view_transform = "Standard"
    scene.view_settings.exposure = 0
    prev = raw.outputs["Image"]
    for a, b in (("Linear Rec.709", "AgX Base sRGB"), ("sRGB", "Linear Rec.709")):
        lut = node("CompositorNodeConvertColorSpace")
        lut.from_color_space = a
        lut.to_color_space = b
        link(prev, lut.inputs["Image"])
        prev = lut.outputs[0]
    mix = node("ShaderNodeMix")
    mix.data_type = "RGBA"
    link(raw.outputs["Coverage"], mix.inputs[0])
    link(prev, mix.inputs[6])
    link(raw.outputs["DisplayRGB"], mix.inputs[7])
    link(mix.outputs[2], end.inputs[0])
    scene.render.motion_blur_shutter = 0.12
    scene.camera.data.dof.aperture_fstop = 7.1
