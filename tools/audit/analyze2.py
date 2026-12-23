"""Second pass of the audit: stricter crossing test, ballistic take-off test, water vs ground, map edges.
Usage: python tools/audit/analyze2.py <dump_root> <map> [...]   (read-only)"""
import math
import sys
import heapq

import numpy as np

sys.path.insert(0, "tools/audit")
from analyze import load, ground_minmax, tangents, spread, TYPE, KIND, SPACING  # noqa: E402


def graph_dist(adj, src, dst, limit):
    """Shortest road distance between two junctions, or inf past the limit."""
    best = {src: 0.0}
    q = [(0.0, src)]
    while q:
        d, n = heapq.heappop(q)
        if n in dst:
            return d
        if d > best.get(n, 1e18) or d > limit:
            continue
        for m, L in adj[n]:
            nd = d + L
            if nd < best.get(m, 1e18) and nd <= limit:
                best[m] = nd
                heapq.heappush(q, (nd, m))
    return math.inf


def crossings(g, m):
    """True XZ intersections of two road centre lines that do not meet at a junction within 60 m of road."""
    p, eid, start = g["pts"], g["eid"], g["start"]
    same = eid[1:] == eid[:-1]
    a = np.where(same)[0]
    A, B = p[a], p[a + 1]
    cell = 24.0
    grid = {}
    for k in range(len(a)):
        x0, x1 = sorted((A[k, 0], B[k, 0]))
        z0, z1 = sorted((A[k, 2], B[k, 2]))
        for cx in range(int(x0 // cell), int(x1 // cell) + 1):
            for cz in range(int(z0 // cell), int(z1 // cell) + 1):
                grid.setdefault((cx, cz), []).append(k)
    seen = {}
    for ks in grid.values():
        n = len(ks)
        if n < 2:
            continue
        ks = np.array(ks)
        E = eid[a[ks]]
        if (E == E[0]).all():
            continue
        for ii in range(n - 1):
            k = ks[ii]
            js = ks[ii + 1:]
            js = js[eid[a[js]] != E[ii]]
            if not len(js):
                continue
            r = B[k] - A[k]
            s = B[js] - A[js]
            w = A[js] - A[k]
            den = r[0] * s[:, 2] - r[2] * s[:, 0]
            ok = np.abs(den) > 1e-9
            t = np.where(ok, (w[:, 0] * s[:, 2] - w[:, 2] * s[:, 0]) / np.where(ok, den, 1), -1)
            u = np.where(ok, (w[:, 0] * r[2] - w[:, 2] * r[0]) / np.where(ok, den, 1), -1)
            hit = ok & (t >= 0) & (t <= 1) & (u >= 0) & (u <= 1)
            for j, tt, uu in zip(js[hit], t[hit], u[hit]):
                e1, e2 = eid[a[k]], eid[a[j]]
                key = (min(e1, e2), max(e1, e2))
                y1 = A[k, 1] + tt * r[1]
                y2 = A[j, 1] + uu * (B[j, 1] - A[j, 1])
                x = A[k] + tt * r
                nr, ns = np.hypot(r[0], r[2]), np.hypot(B[j, 0] - A[j, 0], B[j, 2] - A[j, 2])
                ca = abs((r[0] * (B[j, 0] - A[j, 0]) + r[2] * (B[j, 2] - A[j, 2])) / max(nr * ns, 1e-9))
                seen.setdefault(key, []).append((abs(y1 - y2), x[0], x[2], max(y1, y2), math.degrees(math.acos(min(ca, 1)))))
    adj = [[] for _ in range(len(g["nodes"]))]
    seg = np.zeros(len(p))
    d = np.diff(p, axis=0)
    seg[1:][same] = np.hypot(d[:, 0], d[:, 2])[same]
    L = np.add.reduceat(seg, start[:-1])
    for e in range(len(L)):
        adj[g["e_a"][e]].append((g["e_b"][e], L[e]))
        adj[g["e_b"][e]].append((g["e_a"][e], L[e]))
    nd = g["nodes"]
    rows = []
    linked = 0
    for (e1, e2), hits in seen.items():
        s1, s2 = {g["e_a"][e1], g["e_b"][e1]}, {g["e_a"][e2], g["e_b"][e2]}
        for h in hits:
            # shares a junction close to the crossing point: the normal end of two roads that meet
            near = [n for n in s1 & s2 if math.hypot(nd[n, 0] - h[1], nd[n, 2] - h[2]) < 40]
            if near:
                continue
            n1 = [n for n in s1 if math.hypot(nd[n, 0] - h[1], nd[n, 2] - h[2]) < 60]
            n2 = {n for n in s2 if math.hypot(nd[n, 0] - h[1], nd[n, 2] - h[2]) < 60}
            if n1 and n2 and min(graph_dist(adj, n, n2, 60.0) for n in n1) < 60.0:
                linked += 1
                continue
            rows.append(h + (e1, e2))
    H = np.array([r[0] for r in rows]) if rows else np.zeros(0)
    print("A CROSSINGS (centre lines cross, no junction joins them within 60 m): %d" % len(rows))
    print("   flat <0.5 m: %d   stacked 0.5-3 m: %d   too low 3-4.5 m: %d   clear flyover >4.5 m: %d   (%d more are part of a junction cluster)" % (
        (H < 0.5).sum(), ((H >= 0.5) & (H < 3)).sum(), ((H >= 3) & (H < 4.5)).sum(), (H >= 4.5).sum(), linked))
    f = lambda r: "%s x %s, %.0f deg" % (TYPE[g["e_type"][r[5]]], TYPE[g["e_type"][r[6]]], r[4])
    for title, sel in (("stacked 0.5-4.5 m", [r for r in rows if 0.5 <= r[0] < 4.5]), ("flat, highway involved", [r for r in rows if r[0] < 0.5 and 0 in (g["e_type"][r[5]], g["e_type"][r[6]])]), ("flat, other", [r for r in rows if r[0] < 0.5 and 0 not in (g["e_type"][r[5]], g["e_type"][r[6]])])):
        sel = spread(sorted(sel, key=lambda r: -r[0]), 100000, 25.0)
        print("   %s: %d places" % (title, len(sel)))
        for r in sel[:6]:
            print("     gap %.2f m  --spawn=%.0f,%.0f  y %.0f  %s" % (r[0], r[1], r[2], r[3], f(r)))


def takeoff(g):
    """Rolls a point along each road at speed v; counts places where the road falls away more than the suspension
    can follow (0.12 m) for more than 0.15 s."""
    p, start = g["pts"], g["start"]
    print("B TAKE-OFF (road falls >12 cm below a car's ballistic path for >0.15 s)")
    for t, speeds in ((0, (150, 200, 250, 300)), (1, (100, 140)), (4, (80,)), (3, (60, 80)), (2, (60, 80)), (5, (60, 80))):
        es = np.where(g["e_type"] == t)[0]
        if not len(es):
            continue
        out = []
        for v in speeds:
            vs = v / 3.6
            places = []
            for e in es:
                q = p[start[e]:start[e + 1]]
                if len(q) < 6:
                    continue
                s = np.concatenate([[0], np.cumsum(np.hypot(np.diff(q[:, 0]), np.diff(q[:, 2])))])
                if s[-1] < 30:
                    continue
                x = np.arange(0, s[-1], 4.0)
                y = np.interp(x, s, q[:, 1])
                for yy, back in ((y, 0), (y[::-1], 1)):
                    n = len(yy)
                    k = max(2, int(math.ceil(vs * 0.6 / 4.0)))
                    if n < 6:
                        continue
                    sl = np.zeros(n)
                    sl[2:] = (yy[2:] - yy[:-2]) / 8.0  # slope over the last 8 m: what the body is doing
                    dist = np.arange(1, k + 1) * 4.0
                    for i in range(2, n - 2):
                        kk = min(k, n - 1 - i)
                        path = yy[i] + sl[i] * dist[:kk] - 9.81 * dist[:kk] ** 2 / (2 * vs * vs)
                        gap = path - yy[i + 1:i + 1 + kk]
                        if (gap > 0.12).sum() * 4.0 / vs > 0.15:
                            j = i if not back else n - 1 - i
                            xx = np.interp(x[j], s, q[:, 0])
                            zz = np.interp(x[j], s, q[:, 2])
                            places.append((float(gap.max()), xx, zz, float(yy[i]), "%s edge %d" % (TYPE[t], e)))
            places.sort(key=lambda r: -r[0])
            u = spread(places, 100000, 80.0)
            out.append((v, u))
        print("   %-8s " % TYPE[t] + "   ".join("%d km/h: %d places" % (v, len(u)) for v, u in out))
        v, u = out[-1] if t else out[2]
        for r in spread(u, 4, 400.0):
            print("       %.2f m of air at %d km/h  --spawn=%.0f,%.0f  %s" % (r[0], v, r[1], r[2], r[4]))


def water(g):
    """Water polygons against the ground that is drawn now (Terrain3D): where the ground stands over the water line the
    water cannot be seen."""
    G, o, n = g["ground"], g["origin"], g["gn"]
    polys = [(0.0, s) for s in g["meta"].get("sea", [])] + [(float(w["y"]), w["poly"]) for w in g["meta"].get("water", [])]
    if not polys:
        print("C WATER: this map has no water at all")
        return
    tot = dry = 0
    rows = []
    for y, poly in polys:
        P = np.asarray(poly, dtype=float)
        i0 = max(int(math.ceil((P[:, 0].min() - o) / SPACING)), 0)
        i1 = min(int((P[:, 0].max() - o) / SPACING), n - 1)
        j0 = max(int(math.ceil((P[:, 1].min() - o) / SPACING)), 0)
        j1 = min(int((P[:, 1].max() - o) / SPACING), n - 1)
        if i1 < i0 or j1 < j0:
            rows.append((0, 0, P[:, 0].mean(), P[:, 1].mean(), y))
            continue
        xs = o + np.arange(i0, i1 + 1) * SPACING
        c = d = 0
        x1, z1 = P[:, 0], P[:, 1]
        x2, z2 = np.roll(x1, -1), np.roll(z1, -1)
        for j in range(j0, j1 + 1):
            z = o + j * SPACING
            k = ((z1 <= z) & (z2 > z)) | ((z2 <= z) & (z1 > z))
            if not k.any():
                continue
            cr = np.sort(x1[k] + (z - z1[k]) / (z2[k] - z1[k]) * (x2[k] - x1[k]))
            ins = (np.searchsorted(cr, xs) % 2) == 1
            c += ins.sum()
            d += (ins & (G[j, i0:i1 + 1] > y)).sum()
        tot += c
        dry += d
        rows.append((c, d, P[:, 0].mean(), P[:, 1].mean(), y))
    a = SPACING * SPACING / 1e6
    print("C WATER: %d bodies, %.1f km2; ground stands above the water line on %.1f km2 (%.1f %%)" % (len(polys), tot * a, dry * a, 100 * dry / max(tot, 1)))
    small = [r for r in rows if r[0] > 0]
    hid = [r for r in small if r[1] / r[0] > 0.9]
    half = [r for r in small if 0.3 < r[1] / r[0] <= 0.9]
    print("   bodies completely hidden under ground: %d; partly hidden (30-90 %%): %d; of %d that cover at least one ground point" % (len(hid), len(half), len(small)))
    for r in sorted(hid + half, key=lambda r: -r[1])[:6]:
        print("     hidden %.2f of %.2f km2 around x %.0f z %.0f (water level %.1f)" % (r[1] * a, r[0] * a, r[2], r[3], r[4]))


def biomes(g, m):
    W = np.fromfile("data/world/%s/weights.bin" % {"triland": "baked"}.get(m, m), dtype="u1").reshape(6, -1) / 255.0
    names = ["city", "forest", "desert", "mountain", "hills", "coast"]
    n = int(round(math.sqrt(W.shape[1])))
    T = np.fromfile("data/world/%s/terrain.bin" % {"triland": "baked"}.get(m, m), dtype="<f4").reshape(n, n)
    land = (T > 0.5).ravel()
    dom = np.argmax(np.vstack([W, np.maximum(1 - W.sum(0), 0)[None]]), axis=0)
    print("D BIOMES on land: " + ", ".join("%s %.0f %%" % (k, 100 * (dom[land] == i).mean()) for i, k in enumerate(names + ["plain country"])))
    print("   ground texture the game uses for ALL of it: %s + rock on slopes" % ("sand" if m == "cruise" else "leafy grass"))
    r = np.zeros((n, n))
    for dz in (-4, 4):
        r = np.maximum(r, np.abs(np.roll(T, dz, 0) - T))
        r = np.maximum(r, np.abs(np.roll(T, dz, 1) - T))
    fl = (r < 2.0).ravel() & land
    print("   land that is dead flat (under 2 m of height change across 512 m): %.0f %%" % (100 * fl.sum() / max(land.sum(), 1)))


if __name__ == "__main__":
    for mm in sys.argv[2:]:
        G_ = load(sys.argv[1], mm)
        print("\n######## %s" % mm.upper())
        crossings(G_, mm)
        water(G_)
        biomes(G_, mm)
        takeoff(G_)
        sys.stdout.flush()
