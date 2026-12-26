"""Builds the small 3D planes: `python3 tools/planes/build.py B789 out/` (needs `pip install bpy pillow`).

Every shape is drawn here from the maker's published measurements (airport planning documents). Nothing is copied from
another model, and there are no airline names or logos: the tail and engine colour ("livery") is set by the app.
Metres. x runs from the nose to the tail, y to the right wing, z up from the middle of the fuselage.
"""
import math, os, sys
import bpy
from PIL import Image, ImageDraw, ImageFilter

# Wing and tail stations: (distance out, leading edge x, chord, height, thickness as a share of the chord).
SPECS = {
    "B789": dict(
        length=62.81, half_w=2.885, half_h=2.97, nose_len=8.6, nose_z=-0.95, tail_from=42.5, tail_top=2.05, tail_low=1.45,
        wing=[(0, 19.6, 13.6, -1.75, .135), (2.9, 21.4, 11.6, -1.6, .13), (9.8, 26.1, 7.9, -.62, .108), (18, 31.8, 5.1, .75, .1), (26.6, 37.9, 2.5, 2.75, .095), (28.6, 39.9, 1.75, 3.3, .09), (29.7, 41.6, .95, 3.62, .09), (30.06, 42.5, .35, 3.74, .09)],
        stab=[(0, 52.4, 6.9, 1.25, .1), (1.2, 53.2, 6.2, 1.3, .1), (9.2, 59.3, 2.15, 2.0, .09), (9.9, 60.3, 1.1, 2.06, .09)],
        fin=[(2.0, 49.0, 11.2, .1), (3.1, 50.9, 9.0, .1), (11.4, 58.3, 3.25, .09), (12.3, 59.5, 2.1, .08)],
        engine=dict(y=9.85, x=21.5, z=-2.35, r=1.86, length=5.5, core=2.9, chevrons=20),
        doors=[7.2, 18.3, 38.4, 50.0], windows=(9.2, 49.0, .62), window=(.28, .47)),
    "A21N": dict(
        length=44.51, half_w=1.975, half_h=2.07, nose_len=6.0, nose_z=-.62, tail_from=30.6, tail_top=1.5, tail_low=1.0,
        wing=[(0, 15.0, 8.6, -1.35, .15), (1.98, 16.2, 7.1, -1.25, .145), (6.4, 18.75, 4.7, -.78, .12), (16.2, 23.9, 1.95, .35, .11), (16.9, 24.3, 1.75, .55, .1), (17.35, 24.75, 1.5, 1.0, .09), (17.7, 25.5, 1.05, 2.0, .09), (17.9, 26.2, .55, 2.85, .09)],
        stab=[(0, 36.6, 4.5, .75, .1), (.8, 37.0, 4.1, .8, .1), (5.9, 40.2, 1.6, 1.32, .09), (6.22, 40.7, 1.1, 1.36, .09)],
        fin=[(1.5, 33.9, 7.0, .11), (2.2, 34.9, 6.0, .11), (7.6, 39.1, 2.15, .1), (8.0, 39.6, 1.6, .09)],
        engine=dict(y=5.75, x=14.6, z=-2.0, r=1.24, length=3.5, core=1.6, chevrons=0), doors=[5.0, 15.9, 29.0, 34.6], windows=(6.4, 33.6, .48), window=(.23, .33)),
    "B38M": dict(
        length=39.52, half_w=1.88, half_h=2.0, nose_len=5.6, nose_z=-.72, tail_from=26.4, tail_top=1.45, tail_low=.95,
        wing=[(0, 13.0, 8.9, -1.35, .15), (1.9, 14.3, 7.4, -1.25, .145), (5.9, 16.75, 4.6, -.75, .12), (16.0, 21.9, 1.85, .45, .11), (16.7, 22.3, 1.65, .62, .1), (17.2, 22.75, 1.35, 1.05, .09), (17.65, 23.6, .85, 2.1, .09), (17.95, 24.3, .4, 2.95, .09)],
        stab=[(0, 32.0, 4.6, .85, .1), (.8, 32.5, 4.2, .9, .1), (6.8, 36.6, 1.55, 1.62, .09), (7.17, 37.0, 1.1, 1.66, .09)],
        fin=[(1.6, 27.2, 9.4, .06), (2.3, 30.6, 6.2, .1), (8.2, 35.2, 2.3, .1), (8.6, 35.7, 1.7, .09)],
        engine=dict(y=4.85, x=12.2, z=-1.72, r=1.09, length=3.5, core=1.5, chevrons=18), doors=[4.4, 31.2], windows=(5.8, 30.2, .45), window=(.25, .35)),
    "A359": dict(
        length=66.8, half_w=2.98, half_h=3.045, nose_len=8.2, nose_z=-.85, tail_from=44.6, tail_top=2.15, tail_low=1.5,
        wing=[(0, 20.2, 15.0, -1.8, .135), (3.0, 22.4, 12.6, -1.65, .13), (10.5, 27.5, 8.2, -.7, .108), (20, 34.0, 4.9, .8, .1), (28.6, 40.0, 2.5, 2.3, .095), (30.4, 41.6, 1.9, 2.9, .09), (31.6, 43.2, 1.35, 3.8, .09), (32.37, 44.9, .6, 5.1, .09)],
        stab=[(0, 55.4, 7.4, 1.3, .1), (1.2, 56.2, 6.7, 1.35, .1), (8.9, 61.5, 2.5, 2.0, .09), (9.4, 62.2, 1.7, 2.05, .09)],
        fin=[(2.0, 52.4, 10.8, .1), (3.1, 54.0, 9.2, .1), (11.6, 61.0, 3.4, .09), (12.2, 61.8, 2.6, .08)],
        engine=dict(y=10.5, x=22.6, z=-2.55, r=1.95, length=5.6, core=3.0, chevrons=0), doors=[7.4, 19.4, 40.4, 52.6], windows=(9.6, 51.6, .62), window=(.25, .37)),
    "B77W": dict(
        length=73.86, half_w=3.1, half_h=3.1, nose_len=8.8, nose_z=-1.0, tail_from=51.0, tail_top=2.3, tail_low=1.6,
        wing=[(0, 24.6, 16.0, -1.9, .135), (3.1, 26.8, 13.6, -1.75, .13), (10.0, 31.4, 8.8, -.95, .108), (20, 38.0, 5.2, .35, .1), (29.4, 44.3, 2.4, 1.75, .095), (31.4, 46.5, 1.3, 2.1, .09), (32.4, 48.6, .4, 2.3, .09)],
        stab=[(0, 61.2, 8.2, 1.2, .1), (1.3, 62.0, 7.4, 1.25, .1), (10.2, 68.2, 2.6, 2.2, .09), (10.77, 68.9, 1.9, 2.25, .09)],
        fin=[(2.2, 59.0, 11.2, .1), (3.1, 60.6, 9.8, .1), (12.4, 68.4, 3.5, .09), (13.0, 69.0, 2.9, .08)],
        engine=dict(y=9.85, x=26.0, z=-2.75, r=1.98, length=5.5, core=2.8, chevrons=0), doors=[7.2, 18.6, 30.6, 46.6, 59.2], windows=(9.4, 58.4, .55), window=(.26, .39)),
    "E75L": dict(
        length=31.68, half_w=1.505, half_h=1.675, nose_len=5.0, nose_z=-.5, tail_from=21.0, tail_top=1.2, tail_low=.85,
        wing=[(0, 11.2, 6.2, -1.1, .14), (1.5, 12.0, 5.2, -1.05, .135), (4.7, 13.9, 3.4, -.75, .12), (12.6, 18.4, 1.45, .1, .11), (13.2, 18.8, 1.3, .22, .1), (13.8, 19.4, 1.0, .75, .09), (14.33, 20.3, .5, 1.75, .09)],
        stab=[(0, 26.0, 3.5, .7, .1), (.6, 26.3, 3.2, .74, .1), (4.7, 28.9, 1.3, 1.12, .09), (5.0, 29.3, .9, 1.15, .09)],
        fin=[(1.3, 23.6, 6.2, .1), (1.9, 24.7, 5.1, .1), (6.0, 28.2, 2.1, .1), (6.4, 28.7, 1.6, .09)],
        engine=dict(y=4.1, x=10.6, z=-1.5, r=.79, length=2.6, core=1.2, chevrons=0), doors=[4.4, 23.4], windows=(5.6, 22.6, .4), window=(.25, .38)),
}

