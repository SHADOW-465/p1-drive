#!/usr/bin/env python3
"""
tools/bake_nordland.py - Single-command resumable pipeline + baker for Map 3 (Nordland, Norway).

Usage:
    python tools/bake_nordland.py                 # full resumable pipeline: measure -> fetch -> elev -> bake -> validate
    python tools/bake_nordland.py --with-landuse  # also fetch separate landuse/forest relation tiles
    python tools/bake_nordland.py --bake-only     # bake only from existing cache & elev_grid.bin

Inputs (created automatically if missing unless --bake-only):
    data/world/nordland_raw/window.json           selected >= 2000 km box (tools/measure_nordland.py)
    data/world/nordland_raw/elev_grid.bin         SRTM N x N float32 LE grid (tools/build_nordland_elev.py)
    data/world/osm_cache_nordland/tile_*.json     OSM roads / buildings / coast / places (tools/fetch_nordland.py)
    data/world/osm_cache_nordland/landuse_*.json  optional extra landuse / forest tiles (tools/fetch_nordland_landuse.py)

Outputs (data/world/nordland/, load in-game with --map=nordland):
    terrain.bin    N*N float32 LE, index = iz*N + ix, world = origin + lattice*i
    weights.bin    6 planes of N*N uint8: CITY, FOREST, DESERT, MOUNTAIN, HILLS, COAST
    network.json   road graph (nodes, edges with dense pts, spawn)
    buildings.json "tx,tz" (1024 m tiles) -> [[height_m, style, [x0, z0, ...]], ...]
    meta.json      n / lattice / origin / regions / sea polygons / labels / default_spawn / attribution

Attribution: Road data (c) OpenStreetMap contributors, ODbL; elevation SRTM 30m
"""

import glob
import heapq
import json
import math
import os
import subprocess
import sys
from collections import deque
from pathlib import Path

import numpy as np

try:
    from scipy.ndimage import distance_transform_edt as _scipy_edt
    from scipy.ndimage import gaussian_filter as _scipy_gauss
except Exception:
    _scipy_edt = None
    _scipy_gauss = None

try:
    from scipy.spatial import cKDTree as _cKDTree
except Exception:
    _cKDTree = None

ROOT = Path(__file__).resolve().parent.parent
TOOLS = ROOT / "tools"
RAW_DIR = ROOT / "data" / "world" / "nordland_raw"
WINDOW_PATH = RAW_DIR / "window.json"
ELEV_BIN = RAW_DIR / "elev_grid.bin"
CACHE = ROOT / "data" / "world" / "osm_cache_nordland"
OUT = ROOT / "data" / "world" / "nordland"

# Dynamic grid parameters loaded from window.json
N = 1025
LAT = 64.0
X0 = -32768.0
HALF = 32768.0
TILE = 1024.0
CLAT, CLON = 67.35, 15.00
KX = 111320.0 * math.cos(math.radians(CLAT))
KZ = 110574.0
ATTRIBUTION = "Road data (c) OpenStreetMap contributors, ODbL; elevation SRTM 30m"

HIGHWAYS = {
    "motorway", "trunk", "primary", "secondary", "tertiary", "unclassified", "living_street", "residential",
    "motorway_link", "trunk_link", "primary_link", "secondary_link", "tertiary_link",
}
WIDTH = {"motorway": 22.0, "trunk": 16.0, "primary": 12.0, "secondary": 10.0, "tertiary": 8.0}
DEFAULT_WIDTH = 6.0
ROAD_STEP = 10.0
ROAD_LIFT = 0.5
MOUNTAIN_ROAD_M = 250.0

GRADE_PREF = {"country": 0.098, "city": 0.098, "highway": 0.098, "ramp": 0.098}
GRADE_DEFAULT = 0.116
GRADE_HARD = 0.12
PROFILE_SIGMA_M = 40.0
RESIDUAL_SIGMA_M = 150.0
CONFORM_RADIAL_M = 80.0
CONFORM_ITERS = 16
KINK_DEG = 35.0
KINK_TRAVEL_M = 10.0
LINK_MAX_GAP_M = 1500.0
LINK_MAX_GRADE = 0.12

CITY_LANDUSE = {"residential", "commercial", "retail", "industrial"}
PLACES = {"city", "town", "village", "suburb"}
PLACE_RADIUS_M = 400.0
COAST_RANGE_M = 600.0
BLUR_SIGMA = 2.0

BUILDING_HEIGHT = {
    "house": 6.0, "detached": 6.0, "semidetached_house": 6.0, "residential": 7.0, "terrace": 7.0, "cabin": 4.5,
    "hut": 3.5, "shed": 3.0, "garage": 3.0, "garages": 3.0, "carport": 3.0, "barn": 7.0, "farm_auxiliary": 5.0,
    "boathouse": 4.5, "apartments": 10.0, "commercial": 8.0, "retail": 6.0, "industrial": 8.0, "warehouse": 7.0,
    "church": 10.0, "chapel": 6.0, "hotel": 9.0, "school": 8.0, "public": 8.0, "service": 4.0,
}
BUILDING_DEFAULT_HEIGHT = 6.0
BUILDING_STYLE = 1
BUILDING_MIN_AREA = 8.0


def configure_window(win: dict) -> None:
    global N, LAT, X0, HALF, CLAT, CLON, KX
    N = int(win["n"])
    LAT = float(win["lattice"])
    X0 = float(win["origin"])
    HALF = abs(X0)
    CLAT, CLON = float(win["centre"][0]), float(win["centre"][1])
    KX = 111320.0 * math.cos(math.radians(CLAT))


def proj(lat: float, lon: float):
    return (lon - CLON) * KX, -(lat - CLAT) * KZ


def inside(x: float, z: float) -> bool:
    return abs(x) <= HALF and abs(z) <= HALF


def dump(path: Path, obj) -> None:
    tmp = path.with_suffix(path.suffix + ".tmp")
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:
        json.dump(obj, f, separators=(",", ":"))
    os.replace(tmp, path)


# ---------------------------------------------------------------------------------------------- terrain
def load_terrain() -> np.ndarray:
    t = np.fromfile(ELEV_BIN, dtype="<f4")
    if t.size != N * N:
        raise SystemExit(f"elev_grid.bin has {t.size} values, expected {N * N}")
    t = t.reshape(N, N)
    if not np.isfinite(t).all():
        raise SystemExit("elev grid has non-finite values")
    return np.maximum(t, 0.0).astype(np.float32)


def _cr(t):
    t2 = t * t
    t3 = t2 * t
    return (
        0.5 * (-t3 + 2.0 * t2 - t),
        0.5 * (3.0 * t3 - 5.0 * t2 + 2.0),
        0.5 * (-3.0 * t3 + 4.0 * t2 + t),
        0.5 * (t3 - t2),
    )


