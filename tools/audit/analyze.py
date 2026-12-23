"""Whole-map audit of the road graph and the drawn ground, from the arrays the game itself built (dump_graph.gd).
Usage: python tools/audit/analyze.py <dump_root> <map> [...]
Read-only. All positions are world x,z (the same numbers as the HUD line and --spawn=x,z)."""
import json
import math
import os
import sys

import numpy as np
from scipy.spatial import cKDTree

SPACING = 16.0
TYPE = ["highway", "country", "mountain", "city", "ramp", "rural"]
KIND = ["road", "bridge", "overpass", "tunnel"]
FOLDER = {"triland": "baked", "lofoten": "lofoten", "cruise": "cruise"}


def load(root, m):
    d = os.path.join(root, m)
    f = lambda n, t: np.fromfile(os.path.join(d, n), dtype=t)
    g = {k: f(k + ".i32", "<i4") for k in ("counts", "e_type", "e_kind", "e_a", "e_b", "node_kind")}
    g["ranges"] = f("ranges.i32", "<i4").reshape(-1, 2)
    for k in ("half_width", "clear_hw", "bank", "cap", "e_width", "node_radius"):
        g[k] = f(k + ".f32", "<f4").astype(np.float64)
    g["e_elev"] = f("e_elev.u8", "u1")
    g["pts"] = f("pts.f32", "<f4").reshape(-1, 3).astype(np.float64)
    g["nodes"] = f("nodes.f32", "<f4").reshape(-1, 3).astype(np.float64)
    gr = f("ground.f32", "<f4")
    n = int(round(math.sqrt(gr.size)))
    g["ground"] = gr.reshape(n, n).astype(np.float64)
    g["gn"] = n
    meta = json.load(open(os.path.join("data/world", FOLDER[m], "meta.json"), encoding="utf-8"))
    g["origin"] = float(meta["origin"])
    g["meta"] = meta
    g["start"] = np.concatenate([[0], np.cumsum(g["counts"])])
    g["eid"] = np.repeat(np.arange(len(g["counts"])), g["counts"])
    return g


def ground_minmax(g, x, z):
    """Ground height by bilinear, and the higher of the two triangulations (render and collider may pick either)."""
    fx = np.clip((x - g["origin"]) / SPACING, 0, g["gn"] - 1.001)
    fz = np.clip((z - g["origin"]) / SPACING, 0, g["gn"] - 1.001)
    ix, iz = fx.astype(int), fz.astype(int)
    tx, tz = fx - ix, fz - iz
    G = g["ground"]
    a, b, c, d = G[iz, ix], G[iz, ix + 1], G[iz + 1, ix], G[iz + 1, ix + 1]
    d1 = np.where(tx >= tz, a + tx * (b - a) + tz * (d - b), a + tz * (c - a) + tx * (d - c))
    d2 = np.where(tx + tz <= 1, a + tx * (b - a) + tz * (c - a), d + (1 - tx) * (c - d) + (1 - tz) * (b - d))
    bl = (a * (1 - tx) + b * tx) * (1 - tz) + (c * (1 - tx) + d * tx) * tz
    return bl, np.maximum(d1, d2)


def tangents(g):
    p = g["pts"]
    n = len(p)
    i0 = np.maximum(np.arange(n) - 1, g["start"][g["eid"]])
    i1 = np.minimum(np.arange(n) + 1, g["start"][g["eid"] + 1] - 1)
    t = p[i1] - p[i0]
    L = np.maximum(np.hypot(t[:, 0], t[:, 2]), 1e-6)
    return t[:, 0] / L, t[:, 2] / L, t[:, 1] / L


def spread(rows, k=8, r=600.0):
    """Worst first, at most one per r metres, so examples are different places."""
    out = []
    for row in rows:
        if all(math.hypot(row[1] - o[1], row[2] - o[2]) > r for o in out):
            out.append(row)
        if len(out) >= k:
            break
    return out


def show(title, rows, unit="m"):
    print("   worst (%s):" % title)
    for r in rows:
        print("     %7.2f %s  --spawn=%.0f,%.0f  y %.0f  %s" % (r[0], unit, r[1], r[2], r[3], r[4]))