# The same wings and tail on an older or longer sister.
def shift(st, at, by): return [tuple(v + by if i == at else v for i, v in enumerate(q)) for q in st]
SPECS["A321"] = {**SPECS["A21N"], "engine": dict(y=5.75, x=15.0, z=-1.85, r=1.03, length=3.6, core=1.4, chevrons=0)}
_m = SPECS["B38M"]
SPECS["B739"] = {**_m, "length": 42.1, "tail_from": 28.98, "wing": shift([w for w in _m["wing"] if w[0] < 17] + [(17.1, 22.6, 1.4, 1.0, .09), (17.3, 23.2, 1.0, 2.1, .09), (17.5, 23.9, .5, 3.1, .09)], 1, 1.4),
                 "stab": shift(_m["stab"], 1, 2.58), "fin": shift(_m["fin"], 1, 2.58), "doors": [4.4, 33.8], "windows": (5.8, 32.8, .45), "engine": dict(y=4.85, x=14.0, z=-1.62, r=.96, length=3.3, core=1.3, chevrons=0)}

def outline(s, x):
    """Top, bottom and half width of the fuselage at x."""
    L, H, W = s["length"], s["half_h"], s["half_w"]
    top, low, w = H, -H, W
    if x < s["nose_len"]:
        a = max(0.0, x / s["nose_len"])
        # The windscreen side is a longer curve than the chin.
        top = s["nose_z"] + (H - s["nose_z"]) * (1 - (1 - a) ** 2.15) ** .62
        b = min(1, x / (s["nose_len"] * .8)); low = s["nose_z"] - (H + s["nose_z"]) * (1 - (1 - b) ** 2.2) ** .55
        c = min(1, x / (s["nose_len"] * .86)); w = W * (1 - (1 - c) ** 2.2) ** .56
    if x > s["tail_from"]:
        a = min(1.0, (x - s["tail_from"]) / (L - s["tail_from"]))
        top = H - (H - s["tail_top"]) * a ** 2.2
        low = -H + (s["tail_low"] + H) * (1 - (1 - a) ** 1.45) ** 1.32
        w = W * (1 - a ** 1.75) + .3 * a ** 1.75
    return top, low, w

