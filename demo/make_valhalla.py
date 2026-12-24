"""Builds the second benchmark scene: Valhalla, a timber hall roofed with golden shields, with fires, a feast and Odin.

Usage: python make_valhalla.py <output folder>      (needs numpy)

Same output as make_palace.py: one OBJ per unique part plus layout.json. Y is up, units are meters.
"""
import json
import sys
from pathlib import Path

import numpy as np

from make_palace import TAU, box, drape, floor, grid, join, lathe, save

BAY, BAYS, NAVE, SIDE = 4.0, 12, 7.0, 12.0   # bay length, bays, pillar row and outer wall distance from the middle
EAVE, RIDGE, GAP = 6.4, 14.8, 1.3            # roof height at the wall and at the smoke opening, half width of the opening
SLOPE = np.arctan2(RIDGE - EAVE, SIDE + .2 - GAP)


def roof(x):
    return EAVE + (SIDE + .2 - abs(x)) * np.tan(SLOPE)


def move(mesh, offset=(0, 0, 0), yaw=0, pitch=0, roll=0, scale=1.0):
    """Scales, then rotates about X (pitch), Z (roll) and Y (yaw), in degrees, then moves."""
    a, b, c = np.radians([pitch, roll, yaw])
    X = np.array([[1, 0, 0], [0, np.cos(a), -np.sin(a)], [0, np.sin(a), np.cos(a)]])
    Z = np.array([[np.cos(b), -np.sin(b), 0], [np.sin(b), np.cos(b), 0], [0, 0, 1]])
    Y = np.array([[np.cos(c), 0, np.sin(c)], [0, 1, 0], [-np.sin(c), 0, np.cos(c)]])
    return mesh[0] * scale @ (Y @ Z @ X).T + offset, mesh[1], mesh[2]


def tube(points, radii, around=16, along=48, carve=None, flat=1.0):
    """Sweeps a circle along a smooth curve. carve(angle, t) scales the radius, flat squeezes it sideways."""
    points, radii = np.array(points, float), np.array(radii, float)
    k = np.linspace(0, 1, len(points))
    t = np.linspace(0, 1, along + 1)
    ext = np.concatenate([[2 * points[0] - points[1]], points, [2 * points[-1] - points[-2]]])
    i = np.minimum((t * (len(points) - 1)).astype(int), len(points) - 2)
    w = (t * (len(points) - 1) - i)[:, None]
    p0, p1, p2, p3 = ext[i], ext[i + 1], ext[i + 2], ext[i + 3]
    c = .5 * (2 * p1 + (p2 - p0) * w + (2 * p0 - 5 * p1 + 4 * p2 - p3) * w ** 2 + (3 * p1 - p0 - 3 * p2 + p3) * w ** 3)
    r = np.interp(t, k, radii)
    d = np.gradient(c, axis=0)
    d /= np.linalg.norm(d, axis=1, keepdims=True)
    n = np.zeros_like(c)
    side = np.cross(d[0], [0, 1, 0] if abs(d[0][1]) < .9 else [1, 0, 0])
    for j in range(len(c)):
        side = side - d[j] * (side @ d[j])
        side /= np.linalg.norm(side)
        n[j] = side
    b = np.cross(n, d)
    # Closed ends: the first and last ring shrink to a point.
    c, n, b, r, t = (np.concatenate([q[:1], q, q[-1:]]) for q in (c, n, b, r, t))
    r[0] = r[-1] = 0

    def position(u, v):
        j = np.rint(u * (len(c) - 1)).astype(int)
        a = v * TAU
        rr = r[j] * (carve(a, t[j]) if carve else 1)
        q = c[j] + (rr * np.cos(a) * flat)[..., None] * n[j] + (rr * np.sin(a))[..., None] * b[j]
        return q[..., 0], q[..., 1], q[..., 2]
    return grid(position, len(c) - 1, around)


def ball(center, radius, around=32, along=20, ripple=None):
    r = np.broadcast_to(radius, 3)
    s = np.linspace(-np.pi / 2, np.pi / 2, along + 1)
    p, f, t = lathe(np.stack([np.cos(s), np.sin(s)], 1), around, along, ripple)
    return p * r + center, f, t


