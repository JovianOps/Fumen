"""Builds the benchmark scene: a carved two-storey courtyard with vaults, statues, balusters and drapes.

Usage: python make_palace.py <output folder>      (needs numpy)

Writes one OBJ per unique part plus layout.json, which places them. Y is up, units are meters. The parts carry
real triangles instead of normal maps, so the scene is heavy on purpose.
"""
import json
import sys
from pathlib import Path

import numpy as np

TAU = 2 * np.pi


def grid(position, nu, nv, closed_u=False):
    """Mesh from position(u, v) with u, v in 0..1. Front faces point along dP/du x dP/dv."""
    u, v = np.meshgrid(np.linspace(0, 1, nu + 1), np.linspace(0, 1, nv + 1), indexing="ij")
    p = np.stack(np.broadcast_arrays(*position(u, v)), -1).reshape(-1, 3).astype(float)
    i, j = np.meshgrid(np.arange(nu), np.arange(nv), indexing="ij")
    a = (i * (nv + 1) + j).ravel()
    b, c, d = a + nv + 1, a + nv + 2, a + 1
    return p, np.concatenate([np.stack([a, b, c], 1), np.stack([a, c, d], 1)]), unwrap(p.reshape(nu + 1, nv + 1, 3))


SHIFT = np.random.default_rng(1)


def unwrap(p):
    """Texture coordinates in meters along the patch, its longer side along V, so wood grain follows every beam.
    Each patch starts somewhere else in the texture. Closed rings get whole meters, so they have no seam."""
    lengths = []
    for axis in (0, 1):
        q = np.moveaxis(p, axis, 0)
        s = np.concatenate([[0], np.cumsum(np.quantile(np.linalg.norm(np.diff(q, axis=0), axis=2), .75, axis=1))])
        if s[-1] > .6 and np.abs(q[0] - q[-1]).max() < 1e-6:
            s *= round(s[-1]) / s[-1]
        lengths.append(s)
    u, v = np.meshgrid(*lengths, indexing="ij")
    if lengths[0][-1] > lengths[1][-1]:
        u, v = -v, u
    return np.stack([u.ravel(), v.ravel()], 1) + SHIFT.random(2) * 4


def join(*parts):
    ps, fs, ts, base = [], [], [], 0
    for p, f, t in parts:
        ps.append(p)
        fs.append(f + base)
        ts.append(t)
        base += len(p)
    return np.concatenate(ps), np.concatenate(fs), np.concatenate(ts)


def box(x, y, z, w, h, d):
    """Closed box, x/z centered, resting on y."""
    sides = []
    for axis in range(3):
        for s in (-1, 1):
            n, a, b = np.zeros(3), np.zeros(3), np.zeros(3)
            n[axis], a[(axis + 1) % 3], b[(axis + 2) % 3] = s, 1, s
            sides.append(grid(lambda u, v: [(0.5 * n[k] + (u - .5) * a[k] + (v - .5) * b[k]) * (w, h, d)[k] for k in range(3)], 1, 1))
    p, f, t = join(*sides)
    return p + [x, y + h / 2, z], f, t


def lathe(profile, around, along, ripple=None):
    """Turns a (radius, height) profile around Y. ripple(angle, t) scales the radius."""
    profile = np.array(profile, float)
    s = np.concatenate([[0], np.cumsum(np.linalg.norm(np.diff(profile, axis=0), axis=1))])
    s /= s[-1]

    def position(u, v):
        r, y = np.interp(v, s, profile[:, 0]), np.interp(v, s, profile[:, 1])
        a = -u * TAU
        if ripple:
            r = r * ripple(a, v)
        return r * np.cos(a), y, r * np.sin(a)
    return grid(position, around, along)