def height(T: np.ndarray, wx, wz) -> np.ndarray:
    wx = np.atleast_1d(np.asarray(wx, dtype=np.float64))
    wz = np.atleast_1d(np.asarray(wz, dtype=np.float64))
    fx = np.clip((wx - X0) / LAT, 0.0, N - 1.001)
    fz = np.clip((wz - X0) / LAT, 0.0, N - 1.001)
    ix = fx.astype(np.int64)
    iz = fz.astype(np.int64)
    wxs = _cr(fx - ix)
    wzs = _cr(fz - iz)
    h = np.zeros_like(fx)
    for j in range(4):
        row = np.clip(iz + j - 1, 0, N - 1)
        acc = np.zeros_like(fx)
        for i in range(4):
            acc += wxs[i] * T[row, np.clip(ix + i - 1, 0, N - 1)]
        h += wzs[j] * acc
    return h


def height_bilinear(T: np.ndarray, wx, wz) -> np.ndarray:
    wx = np.atleast_1d(np.asarray(wx, dtype=np.float64))
    wz = np.atleast_1d(np.asarray(wz, dtype=np.float64))
    fx = np.clip((wx - X0) / LAT, 0.0, N - 1.0)
    fz = np.clip((wz - X0) / LAT, 0.0, N - 1.0)
    ix = np.minimum(np.floor(fx).astype(np.int64), N - 2)
    iz = np.minimum(np.floor(fz).astype(np.int64), N - 2)
    tx = fx - ix
    tz = fz - iz
    return (
        (T[iz, ix] * (1.0 - tx) + T[iz, ix + 1] * tx) * (1.0 - tz)
        + (T[iz + 1, ix] * (1.0 - tx) + T[iz + 1, ix + 1] * tx) * tz
    )


def worst_gap(T: np.ndarray, wx, wz, target: np.ndarray) -> np.ndarray:
    a = target - height(T, wx, wz)
    b = target - height_bilinear(T, wx, wz)
    lo = np.minimum(a, b)
    return np.where(lo < 0.0, lo, 0.5 * (a + b))


# ---------------------------------------------------------------------------------------------- OSM loading
class Osm:
    def __init__(self):
        self.nodes = {}
        self.node_tags = {}
        self.ways = {}
        self.rels = {}
        self.files = []

    def load(self):
        files = sorted(glob.glob(str(CACHE / "tile_*.json"))) + sorted(glob.glob(str(CACHE / "landuse_*.json")))
        if not files:
            raise SystemExit(f"No tile_*.json found in {CACHE}")
        for fn in files:
            with open(fn, "r", encoding="utf-8") as f:
                d = json.load(f)
            self.files.append((os.path.basename(fn), len(d.get("elements", []))))
            for el in d.get("elements", []):
                t = el.get("type")
                if t == "node":
                    self.nodes[el["id"]] = proj(el["lat"], el["lon"])
                    if el.get("tags"):
                        self.node_tags[el["id"]] = el["tags"]
                elif t == "way":
                    tags = el.get("tags", {})
                    old = self.ways.get(el["id"])
                    if old is None or (not old[1] and tags):
                        self.ways[el["id"]] = (el.get("nodes", []), tags)
                elif t == "relation":
                    self.rels[el["id"]] = (el.get("members", []), el.get("tags", {}))


# ---------------------------------------------------------------------------------------------- roads
def subdivide(pts):
    out = [pts[0]]
    for (x1, z1) in pts[1:]:
        x0, z0 = out[-1]
        d = math.hypot(x1 - x0, z1 - z0)
        if d < 0.05:
            continue
        k = max(1, int(math.ceil(d / ROAD_STEP)))
        for s in range(1, k + 1):
            f = s / k
            out.append((x0 + (x1 - x0) * f, z0 + (z1 - z0) * f))
    return out


def resample_xz(xz: np.ndarray, step: float = ROAD_STEP) -> np.ndarray:
    xz = np.asarray(xz, dtype=np.float64)
    if len(xz) < 2:
        return xz.copy()
    seg = np.hypot(np.diff(xz[:, 0]), np.diff(xz[:, 1]))
    keep = np.concatenate([[True], seg >= 0.05])
    keep[-1] = True
    xz = xz[keep]
    if len(xz) < 2:
        return xz.copy()
    seg = np.hypot(np.diff(xz[:, 0]), np.diff(xz[:, 1]))
    s = np.concatenate([[0.0], np.cumsum(seg)])
    total = float(s[-1])
    if total < 0.05:
        return xz[[0, -1]].copy()
    count = max(1, int(round(total / step)))
    u = np.linspace(0.0, total, count + 1)
    out = np.column_stack([np.interp(u, s, xz[:, 0]), np.interp(u, s, xz[:, 1])])
    out[0] = xz[0]
    out[-1] = xz[-1]
    return out


def road_type(hw: str, mean_elev: float) -> str:
    if hw in ("motorway", "trunk"):
        return "highway"
    if hw.endswith("_link"):
        return "ramp"
    if mean_elev > MOUNTAIN_ROAD_M:
        return "mountain"
    if hw in ("primary", "secondary", "tertiary"):
        return "country"
    if hw in ("residential", "living_street"):
        return "city"
    return "rural"


