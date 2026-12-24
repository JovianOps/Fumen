"""Paints the surfaces of the Valhalla scene: old timber, worn stone, hammered gold, forged iron, shields, banners, fire.

Usage: python make_valhalla_textures.py <output folder> [names]      (needs numpy, scipy and pillow)

For every material: <name>_color.jpg, <name>_normal.jpg (Y up) and <name>_rough.jpg (red = roughness, green = metallic),
plus <name>_glow.jpg for what burns. Everything tiles, except the shields and banners, which are one picture each.
"""
import sys
import zlib
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw
from scipy.ndimage import gaussian_filter
from scipy.spatial import cKDTree

N = 2048
V, U = np.meshgrid((np.arange(N) + .5) / N, (np.arange(N) + .5) / N, indexing="ij")  # V runs down the picture


def noise(rng, low, high, slope=1.0, stretch=1.0):
    """Tileable noise with waves between low and high per picture. stretch > 1 draws it out along V. Mean 0, deviation 1."""
    fy, fx = np.meshgrid(np.fft.fftfreq(N, 1 / N) * stretch, np.fft.rfftfreq(N, 1 / N), indexing="ij")
    f = np.hypot(fx, fy)
    gain = np.where((f >= low) & (f <= high), 1 / np.maximum(f, 1) ** (1 + slope * .5), 0)
    q = np.fft.irfft2(np.fft.rfft2(rng.standard_normal((N, N))) * gain, (N, N))
    return (q - q.mean()) / q.std()


def step(a, b, x):
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def mix(a, b, t):
    t = np.asarray(t)[..., None] if np.ndim(t) == 2 else t
    return np.asarray(a, float) * (1 - t) + np.asarray(b, float) * t


def cells(rng, count, warp=0.0):
    """Distance to the nearest and second nearest of count random points, and which one is nearest."""
    pts = rng.random((count, 2))
    q = np.stack([U, V], -1)
    if warp:
        q = q + warp * np.stack([noise(rng, 4, 60), noise(rng, 4, 60)], -1)
    d, i = cKDTree(pts, boxsize=1).query(q.reshape(-1, 2) % 1, k=2)
    return d[:, 0].reshape(N, N), d[:, 1].reshape(N, N), i[:, 0].reshape(N, N)


def scratches(rng, count, long=.12):
    im = Image.new("L", (N, N))
    draw = ImageDraw.Draw(im)
    for _ in range(count):
        x, y, a, s = *rng.random(2) * N, rng.uniform(0, np.pi), rng.exponential(long) * N
        for ox in (-N, 0, N):
            for oy in (-N, 0, N):
                draw.line([x + ox, y + oy, x + ox + s * np.cos(a), y + oy + s * np.sin(a)], int(rng.uniform(60, 255)))
    return gaussian_filter(np.asarray(im, float) / 255, .7, mode="wrap")


def timber(rng, light, dark, age, rings=11):
    """Plain sawn wood with knots, cracks and dirt. The grain runs along V."""
    x, y = U + .018 * noise(rng, 1, 5, 2, 4) + .003 * noise(rng, 8, 40, 1, 8), V
    knots = np.zeros((N, N))
    for _ in range(5):
        kx, ky, r = *rng.random(2), rng.uniform(.018, .035)
        dx, dy = (U - kx + .5) % 1 - .5, ((V - ky + .5) % 1 - .5) * 2
        d = np.hypot(dx, dy * .55) / r
        x = x + r * 1.5 * np.sign(dx) * np.exp(-d * .7) * np.minimum(np.abs(dx) / r * 3, 1)
        knots = np.maximum(knots, np.exp(-d ** 2 * 1.2))
    wave = np.sin(TAU * (rings * x + .7 * np.sin(TAU * x) + .25 * noise(rng, 1, 4, 2, 3)))
    late = step(-.2, .95, wave) ** 2
    fiber, fine = noise(rng, 60, 900, .3, 60), noise(rng, 200, 1000, 0, 25)
    stain, crack = noise(rng, 1, 12, 2, 2), noise(rng, 12, 160, 1, 45)
    split = step(2.1, 2.9, crack + .35 * noise(rng, 2, 8, 1))
    color = mix(light, dark, np.clip(.25 + .5 * late + .13 * fiber + .1 * stain, 0, 1))
    color = mix(color, np.array(dark) * .35, np.clip(knots * 1.1, 0, .85))
    gray = color.mean(-1, keepdims=True) * [1.02, 1.0, .95]
    color = mix(color, gray, age * step(-.5, 1.8, stain + .4 * fiber))
    color *= (1 - .85 * split)[..., None] * (1 + .10 * fine)[..., None] * (1 + .10 * stain)[..., None]
    height = .0011 * late + .00035 * fiber + .0002 * fine - .004 * split - .001 * knots
    return color, height, np.clip(.62 + .08 * fiber - .12 * late + .2 * split + .05 * stain, .3, 1), 0 * U