def mesh(name, verts, faces, uvs=None, mats=(), face_mat=None, sharp=None):
    m = bpy.data.meshes.new(name); m.from_pydata(verts, [], faces); m.update()
    for mt in mats: m.materials.append(mt)
    if uvs:
        layer = m.uv_layers.new(name="UVMap")
        for p in m.polygons:
            for k, li in enumerate(p.loop_indices): layer.data[li].uv = uvs[p.index][k]
    for p in m.polygons:
        p.use_smooth = True
        if face_mat: p.material_index = face_mat(p.index)
    o = bpy.data.objects.new(name, m); bpy.context.collection.objects.link(o)
    if sharp: m.set_sharp_from_angle(angle=math.radians(sharp))
    return o

def fuselage(s, mats):
    L, n = s["length"], 40
    xs = [s["nose_len"] * (i / 22) ** 2.1 for i in range(23)]
    xs += [s["nose_len"] + (s["tail_from"] - s["nose_len"]) * i / 10 for i in range(1, 11)]
    xs += [s["tail_from"] + (L - s["tail_from"]) * i / 18 for i in range(1, 19)]
    v, f, u = [], [], []
    for x in xs:
        t, l, w = outline(s, x); zc, h = (t + l) / 2, max((t - l) / 2, .002); w = max(w, .002)
        for k in range(n):
            a = 2 * math.pi * k / n   # 0 at the top, round by the right side
            v.append((x, w * math.sin(a), zc + h * math.cos(a)))
    for i in range(len(xs) - 1):
        for k in range(n):
            j = (k + 1) % n
            f.append((i * n + k, i * n + j, (i + 1) * n + j, (i + 1) * n + k))
            a, b = k / n, (k + 1) / n
            u.append([(xs[i] / L, a), (xs[i] / L, b), (xs[i + 1] / L, b), (xs[i + 1] / L, a)])
    e = len(xs) - 1; f.append(tuple(e * n + k for k in range(n))); u.append([(1, .5)] * n)
    return mesh("fuselage", v, f, u, mats)

