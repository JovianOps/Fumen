"""Models, textures and sounds for the palace shooter. The results are in demo/godot/game, so only run this to change them.

Usage: blender -b --factory-startup -P demo/make_game_assets.py -- [gun] [m4] [ak] [crate] [statue] [props] [partner] [textures] [sounds]
"""
import math
import random
import sys
import wave
from pathlib import Path

import bmesh
import bpy
import numpy as np
from mathutils import Matrix, Vector

HERE = Path(__file__).resolve().parent
OUT = HERE / "godot" / "game"
OUT.mkdir(exist_ok=True)
TAU = math.tau


# ---- Helpers. Models are built in Godot's axes (Y up, -Z forward) and turned at export. ----

def clear():
    bpy.ops.wm.read_factory_settings(use_empty=True)


def material(name, color, metallic=0.0, roughness=0.5):
    m = bpy.data.materials.get(name)
    if not m:
        m = bpy.data.materials.new(name)
        m.use_nodes = True
        b = m.node_tree.nodes["Principled BSDF"]
        b.inputs["Base Color"].default_value = (*color, 1)
        b.inputs["Metallic"].default_value = metallic
        b.inputs["Roughness"].default_value = roughness
    return m


def new(name, bm, mat=None, outward=True):
    me = bpy.data.meshes.new(name)
    if outward:
        bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    bm.to_mesh(me)
    bm.free()
    o = bpy.data.objects.new(name, me)
    bpy.context.scene.collection.objects.link(o)
    if mat:
        me.materials.append(mat)
    return o


def apply(o):
    """Bakes the modifiers into the mesh."""
    deps = bpy.context.evaluated_depsgraph_get()
    deps.update()
    me = bpy.data.meshes.new_from_object(o.evaluated_get(deps))
    o.modifiers.clear()
    o.data = me
    return o


def bevel(o, width, segments=2, angle=35):
    m = o.modifiers.new("bevel", "BEVEL")
    m.width, m.segments, m.limit_method, m.angle_limit = width, segments, "ANGLE", math.radians(angle)
    m.harden_normals = False
    return apply(o)


def cut(o, *tools, how="DIFFERENCE"):
    for t in tools:
        m = o.modifiers.new("cut", "BOOLEAN")
        m.object, m.operation, m.solver = t, how, "EXACT"
        apply(o)
        bpy.data.objects.remove(t)
    return o


def plate(name, outline, half, mat, x=0.0):
    """Extrudes a side view, a list of (z, y), to both sides of x."""
    bm = bmesh.new()
    a = [bm.verts.new((x - half, y, z)) for z, y in outline]
    b = [bm.verts.new((x + half, y, z)) for z, y in outline]
    bm.faces.new(a)
    bm.faces.new(b)
    n = len(outline)
    for i in range(n):
        bm.faces.new((a[i], a[(i + 1) % n], b[(i + 1) % n], b[i]))
    return new(name, bm, mat)


def block(name, center, size, mat=None, turn=None):
    bm = bmesh.new()
    bmesh.ops.create_cube(bm, size=1)
    m = Matrix.Translation(center) @ (turn or Matrix()) @ Matrix.Diagonal((*size, 1))
    bm.transform(m)
    return new(name, bm, mat)


def tube(name, a, b, r, mat=None, r2=None, n=24):
    a, b = Vector(a), Vector(b)
    bm = bmesh.new()
    bmesh.ops.create_cone(bm, cap_ends=True, segments=n, radius1=r, radius2=r if r2 is None else r2, depth=(b - a).length)
    bm.transform(Matrix.Translation((a + b) / 2) @ (b - a).to_track_quat("Z", "Y").to_matrix().to_4x4())
    return new(name, bm, mat)


def lathe(name, profile, mat, n=32):
    bm = bmesh.new()
    rings = [[bm.verts.new((r * math.cos(TAU * k / n), y, r * math.sin(TAU * k / n))) for k in range(n)] if r > 1e-6 else [bm.verts.new((0, y, 0))]
             for r, y in profile]
    for p, q in zip(rings, rings[1:]):
        for k in range(n):
            j = (k + 1) % n
            f = [p[k % len(p)], p[j % len(p)], q[j % len(q)], q[k % len(q)]]
            f = list(dict.fromkeys(f))
            if len(f) > 2:
                bm.faces.new(f)
    return new(name, bm, mat)


def merge(name, objects):
    bpy.ops.object.select_all(action="DESELECT")
    for o in objects:
        o.select_set(True)
    bpy.context.view_layer.objects.active = objects[0]
    if len(objects) > 1:
        bpy.ops.object.join()
    o = bpy.context.view_layer.objects.active
    o.name = o.data.name = name
    return o


def smooth(o, angle=40):
    bpy.ops.object.select_all(action="DESELECT")
    o.select_set(True)
    bpy.context.view_layer.objects.active = o
    bpy.ops.object.shade_smooth_by_angle(angle=math.radians(angle))
    return o


def export(file, texcoords=False):
    """texcoords also exports the textures made by bake()."""
    for o in bpy.context.scene.collection.all_objects:
        o.data.transform(Matrix.Rotation(math.pi / 2, 4, "X"))  # Y up to Blender's Z up; the exporter turns it back
        o.location = Matrix.Rotation(math.pi / 2, 3, "X") @ o.location
    bpy.ops.export_scene.gltf(filepath=str(OUT / file), export_format="GLB", export_yup=True, export_apply=True, export_animations=False,
                              export_texcoords=texcoords, export_image_format="JPEG", export_image_quality=92)
    print(file, sum(len(p.vertices) - 2 for o in bpy.context.scene.collection.all_objects for p in o.data.polygons), "triangles")


# ---- Surface detail: wear, weave, stitching and grain, baked into one set of textures per model. ----

KINDS = ("steel", "worn", "alloy", "brass", "helmet", "polymer", "pad", "rubber", "wood", "glove", "sleeve", "vest", "leather", "dot", "lens")
SURFACE = """
float fbm(point p) { return noise("perlin", p) + .5 * noise("perlin", p * 2.03) + .25 * noise("perlin", p * 4.1) + .125 * noise("perlin", p * 8.3); }
float line(float d, float w) { return 1 - smoothstep(w * .5, w, fabs(d)); }

// p in meters. hand: x how far a point faces the back of the hand (-1 palm to 1 back), y meters along the finger, z meters to the nearest joint.
shader surface_detail(point p = 0, normal n = 0, normal smoothed = 0, float ao = 1, int kind = 0, color base = 0, float metal = 0, float rough = .5, vector hand = 0,
    output color Color = 0, output color ORM = 0, output float Height = 0)
{
    float broad = fbm(p * 40), mid = fbm(p * 170), fine = noise("perlin", p * 900);
    float open = smoothstep(.35, .95, ao), hollow = 1 - open;
    float edge = smoothstep(.02, .22, 1 - dot(n, smoothed)) * smoothstep(.55, .85, ao);
    color c = base;
    float r = rough, m = metal, h = 0;
    if (kind <= 4) {
        float rub = smoothstep(.25, .75, edge * (1.05 + .9 * mid) + .16 * broad * edge);
        float scratch = 0;
        for (int i = 0; i < 3; i++) { // long thin scratches, each set in its own direction
            point q = rotate(p, .5 + 1.9 * i, point(0), point(1, .3 * i, .2)) * vector(900, 900, 26);
            scratch += smoothstep(.62, .74, noise("perlin", q + 31 * i)) * smoothstep(.05, .5, fbm(p * 55 + 9 * i));
        }
        color bare = kind == 2 ? color(.42, .42, .43) : kind == 3 ? color(.86, .60, .26) : color(.36, .35, .34);
        c *= 1 + .14 * broad + .06 * mid;
        c = mix(c, bare, clamp(.85 * rub + .35 * scratch * open, 0, 1));
        m = max(m, step(.5, .85 * rub + .35 * scratch * open));
        r = clamp(r + .16 * broad + .07 * mid + .10 * scratch - .10 * rub, .12, 1);
        color dust = color(.085, .070, .050);
        float d = clamp(hollow * (.35 + .25 * mid), 0, .5);
        c = mix(c, dust, d); r = mix(r, .92, d);
        h = .000012 * fine - .00003 * scratch;
    } else if (kind <= 7) {
        float pebble = noise("perlin", p * 1500) + .6 * noise("perlin", p * 700);
        c *= 1 + .20 * broad + .15 * mid;
        c = mix(c, base * 2.6 + .012, clamp(edge * (.6 + .7 * mid), 0, .8));
        r = clamp(r + .14 * broad + .06 * pebble - .16 * edge, .2, 1);
        float d = clamp(hollow * (.35 + .25 * mid), 0, .5);
        c = mix(c, color(.075, .062, .045), d); r = mix(r, .95, d);
        h = .00005 * pebble;
    } else if (kind == 8) {
        vector q = p * vector(1, 1, .06);
        float ring = fbm(q * 260 + .5 * fbm(p * 30)), pore = smoothstep(.35, .6, noise("perlin", p * vector(1700, 1700, 70)));
        c *= 1 + .55 * ring; c = mix(c, base * .22, .6 * pore);
        float dent = smoothstep(.42, .55, noise("perlin", p * 95)) * smoothstep(.0, .5, broad);
        c = mix(c, color(.42, .22, .10), clamp(edge * (.45 + .6 * mid), 0, .7)); c *= 1 - .35 * dent;
        r = clamp(r + .14 * broad + .15 * pore + .2 * edge, .22, 1);
        c = mix(c, color(.07, .05, .035), .7 * hollow); r = mix(r, .9, hollow);
        h = -.00006 * pore - .00025 * dent + .00002 * ring;
    } else if (kind == 9) {
        // Woven back, leather palm, a stitched seam between them, wrinkles at the joints.
        float seam = hand[0] + .06 + .05 * noise("perlin", p * 60);
        float palm = 1 - smoothstep(-.02, .02, seam);
        float knit = sin(hand[1] * 4200 + 1.4 * sin(p[0] * 2600)) * sin((p[0] + p[1]) * 2700);
        float grain = 1 - 2 * fabs(noise("perlin", p * 650)) - fabs(noise("perlin", p * 1300));
        float bend = exp(-pow(hand[2] / .0075, 2));
        float crease = bend * (1 - 2 * fabs(sin(hand[1] * 1500 + 2.6 * noise("perlin", p * 160))));
        color cloth = base * (1 + .30 * broad + .10 * mid + .16 * knit);
        color hide = base * color(.42, .38, .36) * (1 + .35 * broad + .22 * grain);
        c = mix(cloth, hide, palm);
        r = mix(.93, clamp(.62 + .20 * broad - .10 * grain, .35, .9), palm);
        h = mix(.00012 * knit, .00010 * grain, palm) + .00042 * crease * (1 - .5 * palm);
        c *= 1 + .22 * crease * bend;
        // The seam folds in; thread crosses it in short dashes on both sides.
        float fold = exp(-pow(seam / .055, 2)), dash = smoothstep(-.25, .15, sin(hand[1] * 2300));
        float thread = (line(seam - .15, .045) + line(seam + .15, .045)) * dash;
        h += -.00075 * fold + .00030 * thread;
        c = mix(c * (1 - .55 * fold), color(.36, .29, .20), .85 * clamp(thread, 0, 1));
        c = mix(c, color(.11, .085, .06), clamp(.65 * hollow + .22 * smoothstep(.15, .8, fbm(p * 28 + 5)), 0, .7));
        c = mix(c, c * 1.5, .5 * edge);
    } else if (kind <= 11) {
        // Ripstop: a fine weave with a thicker thread every few millimeters.
        float size = kind == 10 ? .0052 : .0036;
        vector q = abs(n[0]) > .7 ? vector(p[1], p[2], 0) : abs(n[1]) > .7 ? vector(p[0], p[2], 0) : vector(p[0], p[1], 0);
        q += .0010 * vector(noise("perlin", p * 45), noise("perlin", p * 45 + 7), 0);
        float grid = max(line(mod(q[0], size) - size * .5, .0005), line(mod(q[1], size) - size * .5, .0005));
        float weave = noise("perlin", p * 1100);
        float blot = smoothstep(.02, .12, fbm(p * 17 + 3)), blot2 = smoothstep(.16, .24, fbm(p * 23 + 11));
        c *= mix(1, .62, blot) * mix(color(1), color(1.35, 1.15, .85), blot2);
        c *= 1 + .20 * broad + .10 * mid + .22 * weave + .13 * grid;
        c = mix(c, c * 1.7 + .015, .6 * edge);
        c = mix(c, color(.09, .075, .055), .65 * hollow);
        r = clamp(r + .06 * broad, .7, 1);
        h = .00009 * weave + .00016 * grid;
    } else if (kind == 12) {
        float grain = 1 - 2 * fabs(noise("perlin", p * 520)) - fabs(noise("perlin", p * 1100));
        c *= 1 + .35 * broad + .20 * grain;
        c = mix(c, color(.30, .19, .11), clamp(edge * (.5 + .7 * mid), 0, .8));
        r = clamp(r + .18 * broad - .08 * grain, .28, 1);
        c = mix(c, color(.08, .06, .04), .6 * hollow);
        h = .00010 * grain;
    } else {
        r = clamp(r + .08 * broad, .04, 1);
    }
    Color = max(c, color(.004));
    ORM = color(ao, clamp(r, .04, 1), clamp(m, 0, 1));
    Height = h;
}
"""


