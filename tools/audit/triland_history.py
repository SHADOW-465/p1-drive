"""Did Triland's terrain ever match its mountain roads? Compares every committed bake. Read-only."""
import glob
import json
import math
import subprocess

import numpy as np

LOG = ["git", "log", "--format=%h %ad", "--date=format:%m-%d", "--", "data/world/baked/terrain.bin"]


def show(commit, path):
    return subprocess.run(["git", "show", "%s:%s" % (commit, path)], capture_output=True).stdout


def report(T, net):
    T = T.reshape(513, 513).astype(float)
    km = bur = mx = mb = 0.0
    roads = set()
    for i, e in enumerate(net["edges"]):
        if e["kind"] != "road":
            continue
        r = np.array(e["pts"], float)
        fx, fz = (r[:, 0] + 16384) / 64, (r[:, 2] + 16384) / 64
        ix, iz = np.clip(fx.astype(int), 0, 511), np.clip(fz.astype(int), 0, 511)
        u, v = fx - ix, fz - iz
        h = (T[iz, ix] * (1 - u) + T[iz, ix + 1] * u) * (1 - v) + (T[iz + 1, ix] * (1 - u) + T[iz + 1, ix + 1] * u) * v
        d = r[:, 1] - h
        s = np.concatenate([[0], np.hypot(np.diff(r[:, 0]), np.diff(r[:, 2]))])
        km += s[d > 8].sum() / 1000
        bur += s[d < -8].sum() / 1000
        mx, mb = max(mx, d.max()), max(mb, (-d).max())
        if (d > 8).any():
            roads.add(i)
    return "floating >8 m: %.2f km (max %.0f m) in %d roads; buried >8 m: %.2f km (max %.0f m)" % (km, mx, len(roads), bur, mb)


cur = np.fromfile("data/world/baked/terrain.bin", "<f4")
net = json.load(open("data/world/baked/network.json", encoding="utf-8"))
print("current      ", report(cur, net))
for line in subprocess.run(LOG, capture_output=True, text=True).stdout.split("\n"):
    if not line.strip():
        continue
    c = line.split()[0]
    t = np.frombuffer(show(c, "data/world/baked/terrain.bin"), "<f4")
    n = json.loads(show(c, "data/world/baked/network.json"))
    print("commit", line, report(t, n), "| terrain differs from current by up to %.1f m" % np.abs(t - cur).max())

print("\nsource streets on disk for Triland")
for f in sorted(glob.glob("data/world/regions/*.json")):
    d = json.load(open(f, encoding="utf-8"))
    best = max((k for k in d if isinstance(d[k], list) and d[k] and isinstance(d[k][0], dict)), key=lambda k: len(d[k]) if any(x in d[k][0] for x in ("pts", "points", "points_m", "spline")) else 0, default=None)
    rows = d.get(best) or []
    km = 0.0
    for e in rows:
        p = e.get("pts") or e.get("points") or e.get("points_m") or e.get("spline") or []
        for i in range(1, len(p)):
            km += math.hypot(p[i][0] - p[i - 1][0], p[i][-1] - p[i - 1][-1])
    print("  ", f.replace("\\", "/").split("/")[-1], "| list '%s' with %d roads, %.0f km" % (best, len(rows), km / 1000))