def airfoil(n=13):
    """Upper then lower surface of a flat-topped modern wing section, from the trailing edge round and back."""
    pts = []
    xs = [(1 - math.cos(math.pi * i / (n - 1))) / 2 for i in range(n)]
    t = lambda x: 5 * (.2969 * math.sqrt(x) - .126 * x - .3516 * x * x + .2843 * x ** 3 - .1036 * x ** 4)
    camber = lambda x: .018 * math.sin(math.pi * x) + .012 * max(0, x - .55)
    for x in reversed(xs): pts.append((x, camber(x) + t(x) * .92))
    for x in xs[1:-1]: pts.append((x, camber(x) - t(x) * 1.08))
    return pts

def surface(name, stations, mats, side=1, upright=False, twist=0.0):
    """A wing, tailplane or fin through its stations."""
    foil, v, f, u = airfoil(), [], [], []
    n = len(foil); far = stations[-1][0]; x0 = min(s[1] for s in stations); x1 = max(s[1] + s[2] for s in stations)
    # More stations along the curve, so a flexed wing bends smoothly.
    rows = []
    for a, b in zip(stations, stations[1:]):
        k = 4 if b[0] - a[0] > 5 else 2 if b[0] - a[0] > 1.5 else 1
        rows += [tuple(p + (q - p) * i / k for p, q in zip(a, b)) for i in range(k)]
    rows.append(stations[-1])
    for q, r in enumerate(rows):
        ny, nz = 0.0, 1.0
        if upright: z, x, c, th = r; y = 0.0
        else:
            y, x, c, z, th = r; p0, p1 = rows[max(0, q - 1)], rows[min(len(rows) - 1, q + 1)]
            dy, dz = p1[0] - p0[0], p1[3] - p0[3]; ln = math.hypot(dy, dz) or 1; ny, nz = -dz / ln, dy / ln
        drop = twist * (1 - y / far) if not upright else 0
        for px, pz in foil:
            off = pz * c * th / .1 * .1
            v.append((x + px * c, off, z) if upright else (x + px * c, side * (y + off * ny), z + off * nz - (px - .3) * c * drop))
    for i in range(len(rows) - 1):
        for k in range(n):
            j = (k + 1) % n; q = (i * n + k, i * n + j, (i + 1) * n + j, (i + 1) * n + k)
            top = k < 12
            q = q if (side > 0) != upright else q[::-1]
            f.append(q)
            uv = []
            for w in q:
                out = (v[w][2] if upright else abs(v[w][1])) / far; along = (v[w][0] - x0) / (x1 - x0)
                uv.append((along, out * .5 + (0 if (top or upright) else .5)))
            u.append(uv)
    e = (len(rows) - 1) * n; f.append(tuple(e + k for k in range(n))); u.append([(0, 1)] * n)
    return mesh(name, v, f, u, mats, sharp=50)