def braid(strands, turns, depth):
    """Two crossing sets of carved ribbons, the basic Norse interlace."""
    def ripple(a, v):
        one, two = np.sin(a * strands + v * turns), np.sin(a * strands - v * turns)
        return 1 + depth * np.maximum(np.clip(one * 2.2, -1, 1), np.clip(two * 2.2, -1, 1))
    return ripple


def pillar():
    shaft = lathe([(.0, .55), (.46, .55), (.43, 1.2), (.40, 5.0), (.38, 9.0), (0, 9.0)], 144, 220, braid(4, 46, .075))
    return join(shaft, box(0, 8.7, 0, 1.05, .35, 1.05))


def pillar_foot():
    return join(box(0, 0, 0, 1.25, .25, 1.25), lathe([(0, .25), (.6, .25), (.62, .36), (.52, .44), (.56, .56), (.5, .62), (0, .62)], 64, 40))


def pillar_bands():
    ring = lambda y, r: lathe([(r - .06, y), (r + .05, y), (r + .08, y + .05), (r + .05, y + .1), (r + .07, y + .16), (r + .05, y + .22), (r + .08, y + .28), (r + .05, y + .34),
                               (r - .06, y + .34), (r - .06, y)], 160, 36, lambda a, v: 1 + .025 * np.sin(a * 24) * np.sin(v * np.pi))
    return join(ring(1.15, .46), ring(4.3, .44), ring(8.3, .42))


def dragon():
    """Carved dragon head on an arched neck. Grows out of a pillar at the origin toward +Z."""
    scales = lambda a, t: 1 + .09 * np.abs(np.sin(a * 6 + t * 70)) * np.abs(np.sin(a * 6 - t * 70))
    neck = tube([(0, -.9, .2), (0, -.25, .55), (0, .35, 1.15), (0, 1.05, 1.35), (0, 1.55, 1.75), (0, 1.5, 2.2)], [.2, .27, .27, .23, .2, .18], 48, 160, scales, .8)
    head = tube([(0, 1.45, 1.95), (0, 1.56, 2.3), (0, 1.5, 2.65), (0, 1.38, 3.0), (0, 1.42, 3.22)], [.14, .25, .19, .13, .07], 40, 48, lambda a, t: 1 + .06 * np.sin(t * 40), .85)
    jaw = tube([(0, 1.36, 2.2), (0, 1.2, 2.55), (0, 1.12, 2.9), (0, 1.17, 3.05)], [.1, .12, .08, .04], 24, 32, None, .9)
    parts = [neck, head, jaw]
    for s in (-1, 1):
        parts += [tube([(s * .12, 1.7, 2.2), (s * .26, 1.95, 1.95), (s * .3, 2.05, 1.6), (s * .2, 1.95, 1.35)], [.07, .06, .04, .01], 16, 40, lambda a, t: 1 + .12 * np.sin(t * 60)),
                  ball((s * .17, 1.66, 2.42), .055), ball((s * .06, 1.47, 3.2), .045),
                  tube([(s * .16, 1.55, 2.2), (s * .36, 1.62, 2.05), (s * .46, 1.75, 1.85)], [.05, .06, .01], 12, 20)]
        parts += [tube([(s * .08, 1.33 - .02 * k, 2.62 + .1 * k), (s * .085, 1.22 - .02 * k, 2.64 + .1 * k)], [.025, .003], 8, 6) for k in range(5)]
    for k in range(9):   # crest along the neck
        t = k / 8
        y, z = np.interp(t, [0, .3, .6, 1], [.05, .75, 1.45, 1.86]), np.interp(t, [0, .3, .6, 1], [.45, 1.0, 1.2, 1.85])
        parts.append(tube([(0, y, z), (0, y + .16, z - .16), (0, y + .2, z - .3)], [.07, .045, .005], 10, 10, None, .4))
    return join(*parts)