def column():
    flutes = lambda a, v: 1 - .055 * np.abs(np.sin(a * 10)) ** .6
    shaft = lathe([(.34, .42), (.35, 1.5), (.29, 3.5)], 160, 24, flutes)
    base = lathe([(.0, .0), (.48, .0), (.48, .12), (.42, .14), (.46, .2), (.46, .26), (.38, .3), (.40, .36), (.35, .42)], 64, 40)
    leaves = lathe([(.29, 3.5), (.33, 3.54), (.30, 3.6), (.34, 3.75), (.47, 3.92), (.40, 3.97), (.0, 3.98)], 192, 40,
                   lambda a, v: 1 + .13 * np.sin(a * 8 + v * 5) * np.sin(v * np.pi) * np.cos(v * 22))
    return join(shaft, base, leaves, box(0, 3.96, 0, 1.0, .12, 1.0), box(0, 0, 0, 1.0, .06, 1.0))


def arch(span=4.0, depth=.8, wall=5.6):
    """Wall panel with a round, moulded opening. Its columns stand at +-span/2; springs at y=4.08."""
    r, spring = span / 2 - .42, 4.08
    mould = np.array([(0, -.5), (0, -.36), (.05, -.32), (.05, -.24), (.0, -.2), (.0, .2), (.05, .24), (.05, .32), (0, .36), (0, .5)])
    k = np.linspace(0, 1, len(mould))

    def soffit(u, v):
        a, rr = np.pi * u, r + np.interp(v, k, mould[:, 0])
        return rr * np.cos(a), spring + rr * np.sin(a), np.interp(v, k, mould[:, 1]) * depth
    inner = grid(lambda u, v: soffit(u, 1 - v), 64, 36)
    parts = [inner]
    top = spring + r + .07
    for side in (1, -1):
        def face(u, v, side=side):
            a = np.pi * (u if side > 0 else 1 - u)
            c, s = np.cos(a), np.sin(a)
            reach = np.minimum((span / 2) / np.maximum(np.abs(c), 1e-6), (top - spring) / np.maximum(s, 1e-6))
            d = r + (reach - r) * (1 - v)
            rib = .035 * (np.abs(((d - r) / .16) % 1 - .5) < .25) * (d < r + .34) * (d > r + .01)
            return d * c, spring + d * s, side * (depth / 2 + rib)
        parts.append(grid(face, 96, 24))
    return join(*parts, box(0, top, 0, span, .35, depth), box(0, top + .35, 0, span, .1, depth + .3))


def vault(span=4.0, n=40):
    """Groin vault bay with ribs, seen from below."""
    def position(u, v):
        x, z = (u - .5) * 2, (v - .5) * 2
        edge = np.maximum(np.abs(x), np.abs(z))
        h = np.sqrt(np.maximum(1 - np.minimum(np.abs(x), np.abs(z)) ** 2, 0))
        rib = .05 * (np.abs(np.abs(x) - np.abs(z)) < .06) + .04 * (edge > .94)
        return x * span / 2, 4.3 + 1.45 * h - rib, z * span / 2
    p, f, t = grid(position, n * 2, n * 2)
    return join((p, f, t), box(0, 5.85, 0, span, .2, span))


def baluster():
    return lathe([(.0, 0), (.085, 0), (.085, .06), (.045, .1), (.09, .3), (.075, .4), (.035, .6), (.06, .66), (.035, .7), (.085, .78),
                  (.085, .84), (.0, .84)], 24, 40)


def rail(length=4.0):
    return join(box(0, .84, 0, length, .1, .3), box(0, .94, 0, length, .06, .38), box(0, -.08, 0, length, .08, .34))