def bake(size, larger=()):
    """Unwraps everything into one atlas and bakes color, roughness, metal and normals. Objects in larger get more pixels."""
    scene = bpy.context.scene
    objects = [o for o in scene.collection.all_objects if o.type == "MESH"]
    bpy.ops.object.select_all(action="DESELECT")
    for o in objects:
        o.select_set(True)
        for slot in o.material_slots:  # left by cutters
            slot.material = slot.material or next(m for m in o.data.materials if m)
        if not o.data.uv_layers:
            o.data.uv_layers.new(name="UVMap")
    bpy.context.view_layer.objects.active = objects[0]
    bpy.ops.object.mode_set(mode="EDIT")
    bpy.ops.mesh.select_all(action="SELECT")
    bpy.ops.uv.smart_project(angle_limit=math.radians(60), island_margin=0)
    bpy.ops.uv.average_islands_scale()
    bpy.ops.object.mode_set(mode="OBJECT")
    for o in objects:
        if o.name in larger:
            uv = np.empty(len(o.data.loops) * 2, np.float32)
            o.data.uv_layers.active.data.foreach_get("uv", uv)
            o.data.uv_layers.active.data.foreach_set("uv", uv * 1.6)
    bpy.ops.object.mode_set(mode="EDIT")
    bpy.ops.uv.select_all(action="SELECT")
    bpy.ops.uv.pack_islands(margin_method="FRACTION", margin=5 / size, rotate=True)
    bpy.ops.object.mode_set(mode="OBJECT")

    scene.render.engine = "CYCLES"
    scene.cycles.device = "CPU"
    scene.cycles.shading_system = True  # Open Shading Language
    scene.cycles.samples = 12
    scene.render.bake.margin = 8
    source = bpy.data.texts.new("surface.osl")
    source.write(SURFACE)
    images = {}
    for key in ("color", "orm", "normal"):
        images[key] = bpy.data.images.new(key, size, size)
        images[key].colorspace_settings.name = "sRGB" if key == "color" else "Non-Color"
    parts = []
    for m in {slot.material for o in objects for slot in o.material_slots}:
        t = m.node_tree
        old = t.nodes["Principled BSDF"].inputs
        color, metal, rough = (old[k].default_value for k in ("Base Color", "Metallic", "Roughness"))
        color, out = tuple(color), t.nodes["Material Output"]
        node = lambda kind: t.nodes.new("ShaderNode" + kind)
        detail, geo, soft, wide, ao, hand, bump = node("Script"), node("NewGeometry"), node("Bevel"), node("Bevel"), node("AmbientOcclusion"), node("Attribute"), node("Bump")
        detail.script = source
        detail.update()
        soft.inputs["Radius"].default_value, soft.samples = .0009, 8
        wide.inputs["Radius"].default_value, wide.samples = .0032, 8
        ao.inputs["Distance"].default_value, ao.only_local, ao.samples = .012, True, 12
        hand.attribute_name = "hand"
        for name, value in (("kind", KINDS.index(m.name)), ("base", color), ("metal", metal), ("rough", rough)):
            detail.inputs[name].default_value = value
        for a, b in ((geo.outputs["Position"], "p"), (geo.outputs["Normal"], "n"), (wide.outputs["Normal"], "smoothed"), (ao.outputs["AO"], "ao"), (hand.outputs["Vector"], "hand")):
            t.links.new(a, detail.inputs[b])
        bump.inputs["Distance"].default_value = 1
        t.links.new(detail.outputs["Height"], bump.inputs["Height"])
        t.links.new(soft.outputs["Normal"], bump.inputs["Normal"])
        shine, matte, target = node("Emission"), node("BsdfDiffuse"), node("TexImage")
        t.links.new(bump.outputs["Normal"], matte.inputs["Normal"])
        t.nodes.active = target
        parts.append((t, out, detail, shine, matte, target))
    for key, image in images.items():
        for t, out, detail, shine, matte, target in parts:
            target.image = image
            if key != "normal":
                t.links.new(detail.outputs["Color" if key == "color" else "ORM"], shine.inputs["Color"])
            t.links.new((matte if key == "normal" else shine).outputs[0], out.inputs["Surface"])
        bpy.ops.object.bake(type="NORMAL" if key == "normal" else "EMIT")

    skin = bpy.data.materials.new("baked")
    skin.use_nodes = True
    t = skin.node_tree
    b = t.nodes["Principled BSDF"]
    tex = {}
    for key, image in images.items():
        image.pack()
        tex[key] = t.nodes.new("ShaderNodeTexImage")
        tex[key].image = image
    split, bend = t.nodes.new("ShaderNodeSeparateColor"), t.nodes.new("ShaderNodeNormalMap")
    t.links.new(tex["color"].outputs["Color"], b.inputs["Base Color"])
    t.links.new(tex["orm"].outputs["Color"], split.inputs["Color"])
    t.links.new(split.outputs["Green"], b.inputs["Roughness"])
    t.links.new(split.outputs["Blue"], b.inputs["Metallic"])
    t.links.new(tex["normal"].outputs["Color"], bend.inputs["Color"])
    t.links.new(bend.outputs["Normal"], b.inputs["Normal"])
    for o in objects:
        o.data.materials.clear()
        o.data.materials.append(skin)
        o.data.polygons.foreach_set("material_index", np.zeros(len(o.data.polygons), np.int32))
        if "hand" in o.data.attributes:
            o.data.attributes.remove(o.data.attributes["hand"])


# ---- Pistol and gloved hands. The origin is the top of the grip; the bore runs along -Z at y = .03. ----

BORE = .031


# Hands: fingers as chains of joints, melted together and smoothed.
RIGHT = [  # chains of (x, y, z, radius)
    [(.0225, -.040, .055, .017), (.0215, -.026, .012, .0118), (.0185, -.0215, -.018, .0100), (.0120, -.0165, -.0405, .0086), (.0000, -.0155, -.0460, .0078)],
    [(.0230, -.050, .055, .016), (.0235, -.046, .008, .0118), (.0180, -.047, -.0205, .0104), (-.0020, -.048, -.0285, .0096), (-.0165, -.049, -.0195, .0088), (-.0205, -.050, -.002, .0080)],
    [(.0230, -.066, .058, .016), (.0235, -.065, .013, .0116), (.0180, -.0665, -.0160, .0102), (-.0020, -.0675, -.0240, .0094), (-.0165, -.0685, -.0150, .0086), (-.0205, -.0695, .002, .0078)],
    [(.0220, -.080, .062, .015), (.0225, -.0825, .020, .0104), (.0175, -.0850, -.0095, .0092), (-.0020, -.0860, -.0170, .0084), (-.0155, -.0870, -.0085, .0078), (-.0190, -.0875, .006, .0072)],
    [(.0160, -.030, .066, .0185), (-.0060, -.010, .057, .0140), (-.0185, .0000, .032, .0112), (-.0205, .0035, .0050, .0098), (-.0200, .0040, -.0160, .0085)],
    [(.0200, -.052, .066, .0235), (.0190, -.070, .078, .0260), (.0230, -.078, .105, .0290), (.0290, -.092, .150, .0300)],
]
LEFT = [
    [(-.0330, -.052, .030, .0165), (-.0330, -.0450, -.012, .0120), (-.0170, -.0445, -.0450, .0108), (.0060, -.0440, -.0500, .0100), (.0270, -.0430, -.0370, .0092), (.0345, -.0410, -.0160, .0084)],
    [(-.0330, -.064, .030, .0165), (-.0335, -.0640, -.008, .0118), (-.0170, -.0650, -.0400, .0106), (.0060, -.0650, -.0450, .0098), (.0270, -.0640, -.0320, .0090), (.0350, -.0620, -.0120, .0082)],
    [(-.0330, -.078, .032, .0160), (-.0330, -.0820, -.002, .0112), (-.0170, -.0840, -.0320, .0100), (.0060, -.0845, -.0370, .0092), (.0260, -.0835, -.0250, .0086), (.0340, -.0815, -.0060, .0078)],
    [(-.0320, -.038, .028, .0160), (-.0310, -.0270, -.014, .0114), (-.0200, -.0400, -.0560, .0100), (.0020, -.0420, -.0640, .0092), (.0200, -.0420, -.0520, .0086)],
    [(-.0320, -.040, .040, .0180), (-.0290, -.0180, .018, .0140), (-.0275, -.0060, -.012, .0115), (-.0240, -.0010, -.0360, .0100), (-.0215, .0010, -.0540, .0086)],
    [(-.0350, -.062, .040, .0235), (-.0420, -.072, .062, .0255), (-.0560, -.084, .098, .0285), (-.0800, -.104, .150, .0300)],
]