def shield_front(r=.75, around=64, along=30):
    """Domed round shield facing +Y: rim, eight raised rays, boss."""
    prof = [(0, -.03), (r, -.03), (r + .015, .015), (r, .05), (r * .93, .055), (r * .91, .035), (r * .6, .085), (r * .3, .105), (r * .27, .14), (r * .2, .21), (r * .09, .25), (0, .26)]
    p, f, t = lathe(prof, around, along)
    rad, a = np.hypot(p[:, 0], p[:, 2]), np.arctan2(p[:, 2], p[:, 0])
    p[:, 1] += .025 * (np.cos(a * 8 + rad * 5) > .55) * (rad > r * .33) * (rad < r * .9) * (p[:, 1] > 0)
    return p, f, t


def shield_roof():
    """One bay of one roof side, seen from below: staggered rows of shields. The eave is at the origin, it climbs toward -X."""
    length = (SIDE + .2 - GAP) / np.cos(SLOPE)
    rows = 12
    tile = move(shield_front(.65, 56, 20), pitch=180)
    parts = []
    for i in range(rows):
        for j in range(3):
            z = (j - 1) * BAY / 3 + (.33 if i % 2 else -.33)
            parts.append(move(tile, (-(i + .5) * length / rows, -.06, z), roll=-4))
    flat = join(*parts)
    return move(flat, roll=-np.degrees(SLOPE))


def roof_boards():
    length = (SIDE + .2 - GAP) / np.cos(SLOPE)
    boards = [box(-(i + .5) * length / 28, .06 + .03 * (i % 2), 0, length / 28 + .02, .12, BAY + .02) for i in range(28)]
    return move(join(*boards), roll=-np.degrees(SLOPE))


def truss():
    """Beams across the nave and aisles, rafters and curved braces, all with chamfered carving."""
    def beam(a, b, w):
        a, b = np.array(a, float), np.array(b, float)
        return tube([a, a * .67 + b * .33, a * .33 + b * .67, b], [w] * 4, 24, 90, lambda q, t: (1 + .05 * np.sin(t * 150)) / np.maximum(np.abs(np.cos(q)), np.abs(np.sin(q))) ** .8)
    parts = [beam((-NAVE - .5, 9.25, 0), (NAVE + .5, 9.25, 0), .2)]
    parts.append(beam((-GAP - .3, roof(GAP) - .7, 0), (GAP + .3, roof(GAP) - .7, 0), .15))
    for s in (-1, 1):
        parts += [beam((s * (SIDE + .1), roof(SIDE) - .32, 0), (s * GAP, roof(GAP) - .32, 0), .17), beam((s * SIDE, 5.9, 0), (s * NAVE, 7.9, 0), .15),
                  tube([(s * NAVE, 6.9, 0), (s * 5.6, 7.7, 0), (s * 4.5, 8.7, 0), (s * 4.0, 9.2, 0)], [.17, .15, .14, .12], 20, 60, braid(2, 30, .06)),
                  tube([(s * 3.6, 9.4, 0), (s * 3.3, 10.6, 0), (s * 2.4, 12.0, 0), (s * .9, 13.5, 0)], [.14, .13, .12, .1], 20, 60, braid(2, 30, .06))]
    return join(*parts)


def spear(length=3.2):
    return join(tube([(0, 0, 0), (0, length * .5, 0), (0, length, 0)], [.026, .024, .02], 12, 8),
                move(tube([(0, 0, 0), (0, .12, 0), (0, .24, 0), (0, .55, 0)], [.03, .035, .085, .002], 12, 30, None, .28), (0, length - .05, 0)))


def purlin():
    return join(box(0, 9.05, 0, .42, .4, BAY + .02), *[box(0, 8.95, (k - 7.5) * BAY / 16, .5, .1, .12) for k in range(16)])


def plank_wall(width=BAY, height=7.0, n=10):
    """Planks with rounded faces between two posts, on a stone foot."""
    w = width / n
    planks = [grid(lambda u, v, i=i: ((i + u - n / 2) * w, .8 + v * (height - .8), .12 + .05 * np.sin(u * np.pi) ** .5 + .006 * np.sin(v * 60 + i * 2 + 3 * np.sin(u * 5))), 10, 60) for i in range(n)]
    rails = [box(0, y, .16, width, .22, .16) for y in (2.9, 5.4)]
    return join(*planks, *rails, box(0, .6, 0, width, height - .6, .22))