def statue():
    """Twisted, folded figure on a plinth: concave, smooth and dense."""
    def position(u, v):
        a = -u * TAU
        y = v * 2.3
        body = np.interp(v, [0, .05, .35, .55, .68, .78, .82, .86, .93, 1], [.46, .44, .27, .24, .33, .30, .11, .15, .16, 0.0])
        folds = 1 + np.interp(v, [0, .5, .7, .8, 1], [.22, .12, .05, 0, 0]) * np.sin(a * 11 + v * 9 + 1.5 * np.sin(a * 2))
        squash = np.interp(v, [0, .6, .75, .82, 1], [1, .72, .62, 1, 1])
        sway = .1 * np.sin(v * 5)
        c, s = body * folds * np.cos(a), body * folds * np.sin(a) * squash
        tw = v * .9
        return c * np.cos(tw) - s * np.sin(tw) + sway, 1.0 + y, c * np.sin(tw) + s * np.cos(tw)
    halo = knot(2, 3, .5, .055, 260, 14)
    halo = (halo[0][:, [0, 2, 1]] * [1, 1, -1] + [.0, 3.75, 0], halo[1], halo[2])
    return join(grid(position, 180, 150), halo, box(0, 0, 0, 1.3, .15, 1.3), box(0, .15, 0, 1.05, .75, 1.05), box(0, .9, 0, 1.2, .1, 1.2))


def knot(p_, q_, size, tube, nu, nv):
    def center(t):
        r = 2 + np.cos(q_ * t)
        return np.stack([r * np.cos(p_ * t), r * np.sin(p_ * t), -np.sin(q_ * t)], -1) * size / 3

    def position(u, v):
        t = u * TAU
        c, d = center(t), center(t + .001) - center(t - .001)
        d /= np.linalg.norm(d, axis=-1, keepdims=True)
        n = np.cross(d, np.broadcast_to([0, 0, 1.0], d.shape))
        n /= np.linalg.norm(n, axis=-1, keepdims=True)
        b = np.cross(d, n)
        a = v[..., None] * TAU
        q = c + tube * (np.cos(a) * n + np.sin(a) * b)
        return q[..., 0], q[..., 1], q[..., 2]
    return grid(position, nu, nv)


def fountain():
    bowl = lambda r, y, h: lathe([(0, y - h * .5), (r * .3, y - h * .4), (r * .8, y), (r, y + h * .35), (r * .95, y + h * .4), (r * .75, y + h * .1), (0, y)],
                                 192, 40, lambda a, v: 1 + .04 * np.cos(a * 16) * np.sin(v * np.pi))
    pool = lathe([(2.6, 0), (2.6, .5), (2.7, .55), (2.7, .65), (2.3, .65), (2.3, .1), (0, .1)], 128, 40)
    stem = lathe([(.5, .1), (.3, .5), (.22, 1.1), (.3, 1.3), (.18, 1.6), (.14, 2.2), (.2, 2.4), (0, 2.5)], 96, 60, lambda a, v: 1 + .08 * np.sin(a * 8 + v * 20))
    p, f, t = knot(3, 5, .55, .06, 480, 16)
    return join(pool, stem, bowl(1.5, 1.3, .5), bowl(.8, 2.2, .35), (p + [0, 3.0, 0], f, t))


def drape():
    """Hanging cloth, 2 m wide and 3.6 m long. A thin closed sheet, so both sides are solid."""
    def sheet(side):
        def position(u, v):
            w = 1 - .25 * np.sin(v * np.pi)
            z = .13 * np.sin(u * 34 + 1.2 * np.sin(v * 4)) * (.35 + .65 * v) + .05 * np.sin(v * 9)
            return (u - .5) * 2 * w, -v * 3.6, z + side * .012
        return position
    front = grid(lambda u, v: sheet(1)(u, 1 - v), 160, 60)
    back = grid(lambda u, v: sheet(-1)(1 - u, 1 - v), 160, 60)
    return join(front, back)


def floor(size=4.0, n=5):
    tile = size / n
    tiles = [box((i - n / 2 + .5) * tile, -.1, (j - n / 2 + .5) * tile, tile * .985, .1, tile * .985) for i in range(n) for j in range(n)]
    return join(*tiles, box(0, -.3, 0, size, .19, size))