def granite(rng, base, spots=.25, cracks=.6):
    big, mid, grain = noise(rng, 1, 10, 2), noise(rng, 8, 120, 1), noise(rng, 150, 1000, -.6)
    d1, d2, _ = cells(rng, 26, .018)
    vein = np.exp(-((d2 - d1) / .0035) ** 2) * step(-.1, 1.0, noise(rng, 1, 6, 1)) * cracks
    pits = step(1.9, 2.8, noise(rng, 40, 300, .3))
    lichen = step(1.0, 1.7, noise(rng, 3, 60, 1.2)) * .35
    color = np.array(base) * (1 + .16 * big + .13 * mid + spots * grain)[..., None]
    color = mix(color, np.array([.30, .27, .17]), lichen)
    color *= (1 - .7 * vein - .45 * pits)[..., None]
    height = .004 * big + .0028 * mid + .0006 * grain - .006 * vein - .004 * pits
    return color, height * .45, np.clip(.78 + .05 * mid + .05 * grain + .1 * pits, .4, 1), 0 * U


def wood(rng):
    return *timber(rng, [.24, .125, .058], [.075, .034, .014], .35), 1.0


def oak(rng):
    return *timber(rng, [.44, .27, .135], [.19, .095, .038], .3, 14), 1.0


def rock(rng):
    return *granite(rng, [.33, .31, .28]), 1.0


def slate(rng):
    color, height, rough, metal = granite(rng, [.16, .16, .17], .12)
    layers = noise(rng, 3, 60, 1.2, .25)
    return color * (1 + .1 * layers)[..., None], height + .0012 * layers, rough - .22, metal, 2.0


def flag(rng):
    """Flagstones of one 4 m bay. The joints meet the edges, so bays fit together in any rotation."""
    edges = np.concatenate([[0], np.cumsum(rng.uniform(.8, 1.25, 5))])
    edges /= edges[-1]
    wx, wy = U + .0022 * noise(rng, 3, 40, 1), V + .0022 * noise(rng, 3, 40, 1)
    dist, tint, tilt = np.full((N, N), 1.0), np.zeros((N, N)), np.zeros((N, N))
    for a, b in zip(edges[:-1], edges[1:]):
        cuts = np.concatenate([[0], np.cumsum(rng.uniform(.7, 1.6, rng.integers(3, 6)))])
        cuts /= cuts[-1]
        for c, d in zip(cuts[:-1], cuts[1:]):
            m = (V >= a) & (V < b) & (U >= c) & (U < d)
            x, y = np.minimum(wx - c, d - wx)[m], np.minimum(wy - a, b - wy)[m]
            r = .012
            corner = r - np.hypot(np.maximum(r - x, 0), np.maximum(r - y, 0))
            dist[m] = np.where((x < r) & (y < r), corner, np.minimum(x, y))
            tint[m] = rng.normal()
            sx, sy = rng.normal(0, .010, 2)
            tilt[m] = (sx * (U - (c + d) / 2) + sy * (V - (a + b) / 2))[m] * 4
    color, height, rough, metal = granite(rng, [.23, .22, .205], .16, .8)
    joint = 1 - step(.0010, .0042, dist)
    worn = step(.0, .035, dist)
    color = color * (1 + .22 * tint)[..., None] * mix(np.ones(3), [1.05, .98, .88], .5 + .5 * np.tanh(tint))
    dirt = np.array([.055, .043, .030]) * (1 + .3 * noise(rng, 60, 900, 0))[..., None]
    color = mix(color, dirt, np.clip(joint + .25 * step(.4, 2, noise(rng, 2, 30, 1.4)), 0, 1))
    height = height * .8 + tilt - .014 * joint - .006 * (1 - step(0, .012, dist))
    return color, height, np.clip(rough - .27 * worn * (1 - joint) + .1 * noise(rng, 2, 30, 1.2) * .6, .28, 1), metal, 4.0


