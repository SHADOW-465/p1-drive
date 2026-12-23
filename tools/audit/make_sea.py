"""Is Lofoten's sea visible? Ground height under the sea polygons, and shots that look from a road towards the sea. Read-only."""
import json
import sys

import numpy as np

sys.path.insert(0, "tools/audit")
from analyze import load, SPACING  # noqa: E402
from scipy.spatial import cKDTree  # noqa: E402

root = sys.argv[1]


def area(P):
    return abs(np.dot(P[:, 0], np.roll(P[:, 1], 1)) - np.dot(P[:, 1], np.roll(P[:, 0], 1))) / 2


def inside(P, xs, zs):
    ins = np.zeros((len(zs), len(xs)), bool)
    x1, z1 = P[:, 0], P[:, 1]
    x2, z2 = np.roll(x1, -1), np.roll(z1, -1)
    for j, z in enumerate(zs):
        k = ((z1 <= z) & (z2 > z)) | ((z2 <= z) & (z1 > z))
        if k.any():
            cr = np.sort(x1[k] + (z - z1[k]) / (z2[k] - z1[k]) * (x2[k] - x1[k]))
            ins[j] = (np.searchsorted(cr, xs) % 2) == 1
    return ins


for m, want in (("lofoten", 4), ("triland", 2)):
    g = load(root, m)
    p, G, o, n = g["pts"], g["ground"], g["origin"], g["gn"]
    k = cKDTree(p[:, [0, 2]])
    polys = sorted((np.asarray(s, float) for s in g["meta"].get("sea", [])), key=lambda P: -area(P))
    H = []
    shots = []
    used = []
    for P in polys:
        i0, i1 = np.clip(((np.array([P[:, 0].min(), P[:, 0].max()]) - o) / SPACING).astype(int), 0, n - 1)
        j0, j1 = np.clip(((np.array([P[:, 1].min(), P[:, 1].max()]) - o) / SPACING).astype(int), 0, n - 1)
        xs, zs = o + np.arange(i0, i1 + 1) * SPACING, o + np.arange(j0, j1 + 1) * SPACING
        ins = inside(P, xs, zs)
        if not ins.any():
            continue
        h = G[j0:j1 + 1, i0:i1 + 1][ins]
        H.append(h)
        if area(P) < 3e5 or len(shots) >= want:
            continue
        zz, xx = np.nonzero(ins)
        S = np.stack([xs[xx], zs[zz]], 1)
        d, i = k.query(S)
        near = (d > 40) & (d < 260)
        if not near.any():
            continue
        q = int(np.argmin(np.where(near, d, 1e9)))
        r = p[i[q]]
        if any(np.hypot(r[0] - u[0], r[2] - u[1]) < 2500 for u in used):
            continue
        # aim at the middle of the sea points within 900 m of this road point
        w = S[np.hypot(S[:, 0] - r[0], S[:, 1] - r[2]) < 900].mean(0) - r[[0, 2]]
        w /= max(np.linalg.norm(w), 1e-6)
        used.append((r[0], r[2]))
        shots.append({"name": "%s_sea_%d" % (m, len(shots)), "pos": [float(v) for v in r], "dir": 1, "eye": [float(-w[0] * 90), 60.0, float(-w[1] * 90)]})
        print("  shot %d: road (%.0f, %.0f) y %.1f, sea starts %.0f m away, that sea area is %.2f km2, ground under it median %.2f m" % (len(shots) - 1, r[0], r[2], r[1], d[q], area(P) / 1e6, np.median(h)))
    H = np.concatenate(H)
    print("%s: %.1f km2 of sea points; ground under the sea: 1%% %.2f, 10%% %.2f, half %.2f, 90%% %.2f, 99%% %.2f m; within 0.3 m of the water line: %.0f %%; above it: %.1f %%" % (
        m, len(H) * SPACING ** 2 / 1e6, *np.percentile(H, [1, 10, 50, 90, 99]), 100 * (np.abs(H) < 0.3).mean(), 100 * (H > 0).mean()))
    if m == "triland":
        shots.append({"name": "monaco_sea", "pos": [-8055, 8.7, 240], "dir": 1, "eye": [-60, 60, -60]})
    json.dump(shots, open("logs/audit/tour_%s_sea.json" % m, "w"), indent=1)
    print("  %d shots listed" % len(shots))
json.dump([{"name": n_, "pos": q_, "dir": 1, "eye": [14, 9, 14]} for n_, q_ in (("wall_14313", [14313, 259, 29254]), ("wall_12425", [12425, 334, -10396]), ("prop_2322", [-2322, 192, 7332]), ("pad_30667", [30667, 71, 10349]))],
          open("logs/audit/tour_cruise_walls.json", "w"), indent=1)
