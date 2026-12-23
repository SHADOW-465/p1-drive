"""Builds the screenshot / drive lists for tour.gd from the measured faults. Read-only for the game."""
import json
import math
import sys

import numpy as np

sys.path.insert(0, "tools/audit")
from analyze import load, ground_minmax, TYPE  # noqa: E402

root = sys.argv[1]
g = load(root, "triland")
p, eid, st = g["pts"], g["eid"], g["start"]
step = lambda e: float(np.hypot(*(p[st[e] + 1] - p[st[e]])[[0, 2]]))


def approach(e, at_start, back):
    """A start point `back` metres before the given end of edge e, on the road that leads into it."""
    n = g["e_a"][e] if at_start else g["e_b"][e]
    cand = [o for o in np.where((g["e_a"] == n) | (g["e_b"] == n))[0] if o != e and g["e_kind"][o] != 3]
    # the arm most in line with the edge
    q = p[st[e]:st[e + 1]] if at_start else p[st[e]:st[e + 1]][::-1]
    h = (q[min(5, len(q) - 1)] - q[0])[[0, 2]]
    best = None
    for o in cand:
        r = p[st[o]:st[o + 1]]
        out = r if g["e_a"][o] == n else r[::-1]
        d = (out[min(5, len(out) - 1)] - out[0])[[0, 2]]
        c = -float(np.dot(h, d)) / max(np.linalg.norm(h) * np.linalg.norm(d), 1e-9)
        if best is None or c > best[0]:
            best = (c, o, out)
    if best is None:
        return None
    c, o, out = best
    s = np.concatenate([[0], np.cumsum(np.hypot(np.diff(out[:, 0]), np.diff(out[:, 2])))])
    i = int(np.argmin(np.abs(s - back)))
    # travel is towards the node: against `out`; edge order is `out` when e_a is the node
    return [float(v) for v in out[i]], (-1 if g["e_a"][o] == n else 1), int(o)


tl = []
for e in np.where(g["e_kind"] == 3)[0]:
    for at_start in (True, False):
        a = approach(e, at_start, 180.0)
        if a:
            tl.append({"name": "tunnel_e%d_%s" % (e, "a" if at_start else "b"), "pos": a[0], "dir": a[1], "drive": 14.0})
            print("tunnel edge %d end %s: start on edge %d (%s) at %s" % (e, "a" if at_start else "b", a[2], TYPE[g["e_type"][a[2]]], [round(v) for v in a[0]]))
for e, x, z in ((12, 6575, -5112), (4, -5434, -3042), (20, -2628, -105)):
    q = p[st[e]:st[e + 1]]
    i = int(np.argmin(np.hypot(q[:, 0] - x, q[:, 2] - z)))
    k = max(1, int(120 / step(e)))
    fw = i - k >= 0
    j = i - k if fw else min(i + k, len(q) - 1)
    tl.append({"name": "bridge_e%d_ground" % e, "pos": [float(v) for v in q[j]], "dir": 1 if fw else -1, "drive": 9.0})
json.dump(tl, open("logs/audit/tour_triland_drive.json", "w"), indent=1)

looks = [
    ("float_mtn_66", [6315, 320, -5270], [90, 0, 90]), ("float_mtn_66_chase", [6315, 320, -5270], None),
    ("float_mtn_66b", [5517, 455, -6146], [-110, 10, 60]), ("float_mtn_80", [-5643, 255, -3217], [80, -5, -80]),
    ("tokyo_c1", [9777, 18.6, -1692], None), ("tokyo_street", [8233, 43, 461], None),
    ("monaco", [-8057, 36.4, 241], None), ("dubai_downtown", [-553, 6.1, 5500], None),
    ("dubai_air", [-553, 6.1, 5500], [250, 160, 250]), ("tokyo_water_hidden", [12414, 9, -2867], [180, 90, 180]),
]
w = np.fromfile("data/world/baked/weights.bin", dtype="u1").reshape(6, 513, 513) / 255.0
des = w[2]
cand = []
for e in np.where((g["e_kind"] == 0) & np.isin(g["e_type"], (0, 1)))[0]:
    q = p[st[e]:st[e + 1]:50]
    for r in q:
        ix, iz = int((r[0] + 16384) / 64), int((r[2] + 16384) / 64)
        if 0 <= ix < 513 and 0 <= iz < 513:
            cand.append((des[iz, ix], *r))