def wall_foot():
    rng = np.random.default_rng(4)
    stones = []
    for row in range(2):
        x = -BAY / 2
        while x < BAY / 2 - .01:
            w = min(rng.uniform(.4, .8), BAY / 2 - x)
            if BAY / 2 - x - w < .25:
                w = BAY / 2 - x
            stones.append(ball((x + w / 2, .2 + row * .4, .1), (w * .52, .22, .22), 20, 12, lambda a, v, q=rng.uniform(0, 6): 1 + .05 * np.sin(a * 3 + q) * np.sin(v * 9 + q)))
            x += w
    return join(*stones, box(0, 0, 0, BAY, .8, .3))


def gable(door):
    """End wall of the hall, planks up to the roof, with an open doorway or closed."""
    planks = []
    for i in range(-31, 31):
        x = (i + .5) * .4
        low = 7.4 if door and abs(x) < 3.2 else 0
        planks.append(box(x, low, 0, .404, roof(max(abs(x), GAP)) + .5 - low, .22 + .05 * (i % 2)))
    frame = []
    if door:
        for s in (-1, 1):
            frame.append(tube([(s * 3.35, 0, 0), (s * 3.35, 2.4, 0), (s * 3.35, 4.8, 0), (s * 3.35, 7.2, 0), (s * 2.6, 8.0, 0), (0, 8.7, 0)], [.42, .4, .38, .36, .33, .3], 48, 240, braid(3, 60, .1)))
    return join(*planks, *[box(0, y, 0, 25, .3, .42) for y in (9.0,)], *frame)


def hearth():
    rng = np.random.default_rng(2)
    stones = []
    for x in (-1.0, 1.0):
        for k in range(13):
            stones.append(ball((x, .22, (k - 6) * .5), (.27, .27, .27), 20, 12, lambda a, v, q=rng.uniform(0, 6): 1 + .08 * np.sin(a * 3 + q) * np.cos(v * 7 + q)))
    for z in (-3.1, 3.1):
        for k in range(4):
            stones.append(ball(((k - 1.5) * .52, .22, z), (.28, .27, .25), 20, 12))
    return join(*stones, box(0, 0, 0, 1.9, .12, 6.1))


def bed(w, d, n):
    """Lumpy glowing coals, closed below."""
    def position(u, v):
        x, z = (v - .5) * w, (u - .5) * d
        edge = np.minimum(np.minimum(u, 1 - u) * d, np.minimum(v, 1 - v) * w)
        y = .10 + .22 * np.clip(edge * 4, 0, 1) + .05 * np.sin(x * 17 + np.sin(z * 9) * 2) * np.sin(z * 15 + 1.7 * np.sin(x * 11)) * np.clip(edge * 6, 0, 1)
        return x, y, z
    return join(grid(position, int(n * d / w), n), box(0, .02, 0, w, .08, d))


def flame(height=1.0, seed=0):
    """A few twisting tongues of fire."""
    rng = np.random.default_rng(seed)
    parts = []
    for k in range(5):
        a, h, q = k * 1.3 + rng.uniform(0, 1), height * rng.uniform(.55, 1), rng.uniform(0, 6)
        x, z = .2 * np.cos(a), .2 * np.sin(a)
        pts = [(x + .1 * t * np.sin(t * 5 + q), .2 + t * h, z + .1 * t * np.cos(t * 4 + q)) for t in np.linspace(0, 1, 6)]
        parts.append(tube(pts, [.05, .13, .12, .08, .04, .004], 16, 30, lambda a, t: 1 + .15 * np.sin(a * 3 + t * 12)))
    return join(*parts)