def build_roads(osm: Osm, T: np.ndarray):
    runs = []
    for wid in sorted(osm.ways):
        nodes, tags = osm.ways[wid]
        if tags.get("highway") not in HIGHWAYS:
            continue
        cur = []
        for nid in nodes:
            p = osm.nodes.get(nid)
            if p is not None and inside(p[0], p[1]):
                if not cur or cur[-1] != nid:
                    cur.append(nid)
            else:
                if len(cur) >= 2:
                    runs.append((wid, tags, cur))
                cur = []
        if len(cur) >= 2:
            runs.append((wid, tags, cur))

    use = {}
    for _, _, ids in runs:
        for nid in ids:
            use[nid] = use.get(nid, 0) + 1
        use[ids[0]] += 2
        use[ids[-1]] += 2

    pieces = []
    for wid, tags, ids in runs:
        cuts = [0] + [i for i in range(1, len(ids) - 1) if use[ids[i]] >= 2] + [len(ids) - 1]
        for c0, c1 in zip(cuts[:-1], cuts[1:]):
            if ids[c0] == ids[c1]:
                if c1 - c0 < 4:
                    continue
                mid = (c0 + c1) // 2
                mk = ("mid", wid, mid)
                pieces.append((wid, tags, ids[c0], mk, [osm.nodes[i] for i in ids[c0:mid + 1]]))
                pieces.append((wid, tags, mk, ids[c1], [osm.nodes[i] for i in ids[mid:c1 + 1]]))
            else:
                pieces.append((wid, tags, ids[c0], ids[c1], [osm.nodes[i] for i in ids[c0:c1 + 1]]))

    nodes_xz = {}
    node_order = []
    edges = []
    for wid, tags, ka, kb, xz in pieces:
        xz = subdivide(xz)
        if len(xz) < 2:
            continue
        a = np.asarray(xz, dtype=np.float64)
        y = height(T, a[:, 0], a[:, 1]) + ROAD_LIFT
        hw = tags["highway"]
        edges.append({
            "ka": ka, "kb": kb, "hw": hw,
            "name": tags.get("name") or tags.get("ref") or "",
            "pts": np.column_stack([a[:, 0], y, a[:, 1]]),
            "bridge": tags.get("bridge") not in (None, "no"),
            "tunnel": tags.get("tunnel") not in (None, "no"),
        })
        for key, p in ((ka, xz[0]), (kb, xz[-1])):
            if key not in nodes_xz:
                nodes_xz[key] = p
                node_order.append(key)
    index = {k: i for i, k in enumerate(node_order)}

    node_y = {}
    for e in edges:
        for key, row in ((e["ka"], 0), (e["kb"], -1)):
            node_y.setdefault(key, float(e["pts"][row, 1]))
    for e in edges:
        e["pts"][0, 1] = node_y[e["ka"]]
        e["pts"][-1, 1] = node_y[e["kb"]]
        e["a"], e["b"] = index[e["ka"]], index[e["kb"]]

    nodes_out = []
    for k in node_order:
        x, z = nodes_xz[k]
        nodes_out.append({"p": [round(x, 2), round(node_y[k], 2), round(z, 2)], "kind": "normal", "radius": 0.0})

    edges_out = []
    for e in edges:
        p = e["pts"]
        t = road_type(e["hw"], float(p[:, 1].mean()))
        e["type"] = t
        e["len"] = float(np.sqrt((np.diff(p, axis=0) ** 2).sum(axis=1)).sum())
        edges_out.append({
            "a": e["a"], "b": e["b"], "type": t, "kind": "road", "elevated": False,
            "width": WIDTH.get(e["hw"], DEFAULT_WIDTH), "name": e["name"], "dense": True,
            "pts": [[round(float(r[0]), 2), round(float(r[1]), 2), round(float(r[2]), 2)] for r in p],
        })

    stats = {
        "ways_used": len(runs),
        "bridge_edges": sum(1 for e in edges if e["bridge"]),
        "tunnel_edges": sum(1 for e in edges if e["tunnel"]),
        "types": {},
    }
    for e in edges:
        stats["types"][e["type"]] = stats["types"].get(e["type"], 0) + 1
    km = sum(e["len"] for e in edges) / 1000.0
    return nodes_out, edges_out, km, stats


# ---------------------------------------------------------------------------------------------- network fixes
def _hlen(p: np.ndarray) -> np.ndarray:
    return np.hypot(np.diff(p[:, 0]), np.diff(p[:, 2]))


def _arc(p: np.ndarray) -> np.ndarray:
    return np.concatenate([[0.0], np.cumsum(_hlen(p))])


def smooth_along(s: np.ndarray, v: np.ndarray, sigma: float) -> np.ndarray:
    """Banded O(M) Gaussian along arc length s with odd reflection at both ends so shared node values stay exact."""
    m = len(v)
    if m < 3 or s[-1] <= 0.0 or sigma <= 1e-6:
        return v.copy()
    if m <= 256:
        se = np.concatenate([-s[:0:-1], s, 2.0 * s[-1] - s[-2::-1]])
        ve = np.concatenate([2.0 * v[0] - v[:0:-1], v, 2.0 * v[-1] - v[-2::-1]])
        w = np.exp(-0.5 * ((s[:, None] - se[None, :]) / sigma) ** 2)
        return (w * ve[None, :]).sum(axis=1) / w.sum(axis=1)
    # Fast banded path for long polylines (points are uniformly resampled at ~ROAD_STEP)
    ds = max(float(s[-1]) / float(m - 1), 1.0)
    r = max(1, int(math.ceil(4.0 * sigma / ds)))
    r = min(r, m - 1)
    left = 2.0 * v[0] - v[r:0:-1]
    right = 2.0 * v[-1] - v[-2:-r - 2:-1]
    ve = np.concatenate([left, v, right])
    k_idx = np.arange(-r, r + 1, dtype=np.float64)
    ker = np.exp(-0.5 * ((k_idx * ds) / sigma) ** 2)
    ker /= ker.sum()
    out = np.convolve(ve, ker, mode="valid")
    out[0] = v[0]
    out[-1] = v[-1]
    return out


def kink_points(p: np.ndarray, deg: float, max_travel: float = KINK_TRAVEL_M) -> np.ndarray:
    v = np.diff(p[:, [0, 2]], axis=0)
    L = np.hypot(v[:, 0], v[:, 1])
    ok = (L[:-1] > 1e-6) & (L[1:] > 1e-6)
    cosang = np.ones(len(L) - 1)
    cosang[ok] = (v[:-1, 0][ok] * v[1:, 0][ok] + v[:-1, 1][ok] * v[1:, 1][ok]) / (L[:-1][ok] * L[1:][ok])
    ang = np.degrees(np.arccos(np.clip(cosang, -1.0, 1.0)))
    return np.flatnonzero(ok & (ang > deg) & ((L[:-1] + L[1:]) < max_travel)) + 1


def unkink(p: np.ndarray) -> int:
    if len(p) < 3:
        return 0
    for it in range(60):
        idx = kink_points(p, KINK_DEG - 3.0, KINK_TRAVEL_M + 2.0)
        if len(idx) == 0:
            return 0
        q = p.copy()
        w = 1 + it // 4
        for k in idx:
            for j in range(max(1, k - w), min(len(p) - 2, k + w) + 1):
                q[j, [0, 2]] = 0.25 * p[j - 1, [0, 2]] + 0.5 * p[j, [0, 2]] + 0.25 * p[j + 1, [0, 2]]
                q[j, 0] = min(max(q[j, 0], -HALF), HALF)
                q[j, 2] = min(max(q[j, 2], -HALF), HALF)
        p[:] = q
    return len(kink_points(p, KINK_DEG, KINK_TRAVEL_M))


def components(nn: int, E):
    parent = list(range(nn))

    def find(x):
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    for e in E:
        ra, rb = find(e["a"]), find(e["b"])
        if ra != rb:
            parent[ra] = rb
    comp = [find(i) for i in range(nn)]
    ne = {}
    for e in E:
        ne[comp[e["a"]]] = ne.get(comp[e["a"]], 0) + 1
    return comp, ne


def lipschitz_env(y: np.ndarray, nbrs) -> np.ndarray:
    dist = y.astype(np.float64).tolist()
    heap = [(d, i) for i, d in enumerate(dist)]
    heapq.heapify(heap)
    while heap:
        d, i = heapq.heappop(heap)
        if d > dist[i]:
            continue
        for j, w in nbrs[i]:
            nd = d + w
            if nd < dist[j]:
                dist[j] = nd
                heapq.heappush(heap, (nd, j))
    return np.asarray(dist, dtype=np.float64)