def hand_map(o, chains, out):
    """Stores where each point sits on its finger, for the seams and wrinkles in SURFACE."""
    co = np.empty(len(o.data.vertices) * 3, np.float32)
    o.data.vertices.foreach_get("co", co)
    co = co.reshape(-1, 3)
    best, value = np.full(len(co), 1e9), np.zeros((len(co), 3), np.float32)
    for k, chain in enumerate(chains):
        pts, r = np.array([q[:3] for q in chain]), np.array([q[3] for q in chain])
        d = np.diff(pts, axis=0)
        size = np.linalg.norm(d, axis=1)
        d /= size[:, None]
        curl = np.sum(np.cross(d[:-1], d[1:]), 0)
        start = np.concatenate([[0], np.cumsum(size)])
        for i in range(len(d)):
            back = np.array(out) if k == len(chains) - 1 else np.cross(d[i], curl)
            back = back - d[i] * np.dot(back, d[i])
            back /= np.linalg.norm(back)
            f = np.clip((co - pts[i]) @ d[i] / size[i], 0, 1)
            off = co - (pts[i] + f[:, None] * (d[i] * size[i]))
            radius = r[i] + (r[i + 1] - r[i]) * f
            near = np.linalg.norm(off, axis=1) / radius
            along = start[i] + f * size[i]
            joint = np.abs(along[:, None] - start[1:-1]).min(1) if k < len(chains) - 1 else np.full(len(co), .1)
            hit = near < best
            best[hit] = near[hit]
            value[hit] = np.stack([off @ back / radius, along, joint], 1)[hit]
    o.data.attributes.new("hand", "FLOAT_VECTOR", "POINT").data.foreach_set("vector", value.ravel())


def arms(pairs):
    glove = material("glove", (.25, .185, .115), 0, .8)
    sleeve = material("sleeve", (.17, .165, .105), 0, .92)
    pad = material("pad", (.028, .027, .026), 0, .55)
    for name, chains, elbow, out in pairs:
        out = Vector(out).normalized()
        bm = bmesh.new()
        for chain in chains:
            for p, q in zip(chain, chain[1:]):
                a, b = Vector(p[:3]), Vector(q[:3])
                steps = max(2, int((b - a).length / .003))
                for i in range(steps + 1):
                    f = i / steps
                    bmesh.ops.create_icosphere(bm, subdivisions=2, radius=p[3] + (q[3] - p[3]) * f, matrix=Matrix.Translation(a.lerp(b, f)))
        hand = new(name, bm, glove)
        for kind, value in (("REMESH", .0014), ("SMOOTH", 4)):
            m = hand.modifiers.new(kind, kind)
            if kind == "REMESH":
                m.mode, m.voxel_size = "VOXEL", value
            else:
                m.factor, m.iterations = .5, value
        apply(hand)
        d = hand.modifiers.new("d", "DECIMATE")
        d.ratio = min(1.0, 14000 / max(1, len(hand.data.polygons) * 2))
        apply(hand)
        hand.data.materials.clear()
        hand.data.materials.append(glove)
        hand_map(hand, chains, out)
        # Molded guards on the back of the first two finger bones and across the knuckles.
        extra = []
        knuckles = []
        for chain in chains[1:4] if name == "RightHand" else chains[:4]:
            pts = [Vector(q[:3]) for q in chain]
            dirs = [(q - p).normalized() for p, q in zip(pts, pts[1:])]
            curl = sum((p.cross(q) for p, q in zip(dirs, dirs[1:])), Vector())
            for i in range(min(2, len(dirs))):
                back = dirs[i].cross(curl).normalized()
                r = (chain[i][3] + chain[i + 1][3]) / 2
                turn = Matrix((dirs[i].cross(back), back, dirs[i])).transposed().to_4x4()
                length = (pts[i + 1] - pts[i]).length
                for f, l in ((.42, .30), (.76, .22)) if i else ((.80, .24),):
                    guard = block("pad", pts[i] + dirs[i] * length * f + back * r * .97, (r * 1.05, .0046, length * l), pad, turn)
                    extra.append(bevel(guard, .0021, 3))
                if i == 0:
                    knuckles.append(pts[0].lerp(pts[1], .30) + back * r * .98)
        # Folded sleeve down to the elbow, over a cuff with a strap.
        w = Vector(chains[-1][-1][:3])
        axis = (Vector(elbow) - w).normalized()
        side = axis.cross(Vector((0, 1, 0))).normalized()
        up = side.cross(axis)
        length = (Vector(elbow) - w).length
        bm = bmesh.new()
        rings = []
        for i in range(110):
            f = i / 109
            ring = []
            for k in range(56):
                a = TAU * k / 56
                fold = math.sin(f * 34 + 2.5 * math.sin(a + f * 9) + a) * (.5 + .5 * math.sin(a * 2 + f * 17)) + .5 * math.sin(f * 71 + 3 * math.sin(a * 2 + 1))
                r = .037 + .020 * f + .0030 * fold * min(1, f * 7)
                if f < .02:
                    r = .0335 + .0035 * math.sqrt(f / .02)  # rolled hem
                elif .055 < f < .068:
                    r -= .0012  # hem stitching
                ring.append(bm.verts.new(w + axis * (f * length - .012) + (side * math.cos(a) + up * math.sin(a)) * r))
            rings.append(ring)
        for p, q in zip(rings, rings[1:]):
            for k in range(56):
                bm.faces.new((p[k], p[(k + 1) % 56], q[(k + 1) % 56], q[k]))
        arm = new("arm", bm, sleeve)
        p, q = Vector(chains[-1][-2][:3]), w
        d, r = (q - p).normalized(), chains[-1][-2][3]
        at = p.lerp(q, .35)
        strap = bevel(tube("strap", at - d * .010, at + d * .010, r + .0026, pad, n=36), .0014, 2)
        flat = (out - d * out.dot(d)).normalized()
        tab = bevel(block("tab", at + flat * (r + .0030), (.026, .0045, .017), pad, Matrix((d.cross(flat), flat, d)).transposed().to_4x4()), .0014, 2)
        smooth(merge(name, [hand, arm, strap, tab] + extra), 60)


def gun():
    clear()
    steel = material("steel", (.035, .037, .042), .9, .36)
    worn = material("worn", (.32, .32, .33), 1, .28)
    polymer = material("polymer", (.018, .018, .02), 0, .62)
    dot = material("dot", (.8, .85, .75), 0, .5)

    slide = plate("slide", [(.030, .014), (.030, .040), (.026, .0455), (-.150, .0455), (-.156, .041), (-.156, .014)], .0128, steel)
    bevel(slide, .0022, 3)
    cuts = [block("c", (s * .0135, .031, z), (.0022, .026, .0019), turn=Matrix.Rotation(-.18, 4, "X")) for s in (-1, 1)
            for z in [.022 - .0042 * i for i in range(7)] + [-.128 - .0042 * i for i in range(5)]]
    cuts += [block("c", (.008, .043, -.052), (.020, .016, .044)), tube("c", (0, BORE, -.17), (0, BORE, -.13), .0074), tube("c", (0, .019, -.17), (0, .019, -.13), .0042)]
    cut(slide, *cuts)
    bevel(slide, .0004, 1, 50)
    sights = [plate("s", [(-.146, .045), (-.146, .0515), (-.141, .0515), (-.137, .045)], .0018, polymer)]
    for s in (-1, 1):
        sights.append(plate("s", [(.018, .045), (.020, .0520), (.0255, .0520), (.0255, .045)], .0032, polymer, s * .0056))
        sights.append(tube("s", (s * .0056, .0495, .0254), (s * .0056, .0495, .0258), .0011, dot, n=12))
    sights.append(tube("s", (0, .0493, -.1415), (0, .0493, -.1405), .0012, dot, n=12))
    smooth(merge("Slide", [slide] + sights), 30)

    barrel = tube("b", (0, BORE, -.1595), (0, BORE, -.030), .0068, worn, n=32)
    cut(barrel, tube("c", (0, BORE, -.17), (0, BORE, -.12), .0045))
    chamber = block("b", (0, .0335, -.052), (.0185, .0195, .042), worn)
    bevel(chamber, .001)
    rod = tube("b", (0, .019, -.1575), (0, .019, -.10), .0032, polymer, n=16)
    smooth(merge("Barrel", [barrel, chamber, rod]), 30)

    # Frame: dust cover, trigger guard and raked grip in one side view.
    frame = plate("frame", [(.034, .0135), (.040, .008), (.036, .000), (.0285, -.010), (.031, -.030), (.0385, -.058), (.0465, -.090), (.0455, -.0955),
                            (-.0015, -.0985), (-.0055, -.093), (-.013, -.060), (-.018, -.037), (-.0215, -.0335), (-.062, -.0335), (-.068, -.029), (-.0695, .000),
                            (-.148, .000), (-.151, .004), (-.151, .0135)], .0122, polymer)
    hole = plate("c", [(-.0215, -.003), (-.020, -.018), (-.024, -.0275), (-.030, -.0285), (-.058, -.0285), (-.0625, -.025), (-.0635, -.003)], .05, None)
    bevel(hole, .0035, 3)
    cut(frame, hole)
    bevel(frame, .0034, 3, 40)
    rails = [block("c", (s * .0122, .0035, -.083 - .012 * i), (.004, .012, .005)) for s in (-1, 1) for i in range(5)]
    cut(frame, *rails)
    grips = []
    for s in (-1, 1):  # stippled side panels
        bm = bmesh.new()
        for i in range(8):
            for j in range(16):
                y = -.022 - .0043 * j
                z = .0045 + (-.022 - y) * .235 + (i - 3.5) * .0038 + (j % 2) * .0019
                bmesh.ops.create_cone(bm, cap_ends=True, segments=4, radius1=.0019, radius2=.0008, depth=.0014,
                                      matrix=Matrix.Translation((s * .0126, y, z)) @ Matrix.Rotation(s * math.pi / 2, 4, "Y"))
        grips.append(new("g", bm, polymer))
    for s in (-1, 1):
        lever = plate("l", [(.012, .006), (.012, .0105), (-.012, .0105), (-.016, .0085), (-.012, .006)], .0012, steel, s * .0130)
        grips.append(bevel(lever, .0006, 2))
        grips.append(tube("l", (s * .0115, .006, -.033), (s * .0131, .006, -.033), .0024, steel, n=16))
    grips.append(tube("l", (-.0145, -.0185, -.0125), (-.011, -.0185, -.0125), .0042, steel, n=20))
    smooth(merge("Frame", [frame] + grips), 32)

    trigger = plate("Trigger", [(-.032, -.002), (-.0335, -.012), (-.038, -.0225), (-.0405, -.0225), (-.0395, -.012), (-.041, -.002)], .0036, polymer)
    smooth(bevel(trigger, .0012, 3), 40)
    mag = plate("m", [(.0225, -.02), (.0425, -.0955), (.0010, -.0975), (-.0135, -.02)], .0095, steel)
    bevel(mag, .002, 2)
    base = plate("m", [(.0470, -.0955), (.0480, -.1035), (-.0060, -.1060), (-.0040, -.0985)], .0125, polymer)
    bevel(base, .002, 2)
    top = [tube("m", (0, -.0165, -.012), (0, -.0165, .012), .0048, material("brass", (.72, .43, .13), 1, .28), n=20)]
    smooth(merge("Magazine", [mag, base] + top), 32)

    arms((("RightHand", RIGHT, (.075, -.185, .42), (1, .25, 0)), ("LeftHand", LEFT, (-.225, -.215, .40), (-1, .25, 0))))
    bake(2048, ("RightHand", "LeftHand"))
    export("gun.glb", True)