def metal(rng, base, tarnish, dents, rough, dull):
    d1, d2, i = cells(rng, dents, .004)
    dent = np.minimum(d1 * np.sqrt(dents), 1) ** 2
    dirt = step(.2, 2.0, noise(rng, 2, 80, 1.1) + 1.3 * dent - .5)
    fine, marks = noise(rng, 80, 900, .2), scratches(rng, 900)
    color = mix(np.array(base) * (1 + .05 * fine + .07 * rng.normal(size=dents)[i])[..., None], tarnish, dirt * dull)
    height = .0016 * dent + .00006 * fine - .0002 * marks
    return color, height, np.clip(rough + .3 * dirt * dull + .04 * fine + .12 * marks, .16, .95), 1 - .35 * dirt * dull


def gold(rng):
    return *metal(rng, [.93, .63, .25], [.20, .105, .035], 420, .25, .75), .5


def iron(rng):
    return *metal(rng, [.21, .205, .20], [.085, .045, .025], 300, .42, .8), .5


def polar():
    x, y = (U - .5) / .48, (.5 - V) / .48
    return np.hypot(x, y), np.arctan2(y, x)


def knotwork(r, a, inner, outer, waves, width):
    """Two woven bands in the ring between inner and outer. Returns how much of it is band and its height."""
    t = (r - (inner + outer) / 2) / ((outer - inner) / 2)
    band, high = np.zeros((N, N)), np.zeros((N, N))
    for s in (0, np.pi):
        d = np.abs(t - .68 * np.sin(a * waves + s)) / np.sqrt(1 + (.68 * waves * (outer - inner) / 2 / np.maximum(r, .05) * np.cos(a * waves + s)) ** 2)
        inside = step(width, width * .75, d)
        level = inside * (.75 + .25 * np.cos(a * waves * 1 + s)) * (1 - .45 * step(width * .25, 0, d))
        band, high = np.maximum(band, inside), np.maximum(high, level)
    ring = step(.07, .03, np.abs(np.abs(t) - 1))
    return np.maximum(band, ring), np.maximum(high, ring)


def shield(rng, paint):
    """Round shield from the front: painted boards with rays and a knotwork ring, iron rim, rivets and boss."""
    r, a = polar()
    grid = (U * 9) % 1
    gap = step(.03, .008, np.minimum(grid, 1 - grid))
    board = np.floor(U * 9).astype(int)
    color, height, rough, _ = timber(rng, [.36, .22, .11], [.15, .075, .03], .3, 16)
    rays = step(-.12, .12, np.sin(a * 4 + r * 3.2))
    band, high = knotwork(r, a, .60, .84, 9, .17)
    chips = noise(rng, 3, 300, .7, 3)
    kept = step(1.45, 1.0, chips + .9 * step(.75, .95, r) + .7 * step(.3, .0, r) * 0) * (1 - gap)
    coat = mix(mix(paint, np.array(paint) * .28, rays), [.52, .40, .20], band * .9) * (1 + .1 * noise(rng, 2, 60, 1))[..., None]
    color = mix(color * .8, coat, kept * .96) * (1 + .1 * rng.normal(size=10)[board])[..., None]
    height = height + .0006 * kept - .003 * gap
    rough = mix(rough[..., None], .5 + .1 * chips[..., None], kept)[..., 0]
    metal_c, metal_h, metal_r, metal_m = metal(rng, [.30, .28, .26], [.10, .055, .03], 500, .38, .7)
    rim = np.maximum(step(.925, .94, r), step(.30, .285, r))
    for k in range(16):
        q = np.hypot(r * np.cos(a) - .895 * np.cos((k + .5) * TAU / 16), r * np.sin(a) - .895 * np.sin((k + .5) * TAU / 16))
        rim = np.maximum(rim, step(.021, .017, q))
        height = height + .004 * np.sqrt(np.maximum(1 - (q / .021) ** 2, 0))
    shade = 1 - .45 * step(.05, 0, .925 - r) * (r < .925) - .45 * step(.05, 0, r - .30) * (r > .30)
    color = mix(color * shade[..., None], metal_c, rim)
    return color, mix(height[..., None], metal_h[..., None] + .003, rim)[..., 0], mix(rough[..., None], metal_r[..., None], rim)[..., 0], rim * metal_m, 1.7