class PointGraph:
    def __init__(self, nn: int, E):
        self.vid = []
        nxt = nn
        for e in E:
            k = len(e["pts"]) - 2
            self.vid.append(np.concatenate([[e["a"]], np.arange(nxt, nxt + k), [e["b"]]]).astype(np.int64))
            nxt += k
        self.n = nxt

    def scatter(self, ys) -> np.ndarray:
        v = np.zeros(self.n, dtype=np.float64)
        cnt = np.zeros(self.n, dtype=np.float64)
        for ids, y in zip(self.vid, ys):
            v[ids] += y
            cnt[ids] += 1.0
        return np.where(cnt > 0.0, v / np.maximum(cnt, 1.0), 0.0)

    def gather(self, v: np.ndarray):
        return [v[ids].copy() for ids in self.vid]

    def nbrs(self, E, g_edge):
        nb = [[] for _ in range(self.n)]
        for e, ids, g in zip(E, self.vid, g_edge):
            d = _hlen(e["pts"]) * g
            for k in range(len(d)):
                a, b = int(ids[k]), int(ids[k + 1])
                w = float(d[k])
                nb[a].append((b, w))
                nb[b].append((a, w))
        return nb


def limit_grades(E, G: PointGraph, ys, g_edge, sigma: float):
    nb = G.nbrs(E, g_edge)

    def env(v):
        return 0.5 * (lipschitz_env(v, nb) - lipschitz_env(-v, nb))

    v = env(G.scatter(ys))
    sm = [smooth_along(_arc(e["pts"]), y, sigma) for e, y in zip(E, G.gather(v))]
    v2 = env(G.scatter(sm))
    out = G.gather(v2)
    for idx, (e, y, g) in enumerate(zip(E, out, g_edge)):
        if len(y) < 4:
            continue
        ys_pol = smooth_along(_arc(e["pts"]), y, sigma * 0.5)
        ys_pol[0] = y[0]
        ys_pol[-1] = y[-1]
        d = _hlen(e["pts"])
        m = d > 0.01
        if m.any() and float((np.abs(np.diff(ys_pol))[m] / d[m]).max()) <= g:
            out[idx] = ys_pol
    return out


def spread_residual(px: np.ndarray, pz: np.ndarray, res: np.ndarray, radial_m: float = CONFORM_RADIAL_M, damp: float = 0.25) -> np.ndarray:
    cutoff = radial_m * 2.75
    K = int(math.ceil(cutoff / LAT)) + 1
    fxi, fzi = (px - X0) / LAT, (pz - X0) / LAT
    bx, bz = np.floor(fxi).astype(np.int64), np.floor(fzi).astype(np.int64)
    num = np.zeros(N * N, dtype=np.float64)
    den = np.zeros(N * N, dtype=np.float64)
    inv_2s2 = 0.5 / (radial_m * radial_m)
    cut2 = cutoff * cutoff
    for dz in range(-K, K + 2):
        for dx in range(-K, K + 2):
            cx, cz = bx + dx, bz + dz
            ok = (cx >= 0) & (cx < N) & (cz >= 0) & (cz < N)
            if not ok.any():
                continue
            ddx = (cx[ok] - fxi[ok]) * LAT
            ddz = (cz[ok] - fzi[ok]) * LAT
            d2 = ddx * ddx + ddz * ddz
            m = d2 < cut2
            if not m.any():
                continue
            q = d2[m] / cut2
            w = np.exp(-d2[m] * inv_2s2) * (1.0 - q) ** 2
            idx = cz[ok][m] * N + cx[ok][m]
            num += np.bincount(idx, weights=w * res[ok][m], minlength=N * N)
            den += np.bincount(idx, weights=w, minlength=N * N)
    return (num / (den + damp)).reshape(N, N)


def conform_terrain(T0: np.ndarray, E, target, sea_orig: np.ndarray):
    px = np.concatenate([e["pts"][:, 0] for e in E])
    pz = np.concatenate([e["pts"][:, 2] for e in E])
    tt = np.concatenate(target)
    land = ~sea_orig
    T = T0.astype(np.float64).copy()

    r0 = [t - height(T, e["pts"][:, 0], e["pts"][:, 2]) for e, t in zip(E, target)]
    rs = np.concatenate([smooth_along(_arc(e["pts"]), r, RESIDUAL_SIGMA_M) for e, r in zip(E, r0)])
    T = np.where(land, np.maximum(T + spread_residual(px, pz, rs, radial_m=CONFORM_RADIAL_M * 1.15, damp=0.25), 0.3), 0.0)

    hist = []
    for it in range(CONFORM_ITERS):
        res = worst_gap(T, px, pz, tt)
        hist.append((float(np.abs(res).mean()), float(np.abs(res).max())))
        rad = CONFORM_RADIAL_M if it < CONFORM_ITERS - 4 else CONFORM_RADIAL_M * 0.75
        damp = 0.20 if it < CONFORM_ITERS - 4 else 0.06
        T = np.where(land, np.maximum(T + 0.85 * spread_residual(px, pz, res, radial_m=rad, damp=damp), 0.3), 0.0)

    fx = np.clip((px - X0) / LAT, 0.0, N - 1.001)
    fz = np.clip((pz - X0) / LAT, 0.0, N - 1.001)
    ix = np.minimum(np.floor(fx).astype(np.int64), N - 2)
    iz = np.minimum(np.floor(fz).astype(np.int64), N - 2)
    tx, tz = fx - ix, fz - iz
    c_weights = [
        (iz, ix, (1.0 - tx) * (1.0 - tz)),
        (iz, ix + 1, tx * (1.0 - tz)),
        (iz + 1, ix, (1.0 - tx) * tz),
        (iz + 1, ix + 1, tx * tz),
    ]
    road_y = tt + ROAD_LIFT
    for _ in range(12):
        h_max = np.maximum(height(T, px, pz), height_bilinear(T, px, pz))
        excess = h_max - (road_y - 0.15)
        bad = excess > 0.0
        if not bad.any():
            break
        drop = np.zeros((N, N), dtype=np.float64)
        for cz, cx, cw in c_weights:
            m = bad & (cw > 0.05) & land[cz, cx]
            if m.any():
                need = np.minimum(excess[m] * np.minimum(cw[m] * 1.5, 1.0), excess[m])
                np.maximum.at(drop, (cz[m], cx[m]), need)
        if float(drop.max()) < 1e-4:
            break
        T = np.where(land, np.maximum(T - drop, 0.3), 0.0)

    res = worst_gap(T, px, pz, tt)
    hist.append((float(np.abs(res).mean()), float(np.abs(res).max())))
    return T.astype(np.float32), hist


def road_grade_max(p: np.ndarray) -> float:
    d = _hlen(p)
    m = d > 0.01
    return float((np.abs(np.diff(p[:, 1]))[m] / d[m]).max()) if m.any() else 0.0


def heading_yaw(p: np.ndarray, k: int) -> float:
    fx, fz = p[k + 1, 0] - p[k - 1, 0], p[k + 1, 2] - p[k - 1, 2]
    return math.degrees(math.atan2(-fx, -fz))