def main(root, m):
    g = load(root, m)
    p, eid = g["pts"], g["eid"]
    tx, tz, slope = tangents(g)
    rx, rz = -tz, tx  # right of travel (tangent x up)
    kind, typ = g["e_kind"][eid], g["e_type"][eid]
    elev = g["e_elev"][eid] == 1
    tun = kind == 3
    seglen = np.zeros(len(p))
    same = eid[1:] == eid[:-1]
    d = np.diff(p, axis=0)
    seglen[1:][same] = np.hypot(d[:, 0], d[:, 2])[same]
    km = seglen.sum() / 1000
    lab = lambda i: "%s/%s edge %d" % (TYPE[typ[i]], KIND[kind[i]], eid[i])
    print("\n######## %s: %d edges, %.1f km (%.1f km elevated, %.1f km tunnel)" % (
        m.upper(), len(g["counts"]), km, seglen[elev].sum() / 1000, seglen[tun].sum() / 1000))

    # 1. ground standing on or above the road surface
    hw = g["half_width"][eid]
    g_road = ~elev & ~tun
    worst = np.full(len(p), -1e9)
    for f in (-1.0, -0.5, 0.0, 0.5, 1.0):
        lat = hw * f
        _, hi = ground_minmax(g, p[:, 0] + rx * lat, p[:, 2] + rz * lat)
        # e_bank: + = right edge higher
        worst = np.maximum(worst, hi - (p[:, 1] + lat * np.tan(g["bank"])))
    bad = g_road & (worst > 0.0)
    near = g_road & (worst > -0.10)
    print("1 GROUND OVER ROAD: %.2f km of ground road has ground above the surface (%.3f %%); %.2f km within 10 cm" % (
        seglen[bad].sum() / 1000, 100 * seglen[bad].sum() / max(seglen[g_road].sum(), 1), seglen[near].sum() / 1000))
    o = np.argsort(-worst * g_road)
    show("ground above road", spread([(worst[i], p[i, 0], p[i, 2], p[i, 1], lab(i)) for i in o[:4000] if g_road[i] and worst[i] > 0], 6))
    el_bad = elev & ~tun & (worst > 0.0)
    print("  bridge/overpass decks with ground through them: %.2f km" % (seglen[el_bad].sum() / 1000))
    o = np.argsort(-worst * (elev & ~tun))
    show("ground through deck", spread([(worst[i], p[i, 0], p[i, 2], p[i, 1], lab(i)) for i in o[:4000] if el_bad[i]], 6))
    if tun.any():
        cov = worst
        inside = tun & (cov > 0.0)
        print("  tunnels: %.2f km; ground passes through the bore on %.2f km (Terrain3D has no hole there)" % (
            seglen[tun].sum() / 1000, seglen[inside].sum() / 1000))
        for e in np.unique(eid[tun]):
            s = (eid == e)
            blocked = s & (worst > 0.0) & (worst < 7.0)
            i = np.where(s)[0][0]
            j = np.where(blocked)[0]
            print("     tunnel edge %d %s %.0f m, ground inside the bore (0-7 m over the road) on %.0f m%s" % (
                e, TYPE[g["e_type"][e]], seglen[s].sum(), seglen[blocked].sum(),
                "  e.g. --spawn=%.0f,%.0f" % (p[j[0], 0], p[j[0], 2]) if len(j) else ""))

    # 2. road edge floating over the ground (no bridge drawn)
    lo = np.full(len(p), 1e9)
    for f in (-1.0, 1.0):
        lat = (hw + 1.0) * f
        bl, _ = ground_minmax(g, p[:, 0] + rx * lat, p[:, 2] + rz * lat)
        lo = np.minimum(lo, bl - (p[:, 1] + lat * np.tan(g["bank"])))
    drop = -lo
    for lim in (1.5, 4.0, 8.0):
        s = g_road & (drop > lim)
        print("2 DROP BESIDE ROAD > %.1f m: %.2f km (%.2f %%)" % (lim, seglen[s].sum() / 1000, 100 * seglen[s].sum() / max(seglen[g_road].sum(), 1)))
    o = np.argsort(-drop * g_road)
    show("drop beside a road that is not a bridge", spread([(drop[i], p[i, 0], p[i, 2], p[i, 1], lab(i)) for i in o[:20000] if g_road[i] and drop[i] > 1.5], 6))

    # 3. grade, vertical kink, curve radius
    ds = np.maximum(seglen, 1e-3)
    gr = np.zeros(len(p))
    gr[1:][same] = np.abs(d[:, 1])[same] / ds[1:][same]
    for lim in (0.12, 0.16, 0.20):
        s = (gr > lim) & (seglen > 0.5)
        print("3 GRADE > %.0f %%: %.2f km in %d edges" % (lim * 100, seglen[s].sum() / 1000, len(np.unique(eid[s]))))
    o = np.argsort(-gr * (seglen > 0.5))
    show("grade", spread([(gr[i] * 100, p[i, 0], p[i, 2], p[i, 1], lab(i)) for i in o[:20000] if seglen[i] > 0.5], 6), "%")
    mid = np.zeros(len(p), bool)
    mid[1:-1] = (eid[1:-1] == eid[:-2]) & (eid[1:-1] == eid[2:])
    gs = np.zeros(len(p))
    gs[1:][same] = d[:, 1][same] / ds[1:][same]
    brk = np.zeros(len(p))
    brk[1:-1] = np.abs(gs[2:] - gs[1:-1])
    brk[~mid] = 0
    # airborne speed over a crest: v = sqrt(g R), R = run / break
    crest = np.zeros(len(p))
    crest[1:-1] = gs[1:-1] - gs[2:]
    run = np.zeros(len(p))
    run[1:-1] = (seglen[1:-1] + seglen[2:]) / 2
    with np.errstate(divide="ignore", invalid="ignore"):
        v = np.where(mid & (crest > 0.005) & (run > 1.0), np.sqrt(9.81 * run / np.maximum(crest, 1e-9)) * 3.6, 1e9)
    for t, lim in ((0, 250), (0, 180), (1, 120), (3, 80)):
        s = (typ == t) & (v < lim)
        print("3 CREST that lifts the car below %d km/h on %s: %d places" % (lim, TYPE[t], len(spread([(0, p[i, 0], p[i, 2]) for i in np.where(s)[0]], 100000, 60.0)) if s.sum() < 6000 else s.sum()))
    o = np.argsort(np.where(typ == 0, v, 1e9))
    show("highway crest, takeoff speed", spread([(v[i], p[i, 0], p[i, 2], p[i, 1], lab(i)) for i in o[:3000] if v[i] < 250 and typ[i] == 0], 6), "km/h")

    # 4. crossings and overlaps between roads that share no junction
    tree = cKDTree(p[:, [0, 2]])
    ea, eb = g["e_a"], g["e_b"]
    pairs = tree.query_pairs(5.0, output_type="ndarray")
    i, j = pairs[:, 0], pairs[:, 1]
    k = eid[i] != eid[j]
    i, j = i[k], j[k]
    ei, ej = eid[i], eid[j]
    shared = (ea[ei] == ea[ej]) | (ea[ei] == eb[ej]) | (eb[ei] == ea[ej]) | (eb[ei] == eb[ej])
    cosang = np.abs(tx[i] * tx[j] + tz[i] * tz[j])
    dy = np.abs(p[i, 1] - p[j, 1])
    cross = ~shared & (cosang < math.cos(math.radians(25)))
    agg = {}
    for a, b, h, q in zip(ei[cross], ej[cross], dy[cross], i[cross]):
        key = (min(a, b), max(a, b))
        if key not in agg or h < agg[key][0]:
            agg[key] = (h, q)
    v_ = np.array([a[0] for a in agg.values()]) if agg else np.zeros(0)
    print("4 CROSSINGS without a junction: %d; same level (<0.5 m) %d; stacked 0.5-3 m %d; low clearance 3-4.5 m %d; clear >4.5 m %d" % (
        len(v_), (v_ < 0.5).sum(), ((v_ >= 0.5) & (v_ < 3)).sum(), ((v_ >= 3) & (v_ < 4.5)).sum(), (v_ >= 4.5).sum()))
    st = sorted([(h, p[q, 0], p[q, 2], p[q, 1], lab(q)) for h, q in agg.values() if 0.5 <= h < 4.5], key=lambda r: abs(r[0] - 1.8))
    show("stacked or too low to pass", spread(st, 8))
    fl = [(h, p[q, 0], p[q, 2], p[q, 1], lab(q)) for h, q in agg.values() if h < 0.5]
    show("two roads crossing flat with no junction", spread(fl, 5))
    # parallel overlap: slabs of two roads running side by side share ground at different heights
    pr = tree.query_pairs(12.0, output_type="ndarray")
    a, b = pr[:, 0], pr[:, 1]
    k = eid[a] != eid[b]
    a, b = a[k], b[k]
    k = np.abs(tx[a] * tx[b] + tz[a] * tz[b]) > math.cos(math.radians(20))
    a, b = a[k], b[k]
    dx_, dz_ = p[b, 0] - p[a, 0], p[b, 2] - p[a, 2]
    latd = np.abs(dx_ * rx[a] + dz_ * rz[a])
    lon = np.abs(dx_ * tx[a] + dz_ * tz[a])
    need = np.minimum(g["cap"][a], g["half_width"][eid[a]]) + np.minimum(g["cap"][b], g["half_width"][eid[b]])
    h = np.abs(p[a, 1] - p[b, 1])
    s = (lon < 3.0) & (latd < need - 0.5) & (h > 0.12) & (h < 3.0) & (latd > 0.3)
    smp = np.unique(np.concatenate([a[s], b[s]]))
    print("4 SIDE BY SIDE roads overlapping with a 0.12-3 m height step: %.2f km" % (seglen[smp].sum() / 1000 / 2))
    order = np.argsort(-h * s)
    show("step between overlapping lanes", spread([(h[q], p[a[q], 0], p[a[q], 2], p[a[q], 1], lab(a[q])) for q in order[:30000] if s[q]], 6))

    # 5. joints: does each road end where its node is
    st_, en = g["start"][:-1], g["start"][1:] - 1
    nd = g["nodes"]
    e0 = np.abs(p[st_, 1] - nd[ea, 1])
    e1 = np.abs(p[en, 1] - nd[eb, 1])
    dxz0 = np.hypot(p[st_, 0] - nd[ea, 0], p[st_, 2] - nd[ea, 2])
    dxz1 = np.hypot(p[en, 0] - nd[eb, 0], p[en, 2] - nd[eb, 2])
    allh = np.concatenate([e0, e1])
    print("5 JOINTS: road end vs junction height: >0.10 m %d, >0.30 m %d of %d ends; sideways >0.5 m %d" % (
        (allh > 0.10).sum(), (allh > 0.30).sum(), len(allh), (np.concatenate([dxz0, dxz1]) > 0.5).sum()))
    deg = np.bincount(np.concatenate([ea, eb]), minlength=len(nd))
    dead = np.where(deg == 1)[0]
    lim = abs(g["origin"]) - 300
    inner = [n for n in dead if abs(nd[n, 0]) < lim and abs(nd[n, 2]) < lim]
    eo = {}
    for e in range(len(ea)):
        eo.setdefault(ea[e], e)
        eo.setdefault(eb[e], e)
    hwdead = [n for n in inner if g["e_type"][eo[n]] in (0, 4)]
    print("5 DEAD ENDS inside the map: %d (highway or ramp: %d)" % (len(inner), len(hwdead)))
    for n in hwdead[:8]:
        print("     --spawn=%.0f,%.0f  %s" % (nd[n, 0], nd[n, 2], TYPE[g["e_type"][eo[n]]]))

    # 6. straights for top-speed cruising
    best = []
    for e in np.where((g["e_type"] == 0))[0]:
        s0, s1 = g["start"][e], g["start"][e + 1]
        if s1 - s0 > 4:
            best.append(seglen[s0:s1].sum())
    print("6 HIGHWAY: %.1f km in %d edges, longest single edge %.1f km" % (sum(best) / 1000, len(best), max(best or [0]) / 1000))

    # 7. plains: how flat / rough the drawn ground is, and lattice facets
    G = g["ground"]
    sx = np.abs(np.diff(G, axis=1)) / SPACING
    lap = np.abs(G[1:-1, 2:] + G[1:-1, :-2] - 2 * G[1:-1, 1:-1])
    print("7 GROUND: height %.1f..%.1f m; slope >45 deg on %.2f %% of cells; sharp 16 m spikes >6 m: %d cells" % (
        G.min(), G.max(), 100 * (sx > 1.0).mean(), int((lap > 12).sum())))
    ys, xs = np.where(lap > 12)
    vals = lap[ys, xs] / 2
    oo = np.argsort(-vals)[:3000]
    show("ground spike", spread([(vals[q], g["origin"] + (xs[q] + 1) * SPACING, g["origin"] + (ys[q] + 1) * SPACING, G[ys[q] + 1, xs[q] + 1], "") for q in oo], 5))


if __name__ == "__main__":
    for mm in sys.argv[2:]:
        main(sys.argv[1], mm)