def ring(name, cx, cy, cz, prof, mats, seg=36, mat_of=None, chev=0, depth=0.0):
    v, f = [], []
    for i, (x, r) in enumerate(prof):
        for k in range(seg):
            a = 2 * math.pi * k / seg
            dx = depth * (abs((k * chev / seg) % 1 - .5) * 2 - .5) if chev and i in (len(prof) // 2,) else 0
            v.append((cx + x + dx, cy + r * math.sin(a), cz + r * math.cos(a)))
    for i in range(len(prof) - 1):
        for k in range(seg):
            j = (k + 1) % seg; f.append((i * seg + k, i * seg + j, (i + 1) * seg + j, (i + 1) * seg + k))
    return mesh(name, v, f, None, mats, (lambda i: mat_of(i // seg)) if mat_of else None, sharp=40)

def engine(s, side, M):
    e = s["engine"]; r, L, y = e["r"], e["length"], e["y"] * side
    # Inside of the intake, round the metal lip, along the cowl to the back edge.
    cowl = [(1.25, r * .775), (.55, r * .79), (.16, r * .83), (0, r * .885), (.06, r * .945), (.3, r * .985), (1.0, r * 1.0), (2.3, r * 1.0), (3.9, r * .93), (L, r * .765), (L - .02, r * .745), (3.6, r * .74)]
    ring("cowl", e["x"], y, e["z"], cowl, [M["livery"], M["metal"], M["dark"]], 48, lambda i: 2 if i < 1 else 1 if i < 5 else 0 if i < 9 else 2)
    ring("core", e["x"], y, e["z"], [(3.4, r * .6), (L, r * .5), (L + e["core"] * .45, r * .36), (L + e["core"] * .43, r * .33), (L + e["core"] * .4, r * .2), (L + e["core"], .02)], [M["hot"]], 32)
    # Fan: twisted blades in front of a dark disc, and the spinner with its white swirl left out.
    ring("disc", e["x"], y, e["z"], [(1.3, r * .8), (1.32, .01)], [M["dark"]], 24)
    v, f, n = [], [], 18
    for b in range(n):
        for q, rr in ((-.5, .3), (.5, .3), (.62, .77), (-.62, .77)):
            a = 2 * math.pi * (b + q * .95) / n
            v.append((e["x"] + 1.12 + q * (.34 if rr > .5 else .12), y + r * rr * math.sin(a), e["z"] + r * rr * math.cos(a)))
        f.append((b * 4, b * 4 + 1, b * 4 + 2, b * 4 + 3))
    mesh("fan", v, f, None, [M["fan"]])
    ring("spinner", e["x"], y, e["z"], [(.42, .01), (.5, r * .1), (.75, r * .22), (1.12, r * .31)], [M["dark"]], 20)
    # The pylon, a thin blade from the cowl up into the wing.
    w = .1 * r; x0, z0 = e["x"], e["z"]; prof = [(1.2, r * .93), (3.0, r * 1.07), (4.9, r * 1.04), (7.4, r * .84), (L + 1.2, r * .3), (3.4, r * .7)]
    v = [(x0 + x, y + d * w, z0 + z) for d in (-1, 1) for x, z in prof]; n = len(prof)
    f = [tuple(range(n))[::-1], tuple(range(n, 2 * n))] + [(k, (k + 1) % n, n + (k + 1) % n, n + k) for k in range(n)]
    mesh("pylon", v, f, None, [M["grey"]], sharp=30)

def fairing(s, M):
    """The belly bulge where the wing meets the fuselage, and the canoe-shaped covers under the flaps."""
    x0, x1 = s["wing"][0][1] - 2.4, s["wing"][0][1] + s["wing"][0][2] + 4.2
    v, f, n, m = [], [], 24, 20
    for i in range(m + 1):
        t = i / m; k = max(.02, math.sin(math.pi * t) ** .55); x = x0 + (x1 - x0) * t
        for j in range(n):
            a = 2 * math.pi * j / n
            v.append((x, s["half_w"] * 1.07 * k * math.sin(a), -s["half_h"] * .52 + s["half_h"] * .66 * k * math.cos(a)))
    for i in range(m):
        for j in range(n): f.append((i * n + j, i * n + (j + 1) % n, (i + 1) * n + (j + 1) % n, (i + 1) * n + j))
    mesh("belly", v, f, None, [M["belly"]])
    W = s["wing"]
    for side in (1, -1):
        for y in (q * W[-1][0] for q in (.21, .45, .61, .75)):
            for a, b in zip(W, W[1:]):
                if a[0] <= y <= b[0]:
                    t = (y - a[0]) / (b[0] - a[0]); le, c, z = (a[i] + (b[i] - a[i]) * t for i in (1, 2, 3))
            ln = W[0][2] * .1 + c * .4
            ring("canoe", le + c * .56, y * side, z - c * .035 - .14, [(0, .01), (ln * .12, .055 * ln), (ln * .35, .095 * ln), (ln * .7, .07 * ln), (ln, .01)], [M["grey"]], 12)

# --- Paint ------------------------------------------------------------------------------------------------------

def paint_fuselage(s, path, W=2048, H=1024):
    """Drawn at twice the size and brought down. Across is nose to tail, down is once round from the top."""
    k = 2; im = Image.new("RGB", (W * k, H * k), (241, 243, 245)); d = ImageDraw.Draw(im); L = s["length"]
    X = lambda x: x / L * W * k
    def V(x, z, side):
        """Row of a point at height z on one side at x."""
        t, l, _ = outline(s, x); c = max(-1, min(1, (z - (t + l) / 2) / max(.001, (t - l) / 2))); a = math.acos(c) / (2 * math.pi)
        return (a if side > 0 else 1 - a) * H * k
    def box(x, z, w, h, **kw):
        for sd in (1, -1):
            y0, y1 = sorted((V(x, z + h / 2, sd), V(x, z - h / 2, sd))); d.rounded_rectangle((X(x - w / 2), y0, X(x + w / 2), y1), radius=w * .42 / L * W * k, **kw)
    # Light grey underneath, with a soft edge.
    for sd in (1, -1):
        pts = [(X(x), V(x, -.59 * s["half_h"] if x < s["tail_from"] else -.59 * s["half_h"] + (x - s["tail_from"]) * .16, sd)) for x in [i * L / 60 for i in range(61)]]
        d.polygon(pts + [(W * k, H * k / 2), (0, H * k / 2)], fill=(206, 211, 216))
    im = im.filter(ImageFilter.GaussianBlur(5)); d = ImageDraw.Draw(im)
    seam = (214, 218, 222)
    for x in (L * q for q in (.086, .2, .325, .45, .57, .69, .82, .91)): d.line((X(x), 0, X(x), H * k), fill=seam, width=3)
    for z in (.64 * s["half_h"], -.19 * s["half_h"]):
        for sd in (1, -1): d.line([(X(x), V(x, z, sd)) for x in [6 + i for i in range(int(L) - 18)]], fill=seam, width=2)
    a, b, z = s["windows"]; w, h = s["window"]; x = a
    while x < b:
        if all(abs(x - q) > .95 for q in s["doors"]):
            box(x, z, w + .13, h + .13, fill=(196, 201, 207)); box(x, z, w, h, fill=(24, 30, 40))
        x += .61
    for q in s["doors"]:
        k3 = s["half_h"] / 2.97; box(q, .32 * k3, 1.12 if k3 > .9 else .86, 1.98 * (k3 ** .25), outline=(120, 128, 138), width=4); box(q, .72 * k3, .22, .32, fill=(30, 36, 46))
    for x in (L * .232, L * .723):   # cargo doors, right side only
        y0, y1 = V(x, -.32 * s["half_h"], 1), V(x, -.77 * s["half_h"], 1); d.rounded_rectangle((X(x - 1.35), y0, X(x + 1.35), y1), radius=16, outline=(150, 157, 165), width=4)
    # Four windscreen panes, wrapped round the nose.
    glass = (14, 18, 26)
    for sd in (1, -1):
        for pane in ([(1.98, 1.02, 0), (2.75, 1.72, 0), (3.0, 1.62, .9), (2.3, .82, .95)], [(2.42, .8, 1), (3.12, 1.6, 1), (4.35, 1.62, 1), (4.05, .74, 1)]):
            pts = []
            for x, zz, out in pane:
                x *= s["nose_len"] / 8.6; zz *= s["half_h"] / 2.97
                y = V(x, zz, sd)
                if out == 0: y = (0 if sd > 0 else H * k) + (sd * 9)
                pts.append((X(x), y))
            d.polygon(pts, fill=glass)
            d.line(pts + pts[:1], fill=(120, 126, 134), width=4)
    im.resize((W, H), Image.LANCZOS).save(path)

def paint_wing(s, stations, path, size=1024, slats=True):
    """Leading edge metal, slat, flap, aileron and spoiler lines. Top half: upper side; bottom half: underside."""
    k = 2; im = Image.new("RGB", (size * k, size * k), (198, 203, 209)); d = ImageDraw.Draw(im)
    x0 = min(q[1] for q in stations); x1 = max(q[1] + q[2] for q in stations); far = stations[-1][0]
    def P(y, share, half):
        for a, b in zip(stations, stations[1:]):
            if a[0] <= y <= b[0]: t = (y - a[0]) / (b[0] - a[0]); le, c = a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t; break
        return ((le + c * share - x0) / (x1 - x0) * size * k, size * k - (y / far * .5 + half * .5) * size * k)
    ys = [far * i / 60 for i in range(61)]
    for half in (0, 1):
        body = (190, 196, 203) if half == 0 else (178, 184, 191)
        d.polygon([P(y, 0, half) for y in ys] + [P(y, 1, half) for y in ys[::-1]], fill=body)
        if not slats:
            d.line([P(y, .7, half) for y in ys], fill=(150, 156, 163), width=4); continue
        d.polygon([P(y, -.03, half) for y in ys[6:]] + [P(y, .075, half) for y in ys[:5:-1]], fill=(226, 230, 234))
        line = lambda pts, c=(128, 135, 143), w=4: d.line(pts, fill=c, width=w)
        line([P(y, .13, half) for y in ys[6:56]]); line([P(y, .74, half) for y in ys[6:54]])
        for y in (.1, .22, .36, .5, .62, .74, .86): line([P(far * y, 0, half), P(far * y, .13, half)])
        for y in (.33, .41, .66, .88): line([P(far * y, .74, half), P(far * y, 1, half)])
        if half == 0:
            line([P(y, .6, 0) for y in ys[8:40]])
            for y in (.14, .22, .3, .42, .5, .58, .66): line([P(far * y, .6, 0), P(far * y, .74, 0)])
            d.polygon([P(y, .745, 0) for y in ys[6:40]] + [P(y, 1, 0) for y in ys[39:5:-1]], fill=(204, 209, 214))
        for y in range(3, int(far), 2): line([P(min(y, far), .16, half), P(min(y, far), .58, half)], (181, 187, 194) if half == 0 else (168, 174, 181), 2)
    im.resize((size, size), Image.LANCZOS).save(path)

def shadow_picture(o, length, path, n=256, r=44.0):
    """The plane from above as a soft black shape on nothing, 88 m across, nose to the left."""
    im = Image.new("L", (n * 2, n * 2), 0); d = ImageDraw.Draw(im); k = n / r
    vs = [(n + (v.co.x - length / 2) * k, n - v.co.y * k) for v in o.data.vertices]
    for p in o.data.polygons: d.polygon([vs[i] for i in p.vertices], fill=255)
    a = im.resize((n, n), Image.LANCZOS).filter(ImageFilter.GaussianBlur(2.4)); out = Image.new("RGBA", (n, n), (0, 3, 8, 0)); out.putalpha(a); out.save(path)

def material(name, colour=(1, 1, 1), rough=.4, metal=0.0, image=None, coat=0.0):
    m = bpy.data.materials.new(name); m.use_nodes = True; b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (*colour, 1); b.inputs["Roughness"].default_value = rough; b.inputs["Metallic"].default_value = metal
    if coat: b.inputs["Coat Weight"].default_value = coat; b.inputs["Coat Roughness"].default_value = .06
    if image:
        t = m.node_tree.nodes.new("ShaderNodeTexImage"); t.image = bpy.data.images.load(os.path.abspath(image)); m.node_tree.links.new(t.outputs["Color"], b.inputs["Base Color"])
    m.use_backface_culling = False
    return m

def build(code, out):
    s = SPECS[code]; os.makedirs(out, exist_ok=True)
    bpy.ops.wm.read_factory_settings(use_empty=True)
    a, b, c = (os.path.join(out, f"{code}-{n}.png") for n in ("body", "wing", "stab"))
    paint_fuselage(s, a); paint_wing(s, s["wing"], b); paint_wing(s, s["stab"], c, 256, False)
    M = dict(body=material("paint", rough=.28, image=a, coat=.6), wing=material("wing", rough=.42, metal=.15, image=b), stab=material("stab", rough=.38, image=c),
             livery=material("livery", (.012, .06, .32), .25, coat=.6), metal=material("metal", (.86, .87, .89), .16, 1), dark=material("dark", (.012, .013, .016), .55),
             fan=material("fan", (.09, .095, .105), .3, .8), hot=material("hot", (.23, .21, .19), .34, .9), grey=material("grey", (.52, .55, .59), .4), belly=material("belly", (.61, .64, .67), .34, coat=.4))
    fuselage(s, [M["body"]]); fairing(s, M)
    for side, n in ((1, "right"), (-1, "left")):
        surface(f"wing-{n}", s["wing"], [M["wing"]], side, twist=.035); surface(f"stab-{n}", s["stab"], [M["stab"]], side); engine(s, side, M)
    surface("fin", s["fin"], [M["livery"]], upright=True)
    # Same middle and the way glTF expects it: the app turns the plane about its centre.
    root = bpy.data.objects.new(code, None); bpy.context.collection.objects.link(root)
    for o in list(bpy.context.collection.objects):
        if o is not root and o.parent is None: o.parent = root
    root.location = (-s["length"] / 2, 0, 0)
    # One mesh per paint, so the graphics chip gets a handful of draws and not dozens.
    ms = [o for o in bpy.context.collection.objects if o.type == "MESH"]
    bpy.context.view_layer.update()
    with bpy.context.temp_override(active_object=ms[0], object=ms[0], selected_objects=ms, selected_editable_objects=ms): bpy.ops.object.join()
    o = ms[0]; o.name = code
    bpy.context.view_layer.objects.active = o
    return o

if __name__ == "__main__":
    code, out = sys.argv[-2], sys.argv[-1]
    o = build(code, out); tris = sum(len(p.vertices) - 2 for p in o.data.polygons)
    glb = os.path.join(out, f"{code}.glb")
    bpy.ops.export_scene.gltf(filepath=glb, export_format="GLB", export_image_format="WEBP", export_image_quality=84, export_yup=True, export_apply=True, export_tangents=False)
    bpy.ops.wm.usd_export(filepath=os.path.join(out, f"{code}.usdz"), convert_orientation=True, export_global_up_selection="Y", export_global_forward_selection="NEGATIVE_Z", export_materials=True, generate_preview_surface=True, export_textures_mode="NEW")
    shadow_picture(o, SPECS[code]["length"], os.path.join(out, f"{code}-shadow.png"))
    print(code, tris, "triangles", os.path.getsize(glb), "bytes glb", os.path.getsize(os.path.join(out, f"{code}.usdz")), "bytes usdz")