def pick_safe_spawn(nodes_out, edges_out):
    """Choose a spawn on a main road near the centre, >= 250 m from every degree >= 3 junction (RoadGraph.self_check)."""
    deg = [0] * len(nodes_out)
    for e in edges_out:
        deg[e["a"]] += 1
        deg[e["b"]] += 1
    junc_pts = np.array([nodes_out[i]["p"] for i, d in enumerate(deg) if d >= 3], dtype=np.float64)
    jtree = _cKDTree(junc_pts) if (_cKDTree is not None and len(junc_pts) > 0) else None

    for min_junc_dist in (250.0, 210.0, 0.0):
        for classes in (("highway",), ("country",), ("rural", "city", "mountain", "ramp")):
            best = None
            for ei, e in enumerate(edges_out):
                if e["type"] not in classes:
                    continue
                p = np.asarray(e["pts"], dtype=np.float64)
                if len(p) < 3 or _arc(p)[-1] < 200.0 or p[:, 1].min() < 1.0:
                    continue
                inner = p[1:-1]
                if min_junc_dist > 0.0 and len(junc_pts) > 0:
                    if jtree is not None:
                        jd, _ = jtree.query(inner, workers=1)
                    else:
                        jd = np.sqrt(((inner[:, None, :] - junc_pts[None, :, :]) ** 2).sum(axis=2)).min(axis=1)
                    ok = jd >= min_junc_dist
                    if not ok.any():
                        continue
                    idxs = np.flatnonzero(ok) + 1
                else:
                    idxs = np.arange(1, len(p) - 1)
                dd = np.hypot(p[idxs, 0], p[idxs, 2])
                j_best = int(dd.argmin())
                d_val = float(dd[j_best])
                if best is None or d_val < best[0]:
                    best = (d_val, ei, int(idxs[j_best]))
            if best is not None:
                _, ei, k = best
                p = np.asarray(edges_out[ei]["pts"], dtype=np.float64)
                seg3 = np.linalg.norm(np.diff(p, axis=0), axis=1)
                arc3 = np.concatenate([[0.0], np.cumsum(seg3)])
                return {"edge": ei, "s": float(arc3[k]), "dir": 1}, heading_yaw(p, k), edges_out[ei]["name"]
    raise RuntimeError("No valid spawn edge found")


def nearest_pairs(cn: np.ndarray, main_nodes: np.ndarray, node_xz: np.ndarray, top_k: int = 5):
    """Return up to top_k (gap, a_node, b_node) pairs between cn and main_nodes."""
    if _cKDTree is not None and len(main_nodes) > 0:
        tree = _cKDTree(node_xz[main_nodes])
        dists, idxs = tree.query(node_xz[cn], k=min(top_k, len(main_nodes)), workers=1)
        if dists.ndim == 1:
            dists = dists[:, None]
            idxs = idxs[:, None]
        pairs = []
        for ci in range(len(cn)):
            for r in range(dists.shape[1]):
                pairs.append((float(dists[ci, r]), int(cn[ci]), int(main_nodes[idxs[ci, r]])))
        pairs.sort(key=lambda x: x[0])
        return pairs[:top_k]
    pairs = []
    for c_start in range(0, len(cn), 64):
        sub = cn[c_start:c_start + 64]
        d = np.hypot(node_xz[sub][:, None, 0] - node_xz[main_nodes][None, :, 0],
                     node_xz[sub][:, None, 1] - node_xz[main_nodes][None, :, 1])
        flat_k = np.argsort(d, axis=None)[:top_k]
        for o in flat_k:
            ci, mi = np.unravel_index(o, d.shape)
            pairs.append((float(d[ci, mi]), int(sub[ci]), int(main_nodes[mi])))
    pairs.sort(key=lambda x: x[0])
    return pairs[:top_k]