def logs():
    rng = np.random.default_rng(8)
    parts = []
    for k in range(9):
        z, a = (k - 4) * .62, rng.uniform(-.9, .9)
        dx, dz = .62 * np.cos(a), .62 * np.sin(a)
        parts.append(tube([(-dx, .36, z - dz), (0, .45 + rng.uniform(0, .1), z), (dx, .38, z + dz)], [.1, .11, .09], 20, 40, lambda q, t: 1 + .08 * np.sin(q * 9 + np.sin(t * 20))))
    return join(*parts)


def table():
    parts = [box((k - 1.5) * .26, .74, 0, .25, .08, 3.7) for k in range(4)]
    for z in (-1.35, 1.35):
        for s in (-1, 1):
            parts.append(tube([(s * .5, 0, z), (s * .3, .3, z), (s * .2, .55, z), (s * .36, .76, z)], [.07, .06, .06, .07], 16, 30, braid(2, 20, .08)))
        parts.append(box(0, .3, z, .75, .09, .1))
    parts.append(box(0, .32, 0, .1, .06, 2.7))
    for s in (-1, 1):   # benches
        parts += [box(s * .95, .4, 0, .34, .07, 3.6)] + [box(s * .95, 0, z, .28, .4, .09) for z in (-1.4, 0, 1.4)]
    return join(*parts)


def feast():
    """Goblets, plates, bowls and drinking horns for one table."""
    rng = np.random.default_rng(5)
    parts = []
    for k in range(6):
        for s in (-1, 1):
            z = (k - 2.5) * .58
            parts.append(move(lathe([(0, 0), (.13, 0), (.17, .03), (.165, .04), (.12, .015), (0, .012)], 40, 12), (s * .32, .82, z)))
            parts.append(move(lathe([(0, 0), (.05, 0), (.05, .01), (.012, .03), (.012, .09), (.045, .12), (.055, .2), (.048, .2), (.038, .13), (0, .12)], 28, 24), (s * .16, .82, z + rng.uniform(.1, .2))))
    for k in range(3):
        parts.append(move(lathe([(0, 0), (.1, 0), (.19, .1), (.2, .13), (.18, .13), (.09, .03), (0, .03)], 48, 20, lambda a, v: 1 + .03 * np.sin(a * 16)), (0, .82, (k - 1) * 1.15)))
        horn = tube([(0, .06, 0), (.12, .06, .04), (.24, .09, .02), (.33, .17, -.03)], [.055, .045, .03, .006], 20, 30, lambda a, t: 1 + .05 * np.sin(t * 50))
        parts.append(move(horn, (-.1, .82, (k - 1) * 1.15 + .5), yaw=rng.uniform(0, 360)))
    return join(*parts)


def raven():
    """Sitting raven, about 0.6 m, facing +Z."""
    feathers = lambda a, t: 1 + .05 * np.sin(a * 8 + t * 40)
    parts = [tube([(0, .1, -.24), (0, .2, -.08), (0, .34, .06), (0, .47, .12), (0, .53, .16)], [.05, .13, .14, .08, .075], 28, 50, feathers), ball((0, .54, .17), (.08, .08, .09)),
             tube([(0, .54, .23), (0, .54, .31), (0, .49, .38)], [.04, .028, .003], 14, 16), tube([(0, .12, -.18), (0, .04, -.36), (0, -.04, -.52)], [.08, .07, .05], 20, 20, None, 1.3)]
    for s in (-1, 1):
        parts += [tube([(s * .11, .38, .06), (s * .16, .27, -.08), (s * .09, .1, -.34)], [.05, .1, .012], 20, 40, feathers, .45), tube([(s * .05, .14, 0), (s * .05, 0, .02), (s * .05, 0, .1)], [.02, .013, .01], 8, 10)]
    return join(*parts)