# ---- Rifles. Same origin and right hand as the pistol: the top of the grip. ----

def grip_and_guard(mat):
    """Pistol grip with a trigger guard, shaped so that the pistol's right hand fits."""
    grip = plate("g", [(.030, .004), (.031, -.030), (.0385, -.058), (.0465, -.090), (.0445, -.0965), (.004, -.0985), (-.0035, -.093), (-.011, -.060), (-.016, -.030), (-.014, .004)], .0125, mat)
    bevel(grip, .0055, 3, 40)
    guard = plate("g", [(-.012, -.031), (-.062, -.0335), (-.070, -.028), (-.072, .004), (-.067, .004), (-.0655, -.025), (-.060, -.0285), (-.012, -.026)], .0055, mat)
    return [grip, bevel(guard, .0012, 2)]


def trigger(mat):
    t = plate("Trigger", [(-.032, .002), (-.0335, -.010), (-.038, -.0215), (-.0405, -.0215), (-.0395, -.010), (-.041, .002)], .0032, mat)
    smooth(bevel(t, .0012, 3), 40)


def curved_magazine(path, half, depth, mat, ribs):
    """Boxes swept along (z, y, angle) points, melted into one curved box."""
    bm = bmesh.new()
    rings = []
    for z, y, a in path:
        c, d = Vector((0, y, z)), Vector((0, math.sin(a), math.cos(a)))
        rings.append([bm.verts.new(c + Vector((x, 0, 0)) + d * k) for x, k in ((-half, -depth), (half, -depth), (half, depth), (-half, depth))])
    bm.faces.new(rings[0])
    bm.faces.new(rings[-1])
    for p, q in zip(rings, rings[1:]):
        for k in range(4):
            bm.faces.new((p[k], p[(k + 1) % 4], q[(k + 1) % 4], q[k]))
    parts = [bevel(new("m", bm, mat), .0025, 2, 50)]
    for x in ribs:
        for p, q in zip(path, path[1:]):
            a, b = Vector((0, p[1], p[0])), Vector((0, q[1], q[0]))
            m, d = (a + b) / 2, Vector((0, math.sin(p[2]), math.cos(p[2])))
            parts.append(block("m", m + d * x, (half * 2 + .0022, (b - a).length * 1.02, .0045), mat, Matrix.Rotation(-(p[2] + q[2]) / 2, 4, "X")))
    return parts


def support_hand(cy, z):
    """Left hand under a handguard whose axis is at height cy, with the middle finger at z."""
    chains = []
    for i, (r, reach) in enumerate(((.0112, 1.0), (.0116, 1.08), (.0110, 1.04), (.0098, .92))):
        points = []
        for k, deg in enumerate((205, 250, 300, 345, 345 + 45 * reach)):
            a = math.radians(deg)
            points.append((.0405 * math.cos(a), cy + .0415 * math.sin(a), z - .030 + .0215 * i, r - .0006 * k))
        chains.append(points)
    chains.append([(-.026, cy - .040, z + .055, .018), (-.040, cy - .016, z + .025, .0135), (-.040, cy + .010, z - .004, .0115), (-.033, cy + .029, z - .024, .0095)])
    chains.append([(-.028, cy - .036, z - .025, .0135), (-.026, cy - .044, z + .03, .0185), (-.034, cy - .056, z + .075, .0245), (-.052, cy - .078, z + .12, .0275), (-.078, cy - .105, z + .17, .0295)])
    return ("LeftHand", chains, (-.225, -.235, .10), (-.8, -.6, 0))


def m4():
    """M4A1-S: short carbine with a long suppressor."""
    clear()
    steel = material("steel", (.040, .042, .046), .85, .42)
    alloy = material("alloy", (.050, .052, .057), 0, .46)
    polymer = material("polymer", (.022, .022, .024), 0, .6)
    dot = material("dot", (.8, .85, .75), 0, .5)
    bore = .060
    lower = plate("b", [(.052, .010), (.058, .030), (.056, .046), (-.166, .046), (-.166, .018), (-.158, -.030), (-.092, -.034), (-.084, .002), (.030, .000)], .0135, alloy)
    bevel(lower, .003, 3)
    upper = plate("b", [(.058, .046), (.058, .074), (.050, .082), (-.168, .082), (-.172, .076), (-.172, .046)], .0150, alloy)
    bevel(upper, .005, 3)
    cut(upper, block("c", (.013, .062, -.070), (.014, .016, .062)))
    body = [lower, upper] + grip_and_guard(polymer)
    rail = [block("r", (0, .0845, -.057), (.0125, .006, .222), alloy)] + [block("r", (0, .0885, .048 - .0102 * i), (.0205, .0048, .0052), alloy) for i in range(22)]
    body += rail
    # Collapsible stock on its tube.
    body.append(tube("s", (0, bore, .055), (0, bore, .235), .0142, steel, n=28))
    body.append(tube("s", (0, bore, .056), (0, bore, .066), .0205, steel, n=28))
    stock = plate("s", [(.128, .076), (.265, .080), (.272, .074), (.274, -.052), (.268, -.058), (.250, -.050), (.196, .022), (.132, .036)], .0150, polymer)
    cut(stock, plate("c", [(.200, .036), (.250, .040), (.250, -.028)], .05, None))
    body += [bevel(stock, .005, 3), bevel(block("s", (0, .012, .277), (.034, .134, .010), polymer), .003, 2)]
    # Handguard, gas block, barrel and suppressor.
    guard = lathe("h", [(0, 0), (.0285, 0), (.0305, .006), (.0290, .014), (.0270, .232), (.0285, .240), (.0250, .246), (0, .246)], polymer, 20)
    guard.data.transform(Matrix.Translation((0, bore, -.172)) @ Matrix.Rotation(-math.pi / 2, 4, "X"))
    slots = [block("c", (0, bore, -.205 - .024 * i), (.10, .006, .013), None, Matrix.Rotation(a, 4, "Z")) for i in range(8) for a in (math.pi / 4, -math.pi / 4)]
    slots = merge("c", slots)
    body.append(cut(guard, slots))
    body.append(tube("h", (0, bore, -.166), (0, bore, -.415), .0215, steel, n=24))
    body.append(tube("h", (0, bore, -.41), (0, bore, -.480), .0092, steel, n=24))
    front = plate("f", [(-.424, .050), (-.428, .086), (-.438, .112), (-.446, .112), (-.450, .086), (-.462, .050)], .0085, steel)
    body += [bevel(front, .002, 2), tube("f", (0, .106, -.4425), (0, .1215, -.4425), .0011, steel, n=10)]
    body += [bevel(block("f", (s * .0075, .1165, -.442), (.0022, .018, .011), steel), .0008, 1) for s in (-1, 1)]
    can = lathe("q", [(0, 0), (.0135, 0), (.0190, .006), (.0190, .030), (.0180, .032), (.0180, .036), (.0190, .038), (.0190, .172), (.0165, .178), (.0055, .178), (.0050, .150), (0, .150)], polymer, 36)
    can.data.transform(Matrix.Translation((0, bore, -.472)) @ Matrix.Rotation(-math.pi / 2, 4, "X"))
    body.append(can)
    # Rear sight: a folding aperture.
    ring = lathe("a", [(.0032, -.001), (.0070, -.001), (.0070, .001), (.0032, .001), (.0032, -.001)], steel, 24)
    ring.data.transform(Matrix.Translation((0, .1180, .030)) @ Matrix.Rotation(math.pi / 2, 4, "X"))
    body += [ring, bevel(block("a", (0, .0935, .030), (.024, .010, .022), steel), .002, 2)] + [bevel(block("a", (s * .0085, .106, .030), (.0035, .026, .006), steel), .001, 1) for s in (-1, 1)]
    # Controls.
    body += [bevel(block("l", (s * .0145, .020, .010), (.003, .006, .022), steel), .001, 1) for s in (-1, 1)] + [tube("l", (.012, .014, -.088), (.0165, .014, -.088), .005, steel, n=16)]
    body += [bevel(block("l", (-.0148, .032, -.086), (.004, .026, .008), steel), .001, 1), tube("l", (.012, .060, -.018), (.024, .054, -.004), .0065, steel, n=16)]
    smooth(merge("Body", body), 32)
    bolt = [bevel(block("b", (.0095, .062, -.070), (.008, .0145, .070), steel), .002, 2), bevel(block("b", (0, .0775, .066), (.030, .006, .012), steel), .0015, 2)]
    smooth(merge("Slide", bolt), 35)
    trigger(steel)
    mag = curved_magazine([(-.125, -.010, 0), (-.126, -.075, .03), (-.133, -.125, .14), (-.145, -.168, .24)], .0108, .0300, alloy, (-.012, .010))
    mag.append(bevel(block("m", (0, -.171, -.146), (.0245, .008, .067), polymer, Matrix.Rotation(-.24, 4, "X")), .002, 2))
    smooth(merge("Magazine", mag), 35)
    arms((("RightHand", RIGHT, (.075, -.185, .42), (1, .25, 0)), support_hand(bore, -.300)))
    bake(2048, ("RightHand", "LeftHand"))
    export("m4.glb", True)