cand.sort(key=lambda c: -c[0])
print("most desert road points:", [(round(c[0], 2), round(c[1]), round(c[3])) for c in cand[:3]])
for k, c in enumerate(cand[:1] + cand[len(cand) // 40:len(cand) // 40 + 1]):
    looks.append(("dubai_desert_%d" % k, [c[1], c[2], c[3]], None))
json.dump([{"name": n, "pos": q, "dir": 1, **({"eye": ey} if ey else {})} for n, q, ey in looks], open("logs/audit/tour_triland_look.json", "w"), indent=1)

lof = [("spawn", None, None), ("stacked_14181", [14181, 14, -6050], None), ("stacked_14181_air", [14181, 14, -6050], [60, 45, 60]),
       ("crest_14047", [14047, 41, 284], None), ("town_leknes", [-2312, 41, 8845], None), ("coast_road", [-13850, 3, 8193], None),
       ("coast_air", [-13850, 3, 8193], [300, 180, 300]), ("mountain_air", [4041, 34, -8777], [350, 220, 350]), ("step_16150", [-16150, 22, 6397], [40, 25, 40]),
       ("drop_7140", [-7140, 31, 11808], [50, 5, 50])]
gl = load(root, "lofoten")
net = json.load(open("data/world/lofoten/network.json", encoding="utf-8"))["spawn"]
sp = gl["pts"][gl["start"][net["edge"]] + 20]
json.dump([{"name": n, "pos": q or [float(v) for v in sp], "dir": 1, **({"eye": ey} if ey else {})} for n, q, ey in lof], open("logs/audit/tour_lofoten_look.json", "w"), indent=1)

cr = [("spawn", [2113.9, 239.9, 9504.1], None), ("spawn_air", [2113.9, 239.9, 9504.1], [350, 200, 350]),
      ("aldhaid_town", [-10266, 120, -11133], None), ("aldhaid_air", [-10266, 120, -11133], [300, 200, 300]),
      ("stacked_1545", [-1545, 162, -3503], [45, 30, 45]), ("flat_x_11826", [-11826, 157, 8916], [50, 35, 50]),
      ("step_20393", [-20393, 195, 29581], [45, 25, 45]), ("drop_26758", [26758, 712, 21618], [90, 10, 90]),
      ("mountain_19150", [19150, 460, -25640], None), ("mountain_air", [19150, 460, -25640], [350, 220, 350]),
      ("mapedge_32752", [32752, 178, 20986], None), ("mapedge_air", [32752, 178, 20986], [-250, 120, 250]), ("village_24940", [24940, 300, -1692], None)]
json.dump([{"name": n, "pos": q, "dir": 1, **({"eye": ey} if ey else {})} for n, q, ey in cr], open("logs/audit/tour_cruise_look.json", "w"), indent=1)
gc = load(root, "cruise")
pc, sc, ec = gc["pts"], gc["start"], gc["eid"]
dl = []
for name, x, z, e in (("air_6429", -6429, -5685, 8816), ("air_20534", -20534, 29629, 955), ("air_9010", -9010, 3707, 201), ("air_9291", -9291, 4166, 58), ("ramp_9954", -9954, -12667, 3068), ("city_24940", 24940, -1692, 8075)):
    q = pc[sc[e]:sc[e + 1]]
    i = int(np.argmin(np.hypot(q[:, 0] - x, q[:, 2] - z)))
    L = np.concatenate([[0], np.cumsum(np.hypot(np.diff(q[:, 0]), np.diff(q[:, 2])))])
    for d in (1, -1):
        room = L[i] if d == 1 else L[-1] - L[i]
        j = 0 if d == 1 else len(q) - 1
        if room > 350:
            j = int(np.argmin(np.abs(L - (L[i] - 350 * d))))
        dl.append({"name": "%s_%s" % (name, "fwd" if d == 1 else "back"), "pos": [float(v) for v in q[j]], "dir": d, "drive": 12.0})
json.dump(dl, open("logs/audit/tour_cruise_drive.json", "w"), indent=1)
print("lists written:", len(tl), "triland drives,", len(looks), "triland looks,", len(lof), "lofoten,", len(cr), "cruise looks,", len(dl), "cruise drives")