def fix_network(T0: np.ndarray, nodes, edges, sea_orig: np.ndarray):
    log = []
    E = [{"a": e["a"], "b": e["b"], "type": e["type"], "name": e["name"], "width": e["width"],
          "pts": np.asarray(e["pts"], dtype=np.float64)} for e in edges]

    # 1. deduplicate (a, b)
    best = {}
    for i, e in enumerate(E):
        key = (min(e["a"], e["b"]), max(e["a"], e["b"]))
        if key not in best or len(e["pts"]) > len(E[best[key]]["pts"]):
            best[key] = i
    keep = sorted(best.values())
    n_dup = len(E) - len(keep)
    E = [E[i] for i in keep]
    log.append(f"duplicates removed: {n_dup}")
    node_xz = np.array([[n["p"][0], n["p"][2]] for n in nodes], dtype=np.float64)

    # 2. kinks + uniform ~10 m resampling
    n_kinked = 0
    left = 0
    for e in E:
        p = e["pts"]
        if len(kink_points(p, KINK_DEG, KINK_TRAVEL_M)):
            n_kinked += 1
        unkink(p)
        xz_res = resample_xz(p[:, [0, 2]], ROAD_STEP)
        xz_res[0] = node_xz[e["a"]]
        xz_res[-1] = node_xz[e["b"]]
        y_res = height(T0, xz_res[:, 0], xz_res[:, 1]) + ROAD_LIFT
        p_new = np.column_stack([xz_res[:, 0], y_res, xz_res[:, 1]])
        left += unkink(p_new)
        e["pts"] = p_new
    log.append("kinks: %d edges smoothed + resampled at ~%.0f m, %d kinks left" % (n_kinked, ROAD_STEP, left))

    # 3. connectivity linking
    nn = len(nodes)
    comp, ne = components(nn, E)
    main = max(ne, key=lambda c: ne[c])
    used = sorted({e["a"] for e in E} | {e["b"] for e in E})
    main_nodes = np.array([i for i in used if comp[i] == main], dtype=np.int64)
    n_linked = 0
    n_iso = 0
    for c in sorted(ne, key=lambda c: (ne[c], c)):
        if c == main:
            continue
        cn = np.array([i for i in used if comp[i] == c], dtype=np.int64)
        cnames = sorted({e["name"] for e in E if comp[e["a"]] == c and e["name"]})
        linked = False
        for gap, a, b in nearest_pairs(cn, main_nodes, node_xz, top_k=5):
            if gap >= LINK_MAX_GAP_M:
                break
            xz_link = resample_xz(np.array([node_xz[a], node_xz[b]], dtype=np.float64), ROAD_STEP)
            th = height(T0, xz_link[:, 0], xz_link[:, 1])
            if float(th.min()) <= 0.05:
                continue
            lp = np.column_stack([xz_link[:, 0], th + ROAD_LIFT, xz_link[:, 1]])
            gr = road_grade_max(np.column_stack([xz_link[:, 0], smooth_along(_arc(lp), lp[:, 1], PROFILE_SIGMA_M), xz_link[:, 1]]))
            if gr > LINK_MAX_GRADE:
                continue
            link_name = (cnames[0] + " link") if cnames else "connector"
            E.append({"a": a, "b": b, "type": "rural", "name": link_name, "width": DEFAULT_WIDTH, "pts": lp})
            main_nodes = np.concatenate([main_nodes, cn])
            n_linked += 1
            linked = True
            break
        if not linked:
            n_iso += 1
    log.append(f"connectivity: linked {n_linked} components to main, {n_iso} remained isolated (sea/fjords or >{LINK_MAX_GAP_M:.0f} m)")

    # 4. grade limiting
    G = PointGraph(nn, E)
    nat = [height(T0, e["pts"][:, 0], e["pts"][:, 2]) + ROAD_LIFT for e in E]
    g_edge = [GRADE_PREF.get(e["type"], GRADE_DEFAULT) for e in E]
    y1 = limit_grades(E, G, nat, g_edge, PROFILE_SIGMA_M)

    # 5. terrain conform + re-limit + polish
    T, hist = conform_terrain(T0, E, [y - ROAD_LIFT for y in y1], sea_orig)
    cur = [np.maximum(height(T, e["pts"][:, 0], e["pts"][:, 2]),
                      height_bilinear(T, e["pts"][:, 0], e["pts"][:, 2])) + ROAD_LIFT for e in E]
    y2 = limit_grades(E, G, cur, g_edge, PROFILE_SIGMA_M)
    for e, y in zip(E, y2):
        e["pts"][:, 1] = y

    T, hist2 = conform_terrain(T, E, [e["pts"][:, 1] - ROAD_LIFT for e in E], sea_orig)
    dT = T.astype(np.float64) - T0.astype(np.float64)
    log.append("terrain conform: pass1 |gap| mean/max %.2f/%.2f -> %.2f/%.2f m; polish %.2f/%.2f m; dT %+.1f..%+.1f m (%d cells >0.5m)" % (
        hist[0][0], hist[0][1], hist[-1][0], hist[-1][1], hist2[-1][0], hist2[-1][1],
        float(dT.min()), float(dT.max()), int((np.abs(dT) > 0.5).sum())))

    # 6. rebuild compact node list
    used = sorted({e["a"] for e in E} | {e["b"] for e in E})
    remap = {o: i for i, o in enumerate(used)}
    nodes_out = [{"p": [round(float(node_xz[o, 0]), 2), 0.0, round(float(node_xz[o, 1]), 2)], "kind": "normal", "radius": 0.0} for o in used]
    for e in E:
        e["a"], e["b"] = remap[e["a"]], remap[e["b"]]
        for key, row in (("a", 0), ("b", -1)):
            q = nodes_out[e[key]]["p"]
            q[1] = round(float(e["pts"][row, 1]), 2)
            e["pts"][row] = q
    log.append("rebuilt graph: nodes %d -> %d, edges %d -> %d" % (len(nodes), len(nodes_out), len(edges), len(E)))

    edges_out = []
    n_ex = 0
    for e in E:
        pts = [[round(float(r[0]), 2), round(float(r[1]), 2), round(float(r[2]), 2)] for r in e["pts"]]
        pts[0] = list(nodes_out[e["a"]]["p"])
        pts[-1] = list(nodes_out[e["b"]]["p"])
        d = {
            "a": e["a"], "b": e["b"], "type": e["type"], "kind": "road", "elevated": False,
            "width": e["width"], "name": e["name"], "dense": True, "pts": pts,
        }
        if road_grade_max(np.asarray(pts, dtype=np.float64)) > GRADE_HARD:
            d["grade_exception"] = True
            n_ex += 1
        edges_out.append(d)
    log.append(f"grade_exception edges (>12%): {n_ex}")

    spawn_out, yaw, spawn_name = pick_safe_spawn(nodes_out, edges_out)
    km = sum(float(_arc(np.asarray(e["pts"], dtype=np.float64))[-1]) for e in edges_out) / 1000.0
    return T, nodes_out, edges_out, spawn_out, yaw, spawn_name, km, log


# ---------------------------------------------------------------------------------------------- buildings
def building_height(tags: dict) -> float:
    h = tags.get("height") or tags.get("building:height")
    if h:
        try:
            v = float(str(h).lower().replace("m", "").replace(",", ".").strip())
            if 2.0 <= v <= 120.0:
                return v
        except ValueError:
            pass
    lv = tags.get("building:levels")
    if lv:
        try:
            v = float(str(lv).replace(",", ".").strip())
            if 0.5 <= v <= 40.0:
                return max(3.0, round(v * 3.0 + 1.0, 1))
        except ValueError:
            pass
    return BUILDING_HEIGHT.get(tags.get("building", ""), BUILDING_DEFAULT_HEIGHT)


def build_buildings(osm: Osm):
    bld = {}
    count = 0
    for wid in sorted(osm.ways):
        nodes, tags = osm.ways[wid]
        if "building" not in tags or tags.get("building") == "no":
            continue
        pts = []
        ok = True
        for nid in nodes:
            p = osm.nodes.get(nid)
            if p is None or not inside(p[0], p[1]):
                ok = False
                break
            pts.append(p)
        if not ok:
            continue
        if len(pts) > 1 and nodes[0] == nodes[-1]:
            pts = pts[:-1]
        if len(pts) < 3:
            continue
        area = 0.0
        for i in range(len(pts)):
            x1, z1 = pts[i]
            x2, z2 = pts[(i + 1) % len(pts)]
            area += x1 * z2 - x2 * z1
        if abs(area) < 2.0 * BUILDING_MIN_AREA:
            continue
        if area < 0:
            pts = pts[::-1]
        cx = sum(p[0] for p in pts) / len(pts)
        cz = sum(p[1] for p in pts) / len(pts)
        key = "%d,%d" % (math.floor(cx / TILE), math.floor(cz / TILE))
        flat = []
        for p in pts:
            flat += [round(p[0], 1), round(p[1], 1)]
        bld.setdefault(key, []).append([round(building_height(tags), 1), BUILDING_STYLE, flat])
        count += 1
    return bld, count


# ---------------------------------------------------------------------------------------------- rasters & labels
def blur(a: np.ndarray, sigma: float) -> np.ndarray:
    if _scipy_gauss is not None:
        return _scipy_gauss(a.astype(np.float64), sigma=sigma, mode="nearest")
    r = int(math.ceil(4.0 * sigma))
    k = np.exp(-0.5 * (np.arange(-r, r + 1) / sigma) ** 2)
    k /= k.sum()
    out = a.astype(np.float64)
    for axis in (0, 1):
        pad = [(0, 0), (0, 0)]
        pad[axis] = (r, r)
        p = np.pad(out, pad, mode="edge")
        acc = np.zeros_like(out)
        for i, w in enumerate(k):
            acc += w * (p[i:i + N, :] if axis == 0 else p[:, i:i + N])
        out = acc
    return out