def ak():
    """AK-47: stamped receiver, wooden furniture, curved magazine."""
    clear()
    steel = material("steel", (.036, .036, .038), .85, .38)
    wood = material("wood", (.30, .105, .030), 0, .42)
    dark = material("polymer", (.030, .022, .018), 0, .5)
    bore = .056
    receiver = plate("b", [(.066, .006), (.070, .030), (.066, .050), (-.170, .050), (-.170, .004), (-.150, .000), (.030, .000)], .0145, steel)
    bevel(receiver, .0022, 2)
    cover = lathe("b", [(0, 0), (.0150, 0), (.0160, .004), (.0160, .196), (.0145, .200), (0, .200)], steel, 28)
    cover.data.transform(Matrix.Translation((0, .060, .056)) @ Matrix.Rotation(-math.pi / 2, 4, "X"))
    cut(cover, block("c", (.014, .0615, -.052), (.014, .012, .080)))
    body = [receiver, cover] + [bevel(block("b", (0, .0755, .040 - .022 * i), (.0215, .003, .006), steel), .001, 1) for i in range(8)]
    body += grip_and_guard(dark)
    body += [tube("b", (s * .0135, y, z), (s * .0157, y, z), .0026, steel, n=12) for s in (-1, 1) for y, z in ((.012, .045), (.030, .050), (.010, -.082), (.012, -.155), (.036, -.158))]
    lever = plate("l", [(.012, .020), (.006, .028), (-.040, .040), (-.100, .046), (-.100, .041), (-.040, .032), (.000, .016)], .0010, steel, .0158)
    body.append(lever)
    stock = plate("s", [(.060, .006), (.060, .048), (.110, .044), (.292, .022), (.300, .014), (.304, -.086), (.297, -.094), (.200, -.056), (.105, -.008)], .0165, wood)
    body += [bevel(stock, .009, 4), bevel(block("s", (0, -.036, .3035), (.031, .112, .006), steel, Matrix.Rotation(-.04, 4, "X")), .002, 2)]
    low = plate("h", [(-.168, .044), (-.168, .012), (-.200, .006), (-.300, .010), (-.352, .024), (-.356, .046)], .0215, wood)
    bevel(low, .010, 4)
    high = lathe("h", [(0, 0), (.0150, 0), (.0190, .008), (.0185, .080), (.0190, .126), (.0145, .134), (0, .134)], wood, 28)
    high.data.transform(Matrix.Translation((0, .0785, -.206)) @ Matrix.Rotation(-math.pi / 2, 4, "X"))
    body += [low, high]
    body += [tube("h", (0, .0785, -.336), (0, .0785, -.420), .0092, steel, n=20), tube("h", (0, bore, -.17), (0, bore, -.590), .0085, steel, n=24)]
    body += [bevel(block("h", (0, .040, -.361), (.040, .040, .012), steel), .003, 2), bevel(plate("h", [(-.405, .044), (-.405, .090), (-.425, .092), (-.452, .066), (-.452, .044)], .0105, steel), .003, 2)]
    body.append(tube("h", (0, .034, -.35), (0, .034, -.575), .0028, steel, n=10))  # cleaning rod
    rear = plate("a", [(-.170, .050), (-.170, .088), (-.180, .094), (-.206, .090), (-.208, .050)], .0125, steel)
    body += [bevel(rear, .003, 2)] + [block("a", (s * .0058, .1000, -.170), (.0070, .0095, .005), steel) for s in (-1, 1)] + [block("a", (0, .0935, -.186), (.0150, .0045, .038), steel, Matrix.Rotation(.05, 4, "X"))]
    post = plate("a", [(-.530, .044), (-.534, .088), (-.542, .092), (-.554, .092), (-.560, .044)], .0085, steel)
    body += [bevel(post, .002, 2), tube("a", (0, .088, -.548), (0, .1020, -.548), .0012, steel, n=10)]
    ears = lathe("a", [(.0098, -.005), (.0116, -.005), (.0116, .005), (.0098, .005), (.0098, -.005)], steel, 28)
    ears.data.transform(Matrix.Translation((0, .1000, -.548)) @ Matrix.Rotation(math.pi / 2, 4, "X"))
    cut(ears, block("c", (0, .1130, -.548), (.012, .012, .03)))
    body.append(ears)
    brake = tube("q", (0, bore, -.585), (0, bore, -.622), .0115, steel, n=28)
    cut(brake, block("c", (.008, bore + .012, -.622), (.05, .03, .022), None, Matrix.Rotation(.6, 4, "X")), tube("c", (0, bore, -.64), (0, bore, -.60), .0050))
    body.append(brake)
    smooth(merge("Body", body), 32)
    bolt = [bevel(block("b", (.0100, .0615, -.052), (.009, .0105, .084), steel), .002, 2), tube("b", (.012, .0615, -.080), (.036, .0640, -.080), .0036, steel, n=14), new("b", _ball(Vector((.037, .0640, -.080)), .0050), steel)]
    smooth(merge("Slide", bolt), 40)
    trigger(steel)
    path = [(-.118 - .30 * (1 - math.cos(a)), .004 - .30 * math.sin(a), a * .95) for a in [.74 * k / 9 for k in range(10)]]
    mag = curved_magazine(path, .0125, .0300, steel, (-.016, .0, .016))
    smooth(merge("Magazine", mag), 35)
    arms((("RightHand", RIGHT, (.075, -.185, .42), (1, .25, 0)), support_hand(.036, -.265)))
    bake(2048, ("RightHand", "LeftHand"))
    export("ak.glb", True)


def crate():
    """The first team's supply crate, with a page on top."""
    clear()
    random.seed(2)
    wood = material("wood", (.23, .15, .075), 0, .85)
    steel = material("steel", (.10, .10, .095), .8, .5)
    paper = material("paper", (.74, .67, .50), 0, .95)
    parts = []
    for side in (-1, 1):
        for i in range(3):
            y = .055 + .105 * i
            parts.append(block("w", (0, y, side * .20), (.74, .098, .020), wood))
            parts.append(block("w", (side * .36, y, 0), (.020, .098, .38), wood))
        parts += [block("w", (x, .16, side * .218), (.055, .315, .018), wood) for x in (-.26, .26)]
        parts.append(block("w", (side * .382, .20, 0), (.026, .030, .20), wood))
    parts += [block("w", (0, .330, -.165 + .110 * i), (.80, .022, .104), wood, Matrix.Rotation(random.uniform(-.012, .012), 4, "Y")) for i in range(4)]
    parts.append(block("w", (0, .012, 0), (.72, .02, .38), wood))
    parts = [bevel(p, .004, 2) for p in parts]
    parts += [bevel(block("w", (x, .285, .222), (.05, .075, .012), steel), .003, 2) for x in (-.14, .14)]
    smooth(merge("Crate", parts), 40)
    bm = bmesh.new()
    n = 10
    grid = [[bm.verts.new(((i / n - .5) * .21, .3425 + .010 * (abs(i / n - .5) * 2) ** 3 + .004 * math.sin(j * .9 + i * .3) ** 2, (j / n - .5) * .297)) for j in range(n + 1)] for i in range(n + 1)]
    for i in range(n):
        for j in range(n):
            bm.faces.new((grid[i][j], grid[i][j + 1], grid[i + 1][j + 1], grid[i + 1][j]))
    page = new("Page", bm, paper)
    page.data.transform(Matrix.Rotation(.3, 4, "Y"))
    smooth(page, 60)
    export("crate.glb")


# ---- Fracture: cells around random points, closed with rough inner faces. ----

def fracture(source, points, inner, prefix, rough):
    pieces = []
    for i, p in enumerate(points):
        bm = bmesh.new()
        bm.from_mesh(source.data)
        for q in sorted(points, key=lambda q: (q - p).length)[1:]:
            middle, n = (p + q) / 2, (q - p).normalized()
            if max(((v.co - middle).dot(n) for v in bm.verts), default=-1) < 0:
                continue
            r = bmesh.ops.bisect_plane(bm, geom=bm.verts[:] + bm.edges[:] + bm.faces[:], dist=1e-6, plane_co=middle, plane_no=n, clear_outer=True)
            edges = [e for e in r["geom_cut"] if isinstance(e, bmesh.types.BMEdge)]
            if edges:
                for f in bmesh.ops.triangle_fill(bm, edges=edges, use_beauty=True, use_dissolve=False)["geom"]:
                    if isinstance(f, bmesh.types.BMFace):
                        f.material_index = 1
                        f.normal_update()
                        if f.normal.dot(n) < 0:
                            f.normal_flip()
            if not bm.faces:
                break
        if len(bm.faces) < 4:
            bm.free()
            continue
        for f in bm.faces:
            f.smooth = f.material_index == 0
        for e in bm.edges:
            e.smooth = len(e.link_faces) == 2 and e.calc_face_angle(4) < .7
        if rough:
            # Break up the flat cuts.
            for _ in range(2):
                inner_edges = [e for e in bm.edges if e.calc_length() > rough * 3 and all(f.material_index == 1 for f in e.link_faces)]
                bmesh.ops.subdivide_edges(bm, edges=inner_edges, cuts=1, use_grid_fill=True)
            for v in bm.verts:
                if v.link_faces and all(f.material_index == 1 for f in v.link_faces):
                    v.co += Vector([random.uniform(-rough, rough) for _ in range(3)])
        bmesh.ops.triangulate(bm, faces=bm.faces)
        bm.normal_update()
        uv = bm.loops.layers.uv.verify()  # meters along the main axis, as in make_palace.py
        for f in bm.faces:
            n = [abs(c) for c in f.normal]
            i, j = ((2, 1), (0, 2), (0, 1))[n.index(max(n))]
            for corner in f.loops:
                corner[uv].uv = (corner.vert.co[i], corner.vert.co[j])
        lo = Vector([min(v.co[k] for v in bm.verts) for k in range(3)])
        hi = Vector([max(v.co[k] for v in bm.verts) for k in range(3)])
        middle = (lo + hi) / 2
        bm.transform(Matrix.Translation(-middle))
        o = new(f"{prefix}{len(pieces):02d}", bm, outward=False)
        o.data.materials.append(source.data.materials[0])
        o.data.materials.append(inner)
        o.location = middle
        pieces.append(o)
    bpy.data.objects.remove(source)
    return pieces