def stairs(steps=12, width=3.0):
    return join(*[box(0, 0, i * .3, width, (i + 1) * .16, .3) for i in range(steps)])


def wall(w=4.0, h=6.2):
    """Panelled outer wall."""
    def position(u, v):
        x, y = (u - .5) * w, v * h
        inset = (np.abs(x) < w * .38) & (np.abs(((y - .4) % 2.7) - 1.15) < 1.0) & (y > .4) & (y < h - .4)
        frame = (np.abs(np.abs(x) - w * .38) < .07) & (y > .3) & (y < h - .3)
        return x, y, .18 - .07 * inset + .04 * frame
    return join(grid(position, 100, 120), box(0, 0, 0, w, h, .3))


def save(folder, name, mesh, unwrapped=False):
    p, f, own_t = mesh
    face = np.cross(p[f[:, 1]] - p[f[:, 0]], p[f[:, 2]] - p[f[:, 0]])
    keep = np.linalg.norm(face, axis=1) > 1e-12
    f, face = f[keep], face[keep]
    # Average normals by position, but only over faces within 50 degrees of each other, so carved edges stay sharp.
    unit = face / np.linalg.norm(face, axis=1, keepdims=True)
    _, weld = np.unique(np.round(p, 5), axis=0, return_inverse=True)
    weld = weld.ravel()
    corner = weld[f]
    order = np.argsort(corner.ravel(), kind="stable")  # face corners, grouped by position
    count = np.bincount(corner.ravel())
    first, count = (np.cumsum(count) - count)[corner.ravel()], count[corner.ravel()]
    own = np.repeat(np.arange(corner.size), count)
    other = order[np.repeat(first - np.cumsum(count) + count, count) + np.arange(len(own))] // 3
    near = np.einsum("ij,ij->i", unit[own // 3], unit[other]) > .64
    normals = np.zeros((corner.size, 3))
    np.add.at(normals, own[near], face[other[near]])
    normals = (normals / np.maximum(np.linalg.norm(normals, axis=1, keepdims=True), 1e-12)).reshape(-1, 3, 3)
    table, index = np.unique(np.round(normals.reshape(-1, 3), 3), axis=0, return_inverse=True)
    index = index.reshape(-1, 3)
    # Texture coordinates in meters, projected along each face's main axis.
    axis = np.abs(unit).argmax(1)
    flat = np.array([[2, 1], [0, 2], [0, 1]])[axis]
    coords = np.take_along_axis(p[f], np.repeat(flat[:, None, :], 3, 1), 2)
    t, tex = np.unique(np.round(coords.reshape(-1, 2), 4), axis=0, return_inverse=True)
    tex = tex.reshape(-1, 3)
    if unwrapped:
        t, tex = own_t, f
    with open(folder / f"{name}.obj", "w", newline="\n") as o:
        o.write(f"o {name}\n")
        o.writelines("v %.4f %.4f %.4f\n" % tuple(q) for q in p)
        o.writelines("vt %.4f %.4f\n" % tuple(q) for q in t)
        o.writelines("vn %.3f %.3f %.3f\n" % tuple(q) for q in table)
        o.write("s 1\n")
        o.writelines("f %d/%d/%d %d/%d/%d %d/%d/%d\n" % (a[0], c[0], b[0], a[1], c[1], b[1], a[2], c[2], b[2]) for a, b, c in zip(f + 1, index + 1, tex + 1))
    return len(f)


STONE, WARM, DARK, RED, BLUE, GOLD, MARBLE = "stone", "warm", "dark", "red", "blue", "gold", "marble"
MATERIALS = {  # linear base color, metallic, roughness
    STONE: [.62, .56, .47, 0, .85], WARM: [.55, .38, .24, 0, .8], DARK: [.10, .09, .09, 0, .3], MARBLE: [.75, .73, .70, 0, .22],
    RED: [.55, .03, .03, 0, .9], BLUE: [.03, .10, .45, 0, .9], GOLD: [.90, .62, .25, 1, .3],
}


def layout():
    """Courtyard 5 x 7 bays of 4 m, open to the sky in the middle, with a vaulted gallery on two floors around it."""
    out = []
    put = lambda part, material, x, y, z, yaw=0: out.append([part, material, round(x, 3), round(y, 3), round(z, 3), yaw])
    B, nx, nz = 4.0, 5, 7
    X, Z = nx * B / 2, nz * B / 2
    for level in range(2):
        y = level * 6.2
        for i in range(-1, nx + 1):
            for j in range(-1, nz + 1):
                gallery = i in (-1, nx) or j in (-1, nz)
                cx, cz = (i - nx / 2 + .5) * B, (j - nz / 2 + .5) * B
                if gallery:
                    put("vault", STONE, cx, y, cz)
                if level == 0 or gallery:
                    put("floor", MARBLE if (i + j) % 2 else DARK, cx, y, cz)
        for i in range(nx + 1):
            for z in (-Z, Z):
                put("column", STONE, i * B - X, y, z)
        for j in range(1, nz):
            for x in (-X, X):
                put("column", STONE, x, y, j * B - Z)
        for i in range(nx):
            x = (i - nx / 2 + .5) * B
            for z, yaw in ((-Z, 0), (Z, 180)):
                put("arch", WARM, x, y, z, yaw)
                put("wall", STONE, x, y, z + np.sign(z) * (B + .05), yaw)
        for j in range(nz):
            z = (j - nz / 2 + .5) * B
            for x, yaw in ((-X, 90), (X, -90)):
                put("arch", WARM, x, y, z, yaw)
                put("wall", STONE, x + np.sign(x) * (B + .05), y, z, yaw)
        for sx in (-1, 1):
            for sz in (-1, 1):
                put("wall", STONE, sx * (X + B / 2), y, sz * (Z + B + .05), 0 if sz < 0 else 180)
                put("wall", STONE, sx * (X + B + .05), y, sz * (Z + B / 2), 90 if sx < 0 else -90)
        if level == 1:
            spans = [((i - nx / 2 + .5) * B, z, 0) for i in range(nx) for z in (-Z, Z)] + [(x, (j - nz / 2 + .5) * B, 90) for j in range(nz) for x in (-X, X)]
            for x, z, yaw in spans:
                put("rail", MARBLE, x, y + .08, z, yaw)
                for k in range(10):
                    o = (k - 4.5) * .32
                    put("baluster", MARBLE, x + (o if yaw == 0 else 0), y + .08, z + (o if yaw else 0))
    for j in range(nz):
        z = (j - nz / 2 + .5) * B
        put("drape", RED if j % 2 else BLUE, -X + .62, 11.4, z, 90)
        put("drape", BLUE if j % 2 else RED, X - .62, 11.4, z, -90)
    put("fountain", MARBLE, 0, 0, 0)
    for x in (-6, 6):
        for z, m in ((-9, GOLD), (-3, MARBLE), (3, GOLD), (9, MARBLE)):
            put("statue", m, x, 0, z, 90 if x < 0 else -90)
    put("stairs", DARK, 0, 0, Z + .3)
    return out


def main():
    folder = Path(sys.argv[1])
    folder.mkdir(parents=True, exist_ok=True)
    parts = dict(column=column(), arch=arch(), vault=vault(), baluster=baluster(), rail=rail(), statue=statue(), fountain=fountain(),
                 drape=drape(), floor=floor(), stairs=stairs(), wall=wall())
    counts = {name: save(folder, name, mesh) for name, mesh in parts.items()}
    items = layout()
    (folder / "layout.json").write_text(json.dumps({"materials": MATERIALS, "items": items}, default=float))
    print(counts)
    print(len(items), "objects,", sum(counts[i[0]] for i in items), "triangles")


if __name__ == "__main__":
    main()