def smoothstep(e0: float, e1: float, x: np.ndarray) -> np.ndarray:
    t = np.clip((x - e0) / (e1 - e0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def fill_feature(mask: np.ndarray, rings) -> None:
    gr = []
    for r in rings:
        a = np.asarray(r, dtype=np.float64)
        if len(a) >= 3:
            gr.append(np.column_stack([(a[:, 0] - X0) / LAT, (a[:, 1] - X0) / LAT]))
    if not gr:
        return
    vmin = min(float(g[:, 1].min()) for g in gr)
    vmax = max(float(g[:, 1].max()) for g in gr)
    j0 = max(int(math.ceil(vmin)), 0)
    j1 = min(int(math.ceil(vmax)) - 1, N - 1)
    if j1 < j0:
        return
    diff = np.zeros((j1 - j0 + 1, N + 1), dtype=np.int32)
    for g in gr:
        p0 = g
        p1 = np.roll(g, -1, axis=0)
        for (u0, v0), (u1, v1) in zip(p0, p1):
            if v0 == v1:
                continue
            lo, hi = (v0, v1) if v0 < v1 else (v1, v0)
            ja = max(int(math.ceil(lo)), j0)
            jb = min(int(math.ceil(hi)) - 1, j1)
            if jb < ja:
                continue
            js = np.arange(ja, jb + 1)
            u = u0 + (js - v0) * (u1 - u0) / (v1 - v0)
            i0 = np.clip(np.ceil(u), 0, N).astype(np.int64)
            np.add.at(diff, (js - j0, i0), 1)
    inner = (np.cumsum(diff, axis=1)[:, :N] % 2) == 1
    mask[j0:j1 + 1] |= inner


def stitch(way_node_lists):
    left = [list(w) for w in way_node_lists if len(w) >= 2]
    rings = []
    while left:
        ring = left.pop(0)
        grown = True
        while grown and ring[0] != ring[-1]:
            grown = False
            for i, w in enumerate(left):
                if w[0] == ring[-1]:
                    ring += w[1:]
                elif w[-1] == ring[-1]:
                    ring += w[::-1][1:]
                elif w[-1] == ring[0]:
                    ring = w[:-1] + ring
                elif w[0] == ring[0]:
                    ring = w[::-1][:-1] + ring
                else:
                    continue
                left.pop(i)
                grown = True
                break
        if ring[0] == ring[-1] and len(ring) >= 4:
            rings.append(ring)
    return rings


def landuse_masks(osm: Osm):
    city = np.zeros((N, N), dtype=bool)
    forest = np.zeros((N, N), dtype=bool)
    counts = {"city_polys": 0, "forest_polys": 0, "places": 0}

    def klass(tags):
        if tags.get("landuse") in CITY_LANDUSE:
            return "city"
        if tags.get("landuse") == "forest" or tags.get("natural") == "wood":
            return "forest"
        return None

    for wid in sorted(osm.ways):
        nodes, tags = osm.ways[wid]
        k = klass(tags)
        if k is None or len(nodes) < 4 or nodes[0] != nodes[-1] or any(n not in osm.nodes for n in nodes):
            continue
        fill_feature(city if k == "city" else forest, [[osm.nodes[n] for n in nodes]])
        counts[k + "_polys"] += 1
    for rid in sorted(osm.rels):
        members, tags = osm.rels[rid]
        k = klass(tags)
        if k is None or tags.get("type", "multipolygon") not in ("multipolygon", "boundary"):
            continue
        wl = [osm.ways[m["ref"]][0] for m in members
              if m.get("type") == "way" and m.get("role", "") in ("outer", "inner", "") and m["ref"] in osm.ways]
        rings = [nl for nl in stitch(wl) if all(n in osm.nodes for n in nl)]
        if rings:
            fill_feature(city if k == "city" else forest, [[osm.nodes[n] for n in r] for r in rings])
            counts[k + "_polys"] += 1

    places = []
    for nid in sorted(osm.node_tags):
        if osm.node_tags[nid].get("place") in PLACES and nid in osm.nodes:
            places.append(osm.nodes[nid])
    R = int(math.ceil(PLACE_RADIUS_M / LAT)) + 1
    for (x, z) in places:
        ci, cj = (x - X0) / LAT, (z - X0) / LAT
        i0, i1 = max(int(ci) - R, 0), min(int(ci) + R + 1, N)
        j0, j1 = max(int(cj) - R, 0), min(int(cj) + R + 1, N)
        if i1 <= i0 or j1 <= j0:
            continue
        ii, jj = np.meshgrid(np.arange(i0, i1), np.arange(j0, j1))
        city[j0:j1, i0:i1] |= np.hypot((ii - ci) * LAT, (jj - cj) * LAT) <= PLACE_RADIUS_M
    counts["places"] = len(places)
    return city, forest, counts


def build_labels(osm: Osm) -> list[dict]:
    """Extract spaced place labels (city/town major, village minor) for FullMap & Minimap."""
    rank = {"city": 0, "town": 1, "village": 2, "suburb": 3}
    cands = []
    for nid in sorted(osm.node_tags):
        tags = osm.node_tags[nid]
        pl = tags.get("place")
        nm = tags.get("name")
        if pl in rank and nm and nid in osm.nodes:
            x, z = osm.nodes[nid]
            if inside(x, z):
                cands.append((rank[pl], nm, x, z))
    cands.sort()
    out = []
    for rk, nm, x, z in cands:
        min_d = 3500.0 if rk <= 1 else 2200.0
        if any(math.hypot(x - o["pos"][0], z - o["pos"][1]) < min_d for o in out):
            continue
        out.append({"name": nm.upper() if rk <= 1 else nm, "pos": [round(x, 1), round(z, 1)], "major": rk <= 1})
        if len(out) >= 40:
            break
    if not out:
        out.append({"name": "NORDLAND", "pos": [0.0, 0.0], "major": True})
    return out


def sea_mask(T: np.ndarray) -> np.ndarray:
    zero = T <= 0.0
    sea = np.zeros((N, N), dtype=bool)
    dq = deque()
    for i in range(N):
        for (r, c) in ((0, i), (N - 1, i), (i, 0), (i, N - 1)):
            if zero[r, c] and not sea[r, c]:
                sea[r, c] = True
                dq.append((r, c))
    while dq:
        r, c = dq.popleft()
        for rr, cc in ((r - 1, c), (r + 1, c), (r, c - 1), (r, c + 1)):
            if 0 <= rr < N and 0 <= cc < N and zero[rr, cc] and not sea[rr, cc]:
                sea[rr, cc] = True
                dq.append((rr, cc))
    return sea


def dist_to_mask(mask: np.ndarray, max_m: float) -> np.ndarray:
    if _scipy_edt is not None:
        return np.minimum(_scipy_edt(~mask) * LAT, max_m + 1.0)
    R = int(math.ceil(max_m / LAT))
    best = np.full((N, N), np.inf)
    for dz in range(-R, R + 1):
        for dx in range(-R, R + 1):
            d = math.hypot(dx, dz) * LAT
            if d > max_m:
                continue
            sh = np.zeros((N, N), dtype=bool)
            zs = slice(max(dz, 0), N + min(dz, 0))
            zd = slice(max(-dz, 0), N + min(-dz, 0))
            xs = slice(max(dx, 0), N + min(dx, 0))
            xd = slice(max(-dx, 0), N + min(-dx, 0))
            sh[zd, xd] = mask[zs, xs]
            best = np.where(sh & (d < best), d, best)
    return np.where(np.isfinite(best), best, max_m + 1.0)


def make_weights(T: np.ndarray, sea: np.ndarray, city_m: np.ndarray, forest_m: np.ndarray):
    e = T.astype(np.float64)
    land = (~sea).astype(np.float64)
    gz, gx = np.gradient(e, LAT)
    slope = np.hypot(gx, gz)
    city = np.clip(blur(city_m * land, BLUR_SIGMA), 0.0, 1.0)
    forest = np.clip(blur(forest_m * land, BLUR_SIGMA), 0.0, 1.0)
    desert = np.zeros((N, N))
    mountain = np.clip(blur(smoothstep(250.0, 350.0, e), BLUR_SIGMA), 0.0, 1.0)
    hills_elev = smoothstep(60.0, 100.0, e) * (1.0 - smoothstep(250.0, 350.0, e))
    hills = np.clip(blur(hills_elev * smoothstep(0.08, 0.25, slope), BLUR_SIGMA), 0.0, 1.0)
    d = dist_to_mask(sea, COAST_RANGE_M)
    coast = np.clip(blur(np.clip(1.0 - d / COAST_RANGE_M, 0.0, 1.0), BLUR_SIGMA), 0.0, 1.0)
    planes = [city, forest, desert, mountain, hills, coast]
    return np.stack([np.clip(np.round(p * 255.0), 0, 255).astype(np.uint8) for p in planes])


def sea_polygons(sea: np.ndarray):
    rects = []
    active = {}

    def edge(i):
        return max(min(X0 + LAT * i, HALF), -HALF)

    def close(key, j_first, j_last):
        i0, i1 = key
        xa, xb = edge(i0 - 0.5), edge(i1 + 0.5)
        za, zb = edge(j_first - 0.5), edge(j_last + 0.5)
        rects.append([[round(xa, 1), round(za, 1)], [round(xb, 1), round(za, 1)], [round(xb, 1), round(zb, 1)], [round(xa, 1), round(zb, 1)]])

    for j in range(N):
        row = sea[j]
        d = np.diff(np.concatenate([[0], row.astype(np.int8), [0]]))
        starts = np.flatnonzero(d == 1)
        ends = np.flatnonzero(d == -1) - 1
        cur = {(int(s), int(e)) for s, e in zip(starts, ends)}
        for key in sorted(set(active) - cur):
            close(key, active.pop(key), j - 1)
        for key in sorted(cur - set(active)):
            active[key] = j
    for key in sorted(active):
        close(key, active[key], N - 1)
    return rects


def run_step(script: str, extra_args: list[str] | None = None) -> int:
    cmd = [sys.executable, str(TOOLS / script)] + (extra_args or [])
    print(f"\n>>> Running: {' '.join(cmd)}", flush=True)
    return subprocess.run(cmd, cwd=str(ROOT)).returncode


def main() -> int:
    bake_only = "--bake-only" in sys.argv
    with_landuse = "--with-landuse" in sys.argv

    if not bake_only:
        if not WINDOW_PATH.exists():
            rc = run_step("measure_nordland.py")
            if rc != 0:
                return rc
        rc = run_step("fetch_nordland.py")
        if rc != 0:
            return rc
        if with_landuse:
            run_step("fetch_nordland_landuse.py")
        if not ELEV_BIN.exists():
            rc = run_step("build_nordland_elev.py")
            if rc != 0:
                return rc

    if not WINDOW_PATH.exists():
        raise SystemExit(f"Missing {WINDOW_PATH}")
    win = json.loads(WINDOW_PATH.read_text(encoding="utf-8"))
    configure_window(win)
    print(f"\n=== BAKE NORDLAND ({win['label']} n={N} lattice={LAT} origin={X0} centre=({CLAT},{CLON})) ===", flush=True)

    OUT.mkdir(parents=True, exist_ok=True)
    T0 = load_terrain()
    sea_orig = sea_mask(T0)

    osm = Osm()
    osm.load()
    print(f"osm cache: {len(osm.files)} files, {len(osm.nodes)} nodes, {len(osm.ways)} ways, {len(osm.rels)} relations", flush=True)

    nodes, edges, km_raw, rstats = build_roads(osm, T0)
    print(f"build_roads: {len(nodes)} nodes, {len(edges)} edges, {km_raw:.1f} km", flush=True)
    T, nodes, edges, spawn, yaw, spawn_name, km, fixlog = fix_network(T0, nodes, edges, sea_orig)
    for line in fixlog:
        print("  fix: " + line, flush=True)

    T.astype("<f4").tofile(OUT / "terrain.bin")
    dump(OUT / "network.json", {"nodes": nodes, "edges": edges, "spawn": spawn})
    bld, n_b = build_buildings(osm)
    dump(OUT / "buildings.json", bld)

    sea = sea_mask(T) if bool(((T <= 0.0) != (T0 <= 0.0)).any()) else sea_orig
    city_m, forest_m, lc = landuse_masks(osm)
    W = make_weights(T, sea, city_m, forest_m)
    W.tofile(OUT / "weights.bin")

    rects = sea_polygons(sea)
    labels = build_labels(osm)
    default_spawn = {"edge": spawn["edge"], "s": spawn["s"], "id": "nordland_spawn", "region": "nordland", "yaw": round(yaw, 1)}
    meta = {
        "n": N, "lattice": LAT, "origin": X0,
        "regions": [{"id": "nordland", "name": "Nordland", "bounds": [int(-HALF), int(-HALF), int(HALF), int(HALF)]}],
        "spawns": [], "petrol": [], "landmarks": [], "water": [], "sea": rects, "labels": labels,
        "default_spawn": default_spawn, "attribution": ATTRIBUTION,
    }
    dump(OUT / "meta.json", meta)

    print("\n=== OUTPUT FILES ===", flush=True)
    for fn in ("terrain.bin", "weights.bin", "network.json", "buildings.json", "meta.json"):
        p = OUT / fn
        print(f"  {fn:15s} {p.stat().st_size:12d} bytes ({p.stat().st_size / (1024 * 1024):.2f} MB)", flush=True)

    land = ~sea
    print(f"\nSUMMARY nodes={len(nodes)} edges={len(edges)} road_km={km:.1f} buildings={n_b} "
          f"labels={len(labels)} sea_rects={len(rects)} land%={100.0 * float(land.mean()):.1f} "
          f"spawn_edge={spawn['edge']} ({spawn_name})", flush=True)

    return run_step("validate_baked_map.py", [str(OUT)])


if __name__ == "__main__":
    raise SystemExit(main())