def odin():
    """Seated king with cloak, long beard, winged helmet and a spear. Sized for a throne, facing +Z."""
    cloth = lambda n, d: (lambda a, t: 1 + d * np.sin(a * n + 2 * np.sin(t * 5)))
    parts = [tube([(0, .95, -.1), (0, 1.3, -.08), (0, 1.75, -.06), (0, 2.1, -.08), (0, 2.25, -.06)], [.42, .4, .47, .36, .15], 72, 90, cloth(13, .05)),
             ball((0, 2.48, 0), (.17, .22, .19)), tube([(0, 2.38, .12), (0, 2.1, .27), (0, 1.75, .36), (0, 1.45, .36)], [.13, .17, .12, .01], 48, 70, cloth(9, .12)),
             lathe([(0, 2.5), (.2, 2.5), (.21, 2.56), (.19, 2.62), (.15, 2.74), (.06, 2.84), (.02, 2.92), (0, 2.93)], 48, 30, lambda a, v: 1 + .03 * np.abs(np.sin(a * 4))),
             tube([(0, 2.5, .18), (0, 2.45, .22), (0, 2.4, .2)], [.03, .035, .03], 12, 10)]
    for s in (-1, 1):
        parts += [tube([(s * .2, 1.0, -.05), (s * .27, 1.06, .35), (s * .3, 1.02, .75), (s * .3, .6, .86), (s * .3, .12, .86)], [.25, .24, .22, .2, .24], 56, 110, cloth(10, .08)),
                  ball((s * .3, .1, 1.03), (.12, .1, .22)),
                  tube([(s * .4, 2.0, -.06), (s * .62, 1.7, .02), (s * .66, 1.42, .25), (s * .62, 1.42, .62)], [.17, .15, .13, .08], 36, 70, cloth(7, .07)),
                  ball((s * .62, 1.42, .7), (.08, .08, .11))]
        for k in range(5):   # helmet wings
            parts.append(tube([(s * .19, 2.6 + .02 * k, .02 - .03 * k), (s * (.3 + .02 * k), 2.75 + .07 * k, -.06 - .05 * k), (s * (.3 + .03 * k), 2.95 + .09 * k, -.14 - .06 * k)], [.035, .05, .006], 12, 24, None, .35))
    return join(*parts, move(spear(3.6), (.66, .0, .74)))


def throne():
    parts = [box(0, 0, 0, 2.1, .35, 1.7), box(0, .35, -.1, 1.7, .5, 1.2), box(0, .35, -.72, 1.75, 2.6, .18)]
    for s in (-1, 1):
        parts += [tube([(s * .95, .3, -.7), (s * .95, 1.4, -.7), (s * .95, 2.5, -.7), (s * .95, 3.4, -.7)], [.15, .14, .13, .12], 40, 160, braid(3, 40, .1)),
                  tube([(s * .92, 1.2, -.7), (s * .92, 1.25, 0), (s * .92, 1.22, .5), (s * .92, 1.35, .75), (s * .92, 1.5, .62)], [.11, .11, .12, .12, .04], 32, 80, braid(3, 26, .09)),
                  tube([(s * .92, .3, .5), (s * .92, .8, .5), (s * .92, 1.2, .5)], [.11, .09, .11], 32, 40, braid(3, 14, .09))]
    parts.append(tube([(-.95, 3.3, -.7), (-.5, 3.75, -.7), (0, 3.95, -.7), (.5, 3.75, -.7), (.95, 3.3, -.7)], [.12, .13, .15, .13, .12], 40, 160, braid(3, 40, .1)))
    # Interlaced knot in the back rest.
    k = np.linspace(0, TAU, 49)
    parts.append(tube(np.stack([.55 * np.sin(2 * k), 2.3 + .75 * np.sin(3 * k + .6), -.6 + .05 * np.cos(5 * k)], 1), [.055] * 49, 16, 400))
    return join(*parts)


def dais():
    return join(*[box(0, k * .22, -k * .25, 9.5 - k * 1.0, .22, 6.0 - k * .9) for k in range(4)])