def shield_red(rng):
    return shield(rng, [.42, .022, .016])


def shield_blue(rng):
    return shield(rng, [.02, .075, .26])


def shield_gold(rng):
    """Golden shield with engraved knotwork, dark in the grooves."""
    r, a = polar()
    color, height, rough, shine = metal(rng, [.93, .63, .25], [.20, .105, .035], 700, .27, .6)
    b1, h1 = knotwork(r, a, .62, .88, 10, .16)
    b2, h2 = knotwork(r, a, .33, .50, 6, .17)
    rays = .5 + .5 * np.cos(a * 48)
    inside = (r > .52) & (r < .60)
    raised = np.maximum(np.maximum(h1, h2), inside * rays)
    zone = np.maximum((r > .60) & (r < .90), (r > .31) & (r < .60)).astype(float)
    groove = zone * (1 - np.maximum(np.maximum(b1, b2), inside * rays))
    color = mix(color, [.09, .045, .016], groove * .8)
    return color, height + .004 * raised, np.clip(rough + .4 * groove, .16, .95), np.clip(shine - .4 * groove, 0, 1), 1.3


def banner(rng, dye):
    """Heavy woven wool with a gold knotwork hem and a valknut, for a cloth 2 m wide and 3.6 m long."""
    im = Image.new("L", (N, N))
    draw = ImageDraw.Draw(im)
    w, h = 2.0, 3.6
    at = lambda x, y: ((x / w) * N, (y / h) * N)
    tri = lambda cx, cy, s: [at(cx + s * np.sin(k * TAU / 3), cy - s * np.cos(k * TAU / 3)) for k in range(4)]
    for k in range(3):   # three linked triangles
        cx, cy = 1 + .19 * np.sin(k * TAU / 3), 1.45 - .19 * np.cos(k * TAU / 3)
        draw.line(tri(cx, cy, .44), 255, 40, "curve")
    im2 = gaussian_filter(np.asarray(im, float) / 255, 1.5)
    x, y = U * w, V * h
    edge = np.minimum(np.minimum(x, w - x), h - y)
    along = np.where(h - y < np.minimum(x, w - x), x, y)
    t = (edge - .19) / .085
    weave_band = np.zeros((N, N))
    for s in (0, np.pi):
        weave_band = np.maximum(weave_band, step(.32, .2, np.abs(t - .75 * np.sin(along * TAU / .4 + s))))
    lines = np.maximum(step(.012, .008, np.abs(edge - .075)), step(.012, .008, np.abs(edge - .305)))
    gold_thread = np.clip(np.maximum(np.maximum(weave_band, lines), im2), 0, 1)
    threads = np.sin(TAU * U * 420) * np.sin(TAU * V * 640)
    fuzz, fade, folds = noise(rng, 200, 1000, -.3), noise(rng, 1, 12, 1.6), noise(rng, 2, 30, 1.2, 3)
    color = mix(np.array(dye) * (1 + .20 * fade + .10 * fuzz + .16 * threads)[..., None], np.array([.55, .36, .11]) * (1 + .12 * fuzz + .2 * threads)[..., None], gold_thread * .92)
    soot = step(.3, 2.2, noise(rng, 2, 40, 1.2)) * .35 + .35 * step(3.0, 3.6, y + .12 * folds)
    color = mix(color, np.array([.03, .024, .018]), np.clip(soot, 0, .6))
    return color, .0005 * threads + .0003 * fuzz + .0022 * gold_thread + .0015 * folds, np.clip(.88 - .3 * gold_thread + .04 * fuzz, .4, 1), .35 * gold_thread, 2.6