def statue():
    """The palace statue, split into the pieces it falls apart into."""
    clear()
    random.seed(4)
    bpy.ops.wm.obj_import(filepath=str(HERE / "godot" / "palace" / "statue.obj"), forward_axis="NEGATIVE_Z", up_axis="Y")
    o = bpy.context.selected_objects[0]
    o.data.transform(o.matrix_world)
    o.data.transform(Matrix.Rotation(-math.pi / 2, 4, "X"))
    o.matrix_world = Matrix()
    print("statue bounds", [tuple(round(f(v.co[k] for v in o.data.vertices), 2) for f in (min, max)) for k in range(3)])
    skin, inner = material("skin", (.7, .7, .7)), material("inner", (.5, .5, .5), 0, .95)
    o.data.materials.clear()
    o.data.materials.append(skin)
    w = o.modifiers.new("w", "WELD")
    w.merge_threshold = .002
    d = o.modifiers.new("d", "DECIMATE")
    d.ratio = .16
    apply(o)
    points = [Vector((random.uniform(-.55, .55), random.uniform(.05, .95), random.uniform(-.55, .55))) for _ in range(11)]
    for i in range(13):
        a = i * 2.4
        points.append(Vector((.2 * math.cos(a), 1.1 + 2.15 * i / 12, .2 * math.sin(a))))
    points += [Vector((.45 * math.cos(a), 3.75 + random.uniform(-.05, .05), .45 * math.sin(a))) for a in (.3, 2.0, 3.4, 5.0)]
    fracture(o, points, inner, "piece", .004)
    export("statue_pieces.glb", True)


def props():
    clear()
    random.seed(9)
    glaze, clay = material("glaze", (.5, .5, .5), 0, .25), material("clay", (.42, .19, .09), 0, .95)
    outer = [(0, 0), (.15, 0), (.165, .02), (.15, .05), (.115, .085), (.125, .12), (.20, .24), (.265, .40), (.285, .54), (.265, .68), (.20, .79), (.125, .86), (.105, .91), (.115, .97),
             (.165, 1.0), (.17, 1.015)]
    inside = [(.155, 1.01), (.10, .965), (.09, .91), (.11, .85), (.185, .775), (.25, .67), (.27, .54), (.25, .40), (.185, .25), (.11, .13), (0, .11)]
    # Round the profile.
    def dense(points, n):
        p = np.array(points)
        for _ in range(n):
            q = np.empty((2 * len(p) - 2, 2))
            q[0::2], q[1::2] = .75 * p[:-1] + .25 * p[1:], .25 * p[:-1] + .75 * p[1:]
            p = np.concatenate([p[:1], q, p[-1:]])
        return [tuple(v) for v in p]
    vase = lathe("Vase", dense(outer, 2) + dense(inside, 1), glaze, 40)
    handles = []
    for s in (-1, 1):
        path = [Vector((s * (.13 + .15 * math.sin(math.pi * f) ** .8 + .08 * f), .93 - .25 * f, 0)) for f in [i / 9 for i in range(10)]]
        handles += [tube("h", a, b, .016, glaze, n=10) for a, b in zip(path, path[1:])]
        handles += [new("h", _ball(p, .016), glaze) for p in path[1:-1]]
    whole = merge("VaseHandles", handles)
    smooth(whole, 60)
    copy = vase.copy()
    copy.data = vase.data.copy()
    bpy.context.scene.collection.objects.link(copy)
    smooth(vase, 50)
    merge("Vase", [vase, whole])
    points = []
    for i in range(15):
        a, y = i * 2.4, .06 + .92 * i / 14
        points.append(Vector((.22 * math.cos(a), y, .22 * math.sin(a))))
    fracture(copy, points, clay, "shard", 0)

    bronze = material("bronze", (.30, .17, .07), 1, .38)
    # Standing oil lamp. The globe's center is one meter up.
    stand = [lathe("l", dense([(0, 0), (.19, 0), (.20, .015), (.185, .035), (.12, .05), (.06, .075), (.035, .11), (.022, .16), (.018, .30), (.034, .33), (.034, .35), (.018, .38),
                               (.015, .60), (.032, .63), (.032, .65), (.016, .68), (.018, .72), (.05, .75), (.095, .775), (.115, .80), (.115, .815), (.10, .82), (0, .82)], 2), bronze, 36)]
    for k in range(3):
        a = TAU * k / 3
        ring = [Vector((.125 * math.cos(a), .81, .125 * math.sin(a))), Vector((.215 * math.cos(a), .92, .215 * math.sin(a))), Vector((.215 * math.cos(a), 1.08, .215 * math.sin(a))),
                Vector((.10 * math.cos(a), 1.205, .10 * math.sin(a)))]
        ring[0] = Vector((.10 * math.cos(a), .81, .10 * math.sin(a)))
        stand += [tube("l", p, q, .006, bronze, n=8) for p, q in zip(ring, ring[1:])] + [new("l", _ball(p, .0085), bronze) for p in ring]
    stand.append(lathe("l", dense([(0, 1.29), (.012, 1.285), (.02, 1.265), (.01, 1.25), (.03, 1.235), (.10, 1.215), (.115, 1.20), (.105, 1.19), (0, 1.19)], 1), bronze, 32))
    smooth(merge("Stand", stand), 45)
    glass = material("glass", (1, .8, .55), 0, .3)
    globe = lathe("Globe", dense([(0, .825), (.07, .825), (.13, .87), (.175, .94), (.185, 1.0), (.175, 1.06), (.13, 1.13), (.085, 1.18), (0, 1.185)], 2), glass, 32)
    smooth(globe, 60)
    bits = []
    for i in range(9):
        bm = bmesh.new()
        n, r = random.randint(3, 5), random.uniform(.05, .10)
        ring = [Vector((r * random.uniform(.6, 1) * math.cos(TAU * k / n), .018 * math.cos(TAU * k / n), r * random.uniform(.6, 1) * math.sin(TAU * k / n))) for k in range(n)]
        lo, hi = [bm.verts.new(p) for p in ring], [bm.verts.new(p + Vector((0, .005, 0))) for p in ring]
        bm.faces.new(lo)
        bm.faces.new(hi)
        for k in range(n):
            bm.faces.new((lo[k], lo[(k + 1) % n], hi[(k + 1) % n], hi[k]))
        bits.append(new(f"glass{i}", bm, glass))

    brass = material("brass", (.78, .50, .17), 1, .25)
    copper = material("copper", (.70, .30, .16), 1, .3)
    case = lathe("Casing", [(0, -.0092), (.0042, -.0095), (.0048, -.0092), (.0048, -.0080), (.0041, -.0074), (.0041, -.0066), (.0048, -.0060), (.0047, .0095), (.0041, .0095), (.0040, -.0060),
                            (0, -.0060)], brass, 24)
    case.data.transform(Matrix.Rotation(-math.pi / 2, 4, "X"))
    smooth(case, 35)
    bullet = lathe("Bullet", dense([(0, -.008), (.0040, -.008), (.0045, -.006), (.0045, .001), (.0036, .0055), (.0018, .0080), (0, .0085)], 1), copper, 24)
    bullet.data.transform(Matrix.Rotation(-math.pi / 2, 4, "X"))
    smooth(bullet, 50)
    for i in range(4):  # stone chips and rubble
        bm = bmesh.new()
        bmesh.ops.create_icosphere(bm, subdivisions=1, radius=.5)
        for v in bm.verts:
            v.co = Vector((v.co.x * 1.2, v.co.y * .7, v.co.z * .9)) * random.uniform(.6, 1.25)
        new(f"rubble{i}", bm, clay)
    export("props.glb")


# ---- The partner: a soldier in a gas mask, as stiff parts around their joints. Arms and gun come from gun.glb. ----

def melt(name, chains, mat, faces, voxel=.007, relax=4, folds=None):
    """Joins chains of (x, y, z, radius) into one smooth body. folds(co) pushes the surface in or out."""
    bm = bmesh.new()
    for chain in chains:
        for p, q in zip(chain, chain[1:]):
            a, b = Vector(p[:3]), Vector(q[:3])
            steps = max(2, int((b - a).length / (min(p[3], q[3]) * .3)))
            for i in range(steps + 1):
                f = i / steps
                bmesh.ops.create_icosphere(bm, subdivisions=2, radius=p[3] + (q[3] - p[3]) * f, matrix=Matrix.Translation(a.lerp(b, f)))
    o = new(name, bm, mat)
    m = o.modifiers.new("r", "REMESH")
    m.mode, m.voxel_size = "VOXEL", voxel
    m = o.modifiers.new("s", "SMOOTH")
    m.factor, m.iterations = .5, relax
    apply(o)
    if folds:
        for v, n in [(v, v.normal.copy()) for v in o.data.vertices]:
            v.co += n * folds(v.co)
    m = o.modifiers.new("d", "DECIMATE")
    m.ratio = min(1.0, faces / max(1, len(o.data.polygons) * 2))
    apply(o)
    o.data.materials.clear()
    o.data.materials.append(mat)
    return o