def world_tree():
    """Yggdrasil as a relief: roots, trunk and branches that divide six times. Stands on the back wall, facing +Z."""
    rng = np.random.default_rng(11)
    parts = [tube([(0, 0, 0), (.12, 1.5, .1), (-.1, 3.0, .12), (.05, 4.2, .1)], [.62, .42, .36, .33], 60, 160, lambda a, t: 1 + .13 * np.sin(a * 7 + t * 9 + np.sin(t * 14)))]

    def branch(p, angle, length, radius, depth):
        bend = rng.uniform(-.35, .35)
        pts = [p]
        for k in range(1, 4):
            a = angle + bend * k / 3
            pts.append(pts[-1] + np.array([np.sin(a), np.cos(a), rng.uniform(-.12, .12)]) * length / 3)
        parts.append(tube(pts, np.linspace(radius, radius * .66, 4), max(8, int(radius * 90)), 24, lambda a, t: 1 + .08 * np.sin(a * 5 + t * 10)))
        if depth:
            for s in (-1, 1):
                branch(pts[-1], angle + bend + s * rng.uniform(.3, .62), length * rng.uniform(.68, .84), radius * .64, depth - 1)
        else:
            for k in range(3):
                parts.append(ball(pts[-1] + rng.uniform(-.13, .13, 3), (.1, .12, .035), 10, 6))
    for s in (-1, 0, 1):
        branch(np.array([.05 + s * .08, 4.0, .1]), s * .75, 1.9, .24, 5)
        parts.append(tube([(s * .2, .7, .05), (s * 1.0 + .1, .35, .1), (s * 2.2 + .2, .3, .05), (s * 3.3 + .3, .02, .1)], [.3, .22, .14, .03], 28, 60, lambda a, t: 1 + .1 * np.sin(a * 5 + t * 12)))
    return join(*parts)


def brazier():
    parts = [lathe([(0, 1.0), (.2, 1.02), (.42, 1.2), (.46, 1.34), (.42, 1.34), (.36, 1.2), (0, 1.12)], 64, 36, lambda a, v: 1 + .03 * np.sin(a * 12))]
    for k in range(3):
        a = k * TAU / 3
        parts.append(tube([(.5 * np.cos(a), 0, .5 * np.sin(a)), (.18 * np.cos(a), .5, .18 * np.sin(a)), (.3 * np.cos(a), 1.12, .3 * np.sin(a))], [.035, .03, .035], 12, 40, lambda q, t: 1 + .15 * np.sin(q * 2 + t * 30)))
    return join(*parts)


WOOD, OAK, SLATE, ROCK, GOLD, IRON, RED, BLUE, COAL, FIRE = "wood", "oak", "slate", "rock", "gold", "iron", "red", "blue", "coal", "fire"
MATERIALS = {  # linear base color, metallic, roughness, emitted light
    WOOD: [.23, .115, .05, 0, .7], OAK: [.40, .24, .12, 0, .6], SLATE: [.17, .17, .18, 0, .4], ROCK: [.36, .34, .31, 0, .85], GOLD: [.90, .62, .25, 1, .3],
    IRON: [.16, .16, .17, 1, .5], RED: [.55, .03, .03, 0, .9], BLUE: [.03, .10, .45, 0, .9],
    COAL: [.02, .02, .02, 0, 1, 14, 3.6, .6], FIRE: [.02, .02, .02, 0, 1, 24, 9, 1.8],
}


CAMERAS = [  # eye, target
    [[0, 2.0, 21.5], [0, 4.6, -6]], [[-8.6, 1.7, 17.0], [-10.4, 3.0, 2]], [[2.6, 1.7, -11.8], [-.6, 3.4, -22]], [[-5.6, 7.2, 13.0], [2.5, 7.0, -4]],
]