def banner_red(rng):
    return banner(rng, [.36, .018, .016])


def banner_blue(rng):
    return banner(rng, [.018, .055, .20])


def coal(rng):
    d1, d2, i = cells(rng, 260, .012)
    crack = np.exp(-((d2 - d1) / .010) ** 1.2)
    heat = np.clip(.62 * crack + .30 * step(-.6, 1.6, noise(rng, 2, 30, 1.2)) + .14 * rng.normal(size=260)[i] + .06 * noise(rng, 60, 700, .3), 0, 1)
    ash = step(.55, .15, heat) * step(-.5, 1.5, noise(rng, 20, 300, .6))
    color = mix([.022, .018, .016], [.30, .28, .26], ash * .6)
    glow = np.stack([heat ** 2.0, .27 * heat ** 2.9, .05 * heat ** 4.2], -1)
    return color, .02 * np.minimum(d2 - d1, .02) / .02 + .002 * noise(rng, 30, 400, .5), .95 + 0 * U, 0 * U, 1.0, glow


def fire(rng):
    """One tongue from root (V = 0, bottom) to tip: pale yellow heart, orange body, red ends."""
    y = 1 - V + .035 * noise(rng, 2, 14, 1.2, 4)
    body = np.interp(y, [0, .06, .25, .5, .75, .9, 1], [.16, .42, .95, 1.0, .62, .30, .13])
    hot = np.clip(body * (1 + .20 * noise(rng, 5, 60, 1, 5)), .04, 1.1) / 1.1
    glow = np.stack([hot, .47 * hot ** 1.55, .16 * hot ** 2.6], -1)
    return np.full((N, N, 3), .02), 0 * U, 1 + 0 * U, 0 * U, 1.0, glow


TAU = 2 * np.pi
ALL = [wood, oak, rock, slate, flag, gold, iron, shield_red, shield_gold, shield_blue, banner_red, banner_blue, coal, fire]


def paint(name, folder):
    f = next(q for q in ALL if q.__name__ == name)
    color, height, rough, metallic, size, *glow = f(np.random.default_rng(zlib.crc32(name.encode())))
    across = 2.0 if name.startswith("banner") else size
    down = {"banner_red": 3.6, "banner_blue": 3.6, "wood": 2.0, "oak": 2.0}.get(name, size)
    dx = (np.roll(height, -1, 1) - np.roll(height, 1, 1)) * .5 * N / across
    dy = (np.roll(height, -1, 0) - np.roll(height, 1, 0)) * .5 * N / down
    normal = np.stack([-dx, dy, np.ones_like(dx)], -1)
    normal /= np.linalg.norm(normal, axis=-1, keepdims=True)
    srgb = lambda c: np.where(c < .0031308, c * 12.92, 1.055 * np.maximum(c, 1e-9) ** (1 / 2.4) - .055)

    def write(kind, a, quality=93):
        Image.fromarray((np.clip(a, 0, 1) * 255 + .5).astype(np.uint8)).save(Path(folder) / f"{name}_{kind}.jpg", quality=quality, subsampling=0)
    write("color", srgb(np.clip(color, 0, 1)))
    write("normal", normal * .5 + .5, 95)
    write("rough", np.stack([rough, metallic, 0 * rough], -1))
    if glow:
        write("glow", srgb(np.clip(glow[0], 0, 1)), 95)
    return f"{name}: color {color.mean((0, 1)).round(3)}, slope {np.hypot(dx, dy).mean():.2f}" + (f", glow {glow[0].mean((0, 1)).round(3)}" if glow else "")


def main():
    folder = Path(sys.argv[1])
    folder.mkdir(parents=True, exist_ok=True)
    names = sys.argv[2:] or [f.__name__ for f in ALL]
    with ProcessPoolExecutor(6) as pool:
        for line in pool.map(paint, names, [folder] * len(names)):
            print(line, flush=True)


if __name__ == "__main__":
    main()