def partner():
    clear()
    sin = math.sin
    cloth = material("sleeve", (.15, .16, .115), 0, .92)
    vest = material("vest", (.085, .080, .055), 0, .85)
    leather = material("leather", (.075, .045, .026), 0, .5)
    rubber = material("rubber", (.022, .022, .023), 0, .45)
    steel = material("helmet", (.12, .13, .09), .2, .55)
    lens = material("lens", (.015, .020, .022), .3, .06)
    wrinkle = lambda f, amount: lambda c: amount * (sin(c.y * f + 2.4 * sin(c.x * 21 + c.z * 13) + 1.5 * sin(c.y * 17)) + .5 * sin(c.y * f * 1.9 + 3 * sin(c.z * 27 - c.x * 19)))

    def pouch(x, y, z, w, h, d, yaw=0.0, mat=vest):
        turn = Matrix.Rotation(yaw, 4, "Y")
        body = bevel(block("p", (x, y, z), (w, h, d), mat, turn), .008, 3)
        flap = bevel(block("p", Vector((x, y + h * .36, z)) + turn @ Vector((0, 0, -.004)), (w * 1.05, h * .34, d * 1.08), mat, turn), .006, 2)
        return [body, flap]

    # Torso, from the waist joint (0, 0, 0) up to the neck at y = .50.
    torso = [melt("Torso", [[(0, -.03, .0, .125), (0, .14, .0, .128), (0, .30, .0, .135)], [(-.05, -.02, 0, .115), (-.075, .20, 0, .120), (-.09, .33, .005, .115)],
                            [(.05, -.02, 0, .115), (.075, .20, 0, .120), (.09, .33, .005, .115)], [(-.17, .395, .01, .072), (0, .43, .015, .085), (.17, .395, .01, .072)],
                            [(0, .42, .01, .075), (0, .50, 0, .064)]], cloth, 5000, folds=wrinkle(62, .0035))]
    torso.append(melt("v", [[(-.07, .05, -.012, .118), (-.075, .30, -.012, .118)], [(.07, .05, -.012, .118), (.075, .30, -.012, .118)], [(0, .05, -.02, .122), (0, .30, -.018, .128)],
                            [(-.115, .30, 0, .075), (-.115, .40, .012, .066)], [(.115, .30, 0, .075), (.115, .40, .012, .066)], [(-.06, .06, .03, .118), (-.06, .32, .03, .118)],
                            [(.06, .06, .03, .118), (.06, .32, .03, .118)]], vest, 3500, relax=2))
    for x, yaw in ((-.115, .35), (-.038, .08), (.038, -.08), (.115, -.35)):
        torso += pouch(x, .10, -.150 + abs(x) * .28, .068, .125, .042, yaw)
    torso += pouch(.08, .29, -.140, .085, .06, .028, -.15) + pouch(-.105, .30, -.130, .05, .10, .035, .3, leather)
    torso.append(tube("t", (-.105, .35, -.130), (-.118, .46, -.105), .003, rubber, n=8))  # radio aerial
    pack = melt("b", [[(-.10, .10, .185, .075), (-.10, .36, .175, .070)], [(.10, .10, .185, .075), (.10, .36, .175, .070)], [(-.10, .10, .185, .075), (.10, .10, .185, .075)],
                      [(-.10, .36, .175, .070), (.10, .36, .175, .070)], [(-.05, .15, .20, .08), (.05, .32, .20, .08)]], cloth, 2200, folds=wrinkle(45, .003))
    roll = tube("b", (-.19, .455, .165), (.19, .455, .165), .058, vest, n=28)
    torso += [pack, bevel(roll, .012, 3)] + [bevel(block("b", (x, .455, .165), (.022, .124, .124), leather), .012, 2) for x in (-.11, .11)]
    torso += [bevel(block("b", (x, .24, .262), (.022, .27, .012), leather), .004, 2) for x in (-.07, .07)]
    torso.append(melt("c", [[(.075 * math.cos(a), .487 + .008 * sin(a), .075 * sin(a) * .9 + .005, .024) for a in [TAU * k / 16 for k in range(17)]]], cloth, 900, folds=wrinkle(90, .002)))
    smooth(merge("Torso", torso), 50)

    # Hips around the same waist joint, with the skirt of the jacket.
    hips = [melt("Hips", [[(-.045, .02, 0, .118), (-.07, -.10, .005, .118)], [(.045, .02, 0, .118), (.07, -.10, .005, .118)], [(-.08, -.10, .01, .108), (-.10, -.20, .01, .098)],
                          [(.08, -.10, .01, .108), (.10, -.20, .01, .098)]], cloth, 2600, folds=wrinkle(48, .004))]
    ring = [(.158 * math.cos(a), -.012, .128 * sin(a), .017) for a in [TAU * k / 24 for k in range(25)]]
    hips += [melt("belt", [ring, [(x, y - .02, z, r) for x, y, z, r in ring]], leather, 1100, relax=1), bevel(block("b", (0, -.022, -.146), (.055, .045, .012), steel), .004, 2)]
    hips += pouch(-.165, -.08, .03, .045, .12, .10) + pouch(.10, -.07, .135, .10, .11, .055, -.4)
    hips.append(bevel(block("h", (.178, -.12, -.005), (.036, .17, .06), leather, Matrix.Rotation(.12, 4, "X")), .010, 3))  # holster
    smooth(merge("Hips", hips), 50)

    # Limbs hang down from their upper joint.
    smooth(melt("Thigh", [[(0, 0, .0, .092), (0, -.20, .0, .080), (0, -.43, -.004, .066)]], cloth, 1800, folds=lambda c: wrinkle(55, .0038)(c) * (.6 - c.y * 1.6)), 60)
    knee = [melt("Shin", [[(0, 0, -.004, .066), (0, -.10, .014, .068), (0, -.24, .008, .055)]], cloth, 1300, folds=wrinkle(70, .0045))]
    knee.append(melt("p", [[(0, .035, -.045, .036), (0, -.035, -.045, .036)], [(-.022, 0, -.042, .036), (.022, 0, -.042, .036)]], rubber, 700, relax=2))
    boot = [melt("b", [[(0, -.20, .010, .054), (0, -.36, .008, .046)], [(0, -.36, .008, .046), (0, -.425, .028, .042)], [(0, -.40, -.005, .044), (0, -.428, -.075, .038), (0, -.440, -.135, .032)]],
                 leather, 1700, voxel=.006, relax=3)]
    outline = [(.034 * math.cos(a) * (1 + .18 * sin(a)), -.045 + .118 * sin(a)) for a in [TAU * k / 28 for k in range(28)]]
    bm = bmesh.new()
    low, high = [bm.verts.new((x * 1.18, -.488, z)) for x, z in outline], [bm.verts.new((x * 1.18, -.455, z)) for x, z in outline]
    bm.faces.new(low)
    bm.faces.new(high)
    for k in range(28):
        bm.faces.new((low[k], low[(k + 1) % 28], high[(k + 1) % 28], high[k]))
    boot.append(bevel(new("sole", bm, rubber), .005, 2))
    boot += [tube("lace", (-.026, y, z), (.026, y - .006, z), .0035, rubber, n=6) for y, z in [(-.24 - .026 * i, -.040 - .0012 * i) for i in range(6)]]
    smooth(merge("Shin", knee + boot), 55)
    smooth(melt("UpperArm", [[(0, 0, 0, .066), (0, -.12, 0, .058), (0, -.27, 0, .050), (0, -.30, 0, .048)]], cloth, 1500, folds=wrinkle(68, .0036)), 60)

    # Head around the neck joint: hood, gas mask and helmet.
    head = [melt("Head", [[(0, -.03, 0, .066), (0, .06, .005, .072)], [(0, .12, .012, .094), (0, .165, .012, .098)], [(0, .08, -.015, .076), (0, .13, -.012, .088)]], cloth, 1800, relax=5, folds=wrinkle(80, .0015))]
    mask = [melt("m", [[(0, .150, -.030, .076), (0, .105, -.045, .064), (0, .068, -.055, .050)], [(-.036, .135, -.062, .036), (.036, .135, -.062, .036)], [(0, .082, -.088, .034), (0, .070, -.108, .030)]],
                 rubber, 2200, voxel=.005, relax=4)]
    for s in (-1, 1):
        a, d = Vector((s * .036, .137, -.092)), Vector((s * .28, .02, -1)).normalized()
        mask += [bevel(tube("e", a - d * .012, a + d * .008, .0285, steel, n=36), .003, 2), smooth(bevel(tube("e", a, a + d * .0095, .0235, lens, n=36), .002, 2))]
        mask += [bevel(block("s", (s * .086, y, -.018), (.006, .014, .11), leather, Matrix.Rotation(s * -.22, 4, "Y")), .002, 1) for y in (.085, .135)]
    a, d = Vector((0, .062, -.125)), Vector((0, -.35, -1)).normalized()
    mask += [bevel(tube("f", a, a + d * .055, .041, steel, n=40), .005, 3), bevel(tube("f", a - d * .022, a + d * .004, .026, rubber, n=32), .003, 2)]
    mask += [tube("f", a + d * (.012 + .012 * i), a + d * (.0165 + .012 * i), .0425, steel, n=40) for i in range(3)]
    dome = lathe("Helmet", [(0, .152), (.050, .147), (.088, .128), (.112, .095), (.122, .055), (.126, .018), (.142, -.008), (.147, -.016), (.144, -.019), (.136, -.012), (.119, .012), (.112, .05), (0, .13)], steel, 48)
    for v in dome.data.vertices:
        v.co = Vector((v.co.x * .93, v.co.y + .155 + .10 * v.co.z * (.3 if v.co.z > 0 else -.12), v.co.z * 1.10 + .008))
    band = lathe("Band", [(.1235, .030), (.128, .030), (.130, .046), (.1255, .046)], leather, 48)
    for v in band.data.vertices:
        v.co = Vector((v.co.x * .93, v.co.y + .155 + .10 * v.co.z * (.3 if v.co.z > 0 else -.12), v.co.z * 1.10 + .008))
    straps = [tube("s", (s * .108, .15, -.005), (s * .060, .035, -.045), .005, leather, n=8) for s in (-1, 1)]
    smooth(merge("Head", head + mask + [dome, band] + straps), 45)
    bake(2048, ("Head",))
    export("partner.glb", True)


def _ball(center, r):
    bm = bmesh.new()
    bmesh.ops.create_icosphere(bm, subdivisions=2, radius=r, matrix=Matrix.Translation(center))
    return bm


# ---- Textures: tiling noise shaped in frequency space. ----

def noise(n, power, seed, low=1, stretch=(1, 1)):
    rng = np.random.default_rng(seed)
    f = np.hypot(np.fft.fftfreq(n)[:, None] * n * stretch[0], np.fft.fftfreq(n)[None, :] * n * stretch[1])
    s = np.fft.fft2(rng.standard_normal((n, n))) * np.where(f >= low, np.maximum(f, 1e-6) ** -power, 0)
    x = np.fft.ifft2(s).real
    return x / x.std()


def picture(name, rgb):
    from_top = np.clip(rgb, 0, 1)[::-1]
    h, w = from_top.shape[:2]
    alpha = from_top[..., 3:] if from_top.shape[2] == 4 else np.ones((h, w, 1))
    img = bpy.data.images.new(name, w, h, alpha=True)
    img.pixels.foreach_set(np.concatenate([from_top[..., :3], alpha], 2).astype(np.float32).ravel())
    img.file_format = "PNG"
    img.filepath_raw = str(OUT / f"{name}.png")
    img.save()


def normals(name, height, strength):
    dx = (np.roll(height, -1, 1) - np.roll(height, 1, 1)) * strength
    dy = (np.roll(height, -1, 0) - np.roll(height, 1, 0)) * strength
    v = np.stack([-dx, dy, np.ones_like(dx)], -1)
    picture(name, v / np.linalg.norm(v, axis=-1, keepdims=True) * .5 + .5)