def layout():
    out = []
    put = lambda part, material, x, y, z, yaw=0: out.append([part, material, round(x, 3), round(y, 3), round(z, 3), yaw])
    half = BAYS * BAY / 2
    for j in range(BAYS):
        z = (j + .5) * BAY - half
        for i in range(6):
            put("floor", SLATE if (i + j) % 2 else ROCK, (i - 2.5) * BAY, 0, z)
        for s in (-1, 1):
            put("shield_roof", GOLD, s * (SIDE + .2), EAVE, z, 0 if s > 0 else 180)
            put("roof_boards", WOOD, s * (SIDE + .2), EAVE, z, 0 if s > 0 else 180)
            put("purlin", WOOD, s * NAVE, 0, z)
            put("plank_wall", OAK, s * (SIDE + .1), 0, z, -90 if s > 0 else 90)
            put("wall_foot", ROCK, s * (SIDE + .1), 0, z, -90 if s > 0 else 90)
            put("wall_shield", (RED, GOLD, BLUE)[j % 3], s * (SIDE - .2), 4.1, z, -90 if s > 0 else 90)
            put("wall_spears", IRON, s * (SIDE - .16), 4.1, z, -90 if s > 0 else 90)
            put("drape", RED if (j + (s > 0)) % 2 else BLUE, s * NAVE, 8.9, z, 90)
            if 1 <= j <= 9:
                put("table", OAK, s * 4.3, 0, z)
                put("feast", GOLD, s * 4.3, 0, z)
    for j in range(BAYS + 1):
        z = j * BAY - half
        if 0 < j < BAYS:
            put("truss", WOOD, 0, 0, z)
            for s in (-1, 1):
                put("pillar", OAK, s * NAVE, 0, z)
                put("pillar_foot", ROCK, s * NAVE, 0, z)
                put("pillar_bands", GOLD, s * NAVE, 0, z)
                put("dragon", OAK if j % 2 else GOLD, s * (NAVE - .2), 5.6, z, -90 if s > 0 else 90)
    put("gable_door", OAK, 0, 0, half + .15)
    put("gable", OAK, 0, 0, -half - .15)
    for z in (-7, 2, 11):
        put("hearth", ROCK, 0, 0, z)
        put("coals", COAL, 0, 0, z)
        put("logs", WOOD, 0, 0, z)
        for k in range(4):
            put("flame_b" if k % 2 else "flame_a", FIRE, 0, .12, z + (k - 1.5) * 1.45, k * 77)
    put("dais", SLATE, 0, 0, -20)
    put("throne", GOLD, 0, .88, -21.2)
    put("odin", ROCK, 0, .88, -21.2)
    put("world_tree", GOLD, 0, .0, -23.75)
    for s in (-1, 1):
        put("raven", IRON, s * .95, 4.32, -21.9, 15 * s)
        for z in (-15.5, -19.5):
            put("brazier", IRON, s * 5.4, 0, z)
            put("brazier_coals", COAL, s * 5.4, 1.06, z)
            put("flame_a", FIRE, s * 5.4, 1.1, z, 40 * s)
    return out


def parts():
    upright = move(shield_front(.85), pitch=90)
    crossed = join(*[move(spear(3.4), (s * 1.12, -1.3, 0), roll=s * 41) for s in (-1, 1)])
    round_bed = lathe([(0, 0), (.36, .06), (.3, .2), (.15, .27), (0, .28)], 40, 20, lambda a, v: 1 + .08 * np.sin(a * 7 + v * 9))
    return dict(pillar=pillar(), pillar_foot=pillar_foot(), pillar_bands=pillar_bands(), dragon=dragon(), shield_roof=shield_roof(), roof_boards=roof_boards(), truss=truss(),
                purlin=purlin(), plank_wall=plank_wall(), wall_foot=wall_foot(), wall_shield=upright, wall_spears=crossed, gable_door=gable(True), gable=gable(False), floor=floor(),
                hearth=hearth(), coals=bed(1.6, 5.9, 60), logs=logs(), flame_a=flame(1.05, 1), flame_b=flame(.8, 2), table=table(), feast=feast(), drape=drape(), raven=raven(),
                odin=odin(), throne=throne(), dais=dais(), world_tree=world_tree(), brazier=brazier(), brazier_coals=round_bed)


def main():
    folder = Path(sys.argv[1])
    folder.mkdir(parents=True, exist_ok=True)
    counts = {name: save(folder, name, mesh) for name, mesh in parts().items()}
    items = layout()
    (folder / "layout.json").write_text(json.dumps({"materials": MATERIALS, "cameras": CAMERAS, "items": items}, default=float))
    print(counts)
    print(len(items), "objects,", sum(counts[i[0]] for i in items), "triangles")


if __name__ == "__main__":
    main()