def step(a, b, x):
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def textures():
    n = 1024
    gray = lambda x: np.repeat(np.clip(x, 0, 1)[..., None], 3, 2)
    # Marble: thin veins where warped noise crosses zero. Texture averages stay near 1, so light levels do not change.
    a, b, soft = noise(n, 1.9, 1, 2), noise(n, 1.7, 2, 4), noise(n, 1.8, 3)
    vein = np.exp(-np.abs(a) * 26) * step(-.6, 1.2, soft) + .5 * np.exp(-np.abs(b) * 34) * step(.2, 1.6, -soft)
    tone = 1 - .40 * np.clip(vein, 0, 1) - .035 * step(-1, 2, soft)
    picture("marble", np.stack([tone, tone * (1 - .01 * vein), tone * (1 - .03 * vein)], -1))
    light = .36 + .64 * np.clip(vein, 0, 1) + .03 * soft
    picture("marble_dark", gray(light))
    print("dark marble average", light.clip(0, 1).mean(), "marble", tone.mean())
    picture("marble_rough", gray(.80 + .10 * noise(n, 1.3, 4) + .25 * np.clip(vein, 0, 1)))
    # Limestone: pits, grain and soft stains.
    grain, pits, stain = noise(n, .9, 5, 20), noise(n, 1.0, 6, 40), noise(n, 1.9, 7)
    hollow = step(1.35, 2.3, pits)
    height = .25 * grain + .6 * noise(n, 1.7, 8, 3) - 2.2 * hollow
    tone = .95 + .022 * grain - .20 * hollow + .035 * stain
    picture("stone", np.stack([tone, tone - .008 * stain, tone - .02 * stain - .01], -1))
    normals("stone_normal", height, .30)
    # Bullet hole.
    m = 256
    y, x = np.mgrid[-1:1:m * 1j, -1:1:m * 1j]
    r, ang = np.hypot(x, y), np.arctan2(y, x)
    wob = sum(np.sin(ang * k + p) / k for k, p in ((3, .4), (5, 2.1), (8, 4.0), (13, 1.0)))
    edge = r * (1 + .16 * wob) / .62
    spike = np.exp(-((np.abs(np.sin(ang * 3.5 + .8 * wob)) * r * 9) ** 2)) * step(.95, .35, r)
    fine = noise(m, 1.0, 11, 6)
    alpha = np.clip(step(1.0, .86, edge) + .75 * spike * (edge > .8), 0, 1)
    core = step(.34, .16, edge)
    c = (.80 + .06 * fine) * (1 - .93 * core) * (1 - .6 * spike * (edge > .9))
    picture("hole", np.dstack([c, c * .97, c * .92, alpha]))
    h = -step(1.05, .1, edge) * 26 + fine * 1.0 * (edge < 1)
    normals("hole_normal", h, .35)
    puff = np.clip(np.exp(-(r * (1 + .10 * wob) * 1.9) ** 2) * (.85 + .14 * noise(m, 1.8, 12, 5)), 0, 1)
    picture("puff", np.dstack([np.ones_like(puff)] * 3 + [puff * step(1, .75, r)]))
    rays = np.clip(np.exp(-(r * 5.5) ** 2) * 1.3 + np.exp(-r * 4.2) * (np.abs(np.cos(ang * 2.5 + .3)) ** 14 + .55 * np.abs(np.cos(ang * 4 + 1)) ** 20), 0, 1) * step(1, .6, r)
    picture("flash", np.dstack([np.ones_like(rays), .45 + .55 * rays, .12 + .8 * rays ** 2, rays]))


# ---- Sounds: filtered noise and ringing modes, played in a simulated stone courtyard. ----

RATE = 32000


def band(x, lo, hi):
    f = np.fft.rfftfreq(len(x), 1 / RATE)
    gain = 1 / (1 + (f / hi) ** 4) * (f / lo) ** 4 / (1 + (f / lo) ** 4)
    return np.fft.irfft(np.fft.rfft(x) * gain, len(x))


def sounds():
    rng = np.random.default_rng(3)
    t = lambda s: np.arange(int(RATE * s)) / RATE
    hiss = lambda s: rng.standard_normal(int(RATE * s))
    fade = lambda s, tau: np.exp(-t(s) / tau)

    def modes(s, freqs, tau):
        return sum(np.sin(TAU * f * t(s) + rng.uniform(0, TAU)) * np.exp(-t(s) * (.6 + f / freqs[0] * .4) / tau) / (1 + i * .5) for i, f in enumerate(freqs))

    room_t = t(1.3)
    room = band(hiss(1.3), 120, 3800) * np.exp(-room_t / .30) * np.minimum(1, room_t / .02)
    for delay in (.011, .017, .026, .037, .049):
        room[int(delay * RATE)] += 14 * math.exp(-delay * 20)
    room /= np.sqrt((room ** 2).sum())

    def save(name, x, wet=.35, level=.9):
        n = len(x) + (len(room) if wet else 0)
        y = np.concatenate([x, np.zeros(n - len(x))])
        if wet:
            size = 2 ** math.ceil(math.log2(n))
            y = y + wet * np.fft.irfft(np.fft.rfft(x, size) * np.fft.rfft(room, size), size)[:n]
        y[-2000:] *= np.linspace(1, 0, 2000)
        y = np.tanh(y / np.abs(y).max() * 1.3) / np.tanh(1.3) * level
        with wave.open(str(OUT / f"{name}.wav"), "wb") as w:
            w.setnchannels(1)
            w.setsampwidth(2)
            w.setframerate(RATE)
            w.writeframes((y * 32767).astype("<i2").tobytes())

    def place(total, parts):
        y = np.zeros(int(RATE * total))
        for at, x in parts:
            i = int(at * RATE)
            y[i:i + len(x)] += x[:len(y) - i]
        return y

    s = .45
    sweep = np.sin(TAU * np.cumsum(45 + 130 * np.exp(-t(s) / .025)) / RATE)
    shot = 3.0 * band(hiss(s), 900, 9000) * fade(s, .007) + 2.2 * band(hiss(s), 180, 2200) * fade(s, .035) + 1.6 * sweep * fade(s, .07) + .5 * band(hiss(s), 60, 600) * fade(s, .12)
    save("shot", shot, .55, .95)
    heavy = 3.2 * band(hiss(s), 700, 7000) * fade(s, .009) + 2.6 * band(hiss(s), 130, 1700) * fade(s, .045) + 2.2 * sweep * fade(s, .085) + .6 * band(hiss(s), 50, 500) * fade(s, .14)
    save("shot_ak", heavy, .6, .97)
    muted = 1.6 * band(hiss(s), 500, 3600) * fade(s, .010) + .9 * band(hiss(s), 150, 900) * fade(s, .028) + .25 * modes(s, [1450, 2300, 3900], .012)
    save("shot_m4", muted, .22, .55)
    click = lambda f, tau, v=1.0: v * (modes(.12, [f, f * 1.47, f * 2.13, f * 3.3], tau) + .8 * hiss(.12) * fade(.12, .0025))
    save("empty", click(2300, .006), .1, .35)
    save("mag_out", place(.35, [(0, click(1500, .010)), (.05, .35 * band(hiss(.2), 900, 5000) * fade(.2, .06))]), .15, .45)
    save("mag_in", place(.3, [(0, .5 * band(hiss(.1), 700, 4000) * fade(.1, .03)), (.09, click(950, .016, 1.4))]), .15, .55)
    save("slide", place(.35, [(0, .4 * band(hiss(.1), 1200, 7000) * fade(.1, .04)), (.07, click(1300, .014, 1.3)), (.075, click(2100, .010))]), .18, .6)
    for i in range(3):
        f = [4300, 5000, 4600][i]
        ring = lambda v: v * modes(.25, [f, f * 1.62, f * 2.31], .05)
        save(f"casing{i}", place(.75, [(0, ring(1)), (.13 + .02 * i, ring(.6)), (.23 + .02 * i, ring(.4)), (.30 + .02 * i, ring(.25)), (.35, ring(.15))]), .25, .4)
        save(f"hit{i}", 1.8 * band(hiss(.3), 700, 6000) * fade(.3, .012) + 1.2 * modes(.3, [310 + 40 * i, 520, 870, 1500], .018) + .3 * band(hiss(.3), 1500, 7000) * fade(.3, .07), .35, .7)
        clatter = [(rng.uniform(0, 1) ** 1.7 * 1.0, rng.uniform(.15, .8) * (modes(.2, [rng.uniform(180, 520) * k for k in (1, 1.6, 2.7, 4.1)], .02) + 1.1 * band(hiss(.2), 400, 3500) * fade(.2, .015)))
                   for _ in range(34)]
        save(f"crumble{i}", place(1.5, clatter + [(0, 2.5 * band(hiss(.8), 60, 900) * fade(.8, .11)), (0, 1.6 * band(hiss(.3), 800, 6000) * fade(.3, .02))]), .5, .95)
        glass = [(rng.uniform(0, 1) ** 2 * .7, rng.uniform(.1, .7) * modes(.3, [rng.uniform(2200, 5200) * k for k in (1, 1.51, 2.27)], .035)) for _ in range(26)]
        save(f"glass{i}", place(1.1, glass + [(0, 1.5 * band(hiss(.2), 2500, 11000) * fade(.2, .012))]), .3, .75)
        shard = [(rng.uniform(0, 1) ** 2 * .7, rng.uniform(.1, .7) * modes(.25, [rng.uniform(900, 2200) * k for k in (1, 1.6, 2.6)], .02)) for _ in range(22)]
        save(f"clay{i}", place(1.1, shard + [(0, 1.6 * band(hiss(.2), 600, 5000) * fade(.2, .015))]), .3, .75)
        step_ = 1.2 * band(hiss(.2), 90, 420) * fade(.2, .022) + .5 * band(hiss(.2), 1100, 4200) * fade(.2, .010)
        save(f"step{i}", place(.3, [(0, step_), (.05 + .012 * i, .45 * band(hiss(.12), 700, 3000) * fade(.12, .014))]), .3, .4)
    # Stone dragged over stone, loops.
    n = RATE * 2
    judder = np.repeat(rng.uniform(.3, 1, n // 1050 + 1), 1050)[:n]
    drag = band(hiss(2), 90, 1300) * np.convolve(judder, np.ones(700) / 700, "same")
    seam = 4000
    ramp = np.linspace(0, 1, seam)
    drag[:seam] = drag[:seam] * ramp + drag[-seam:] * (1 - ramp)
    save("drag", drag[:-seam], 0, .8)
    save("page", place(.5, [(.02 * i, .3 * rng.uniform(.2, 1) * band(hiss(.06), 1800, 9000) * fade(.06, .012)) for i in range(20)]), .1, .4)
    save("pad", band(hiss(.7), 200, 2600) * np.sin(np.pi * t(.7) / .7) ** 2, .3, .5)
    beat = np.sin(TAU * 52 * t(.25)) * fade(.25, .06)
    save("hurt", place(.9, [(0, 1.5 * band(hiss(.3), 70, 900) * fade(.3, .05)), (0, 2 * beat), (.32, 1.4 * beat), (.55, .8 * beat)]), .2, .9)
    save("end", sum(np.sin(TAU * f * t(3)) * fade(3, 1.0) * np.minimum(1, t(3) / .02) for f in (110, 165, 220.6, 277)), .5, .5)


if __name__ == "__main__":
    args = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    for job in (gun, m4, ak, crate, statue, props, partner, textures, sounds):
        if not args or job.__name__ in args:
            job()
