#!/usr/bin/env python3
"""Validate a BAKED map folder (network.json + terrain.bin + meta.json).

Usage: python tools/validate_baked_map.py [map_dir]      (default data/world/lofoten)

Checks (see report for counts + worst examples):
  1 structure   2 endpoint match   3 connectivity   4 grade   5 kinks
  6 road vs terrain   7 spawn   8 duplicate edges   9 land coverage

Exit code: 1 if checks 1/2/7 fail (FAIL), else 0 (PASS or WARN).
Only reads files; never modifies anything.
"""
import json
import math
import os
import sys

import numpy as np

try:
    from scipy.spatial import cKDTree as _cKDTree
except Exception:
    _cKDTree = None

N = 513
LATTICE = 64.0
ORIGIN = -16384.0
LIM = 16384.0

ROAD_GRADE = 0.12
ANY_GRADE = 0.20
KINK_DEG = 35.0
KINK_TRAVEL = 10.0
BURIED_M = 3.0
FLOAT_M = 15.0
NOFLOAT_KINDS = ("bridge", "overpass", "tunnel")
COVER_R = 2000.0
LAND_H = 0.5
SMALL_COMPONENT_EDGES = 20
WIDTH_MIN, WIDTH_MAX = 3.0, 40.0
TOPN = 10


def ename(i, e):
    return "edge %d '%s'" % (i, e.get("name", "") if isinstance(e, dict) else "")


def fmt_xyz(p):
    return "(%.1f, %.1f, %.1f)" % (p[0], p[1], p[2])


def load_terrain(path):
    a = np.fromfile(path, dtype="<f4")
    if a.size != N * N:
        raise ValueError("terrain.bin has %d floats, expected %d" % (a.size, N * N))
    return a.reshape(N, N)  # [iz, ix]


def terrain_h(T, x, z):
    fx = (np.asarray(x, dtype=np.float64) - ORIGIN) / LATTICE
    fz = (np.asarray(z, dtype=np.float64) - ORIGIN) / LATTICE
    fx = np.clip(fx, 0.0, N - 1.0)
    fz = np.clip(fz, 0.0, N - 1.0)
    ix = np.minimum(np.floor(fx).astype(int), N - 2)
    iz = np.minimum(np.floor(fz).astype(int), N - 2)
    tx = fx - ix
    tz = fz - iz
    h00 = T[iz, ix]
    h10 = T[iz, ix + 1]
    h01 = T[iz + 1, ix]
    h11 = T[iz + 1, ix + 1]
    return (h00 * (1 - tx) + h10 * tx) * (1 - tz) + (h01 * (1 - tx) + h11 * tx) * tz


def main():
    mapdir = sys.argv[1] if len(sys.argv) > 1 else "data/world/lofoten"
    print("VALIDATE_BAKED map=%s" % mapdir)
    with open(os.path.join(mapdir, "network.json"), "r", encoding="utf-8") as f:
        net = json.load(f)
    meta_path = os.path.join(mapdir, "meta.json")
    meta = None
    if os.path.exists(meta_path):
        with open(meta_path, "r", encoding="utf-8") as f:
            meta = json.load(f)
    global N, LATTICE, ORIGIN, LIM
    if isinstance(meta, dict):
        if meta.get("n") is not None:
            N = int(meta["n"])
        if meta.get("lattice") is not None:
            LATTICE = float(meta["lattice"])
        if meta.get("origin") is not None:
            ORIGIN = float(meta["origin"])
        LIM = max(abs(ORIGIN), abs(ORIGIN + (N - 1) * LATTICE))
    T = load_terrain(os.path.join(mapdir, "terrain.bin"))

    nodes = net.get("nodes", [])
    edges = net.get("edges", [])
    spawn = net.get("spawn")
    nn = len(nodes)
    total_km = 0.0
    for e in edges:
        pts = e.get("pts")
        if isinstance(pts, list) and len(pts) >= 2:
            a = np.asarray(pts, dtype=np.float64)
            if a.ndim == 2 and a.shape[1] == 3 and np.isfinite(a).all():
                total_km += float(np.hypot(np.diff(a[:, 0]), np.diff(a[:, 2])).sum()) / 1000.0
    print("nodes=%d edges=%d road_km=%.1f terrain=%dx%d lattice=%.1f origin=%.1f meta=%s" % (
        nn, len(edges), total_km, N, N, LATTICE, ORIGIN, "ok" if meta is not None else "MISSING"))

    # ---------------- Check 1: structure ----------------
    c1 = []  # (edge idx or -1, message)
    node_p = []
    for i, n in enumerate(nodes):
        try:
            p = [float(v) for v in n["p"]]
            if len(p) != 3:
                raise ValueError
        except Exception:
            c1.append((-1, "node %d: bad 'p'" % i))
            node_p.append(None)
            continue
        if any(math.isnan(v) or math.isinf(v) for v in p):
            c1.append((-1, "node %d: NaN/inf in p" % i))
        elif abs(p[0]) > LIM or abs(p[2]) > LIM:
            c1.append((-1, "node %d: outside +-%d at %s" % (i, LIM, fmt_xyz(p))))
        node_p.append(p)

    E = []  # per edge: dict(valid_pts, arr, a, b) or None
    for i, e in enumerate(edges):
        ok = True
        a, b = e.get("a"), e.get("b")
        for nm, v in (("a", a), ("b", b)):
            if not isinstance(v, int) or isinstance(v, bool) or v < 0 or v >= nn:
                c1.append((i, "%s: invalid node index %s=%r" % (ename(i, e), nm, v)))
                ok = False
        pts = e.get("pts")
        arr = None
        if not isinstance(pts, list) or len(pts) < 2:
            c1.append((i, "%s: pts has %s points (<2)" % (ename(i, e), len(pts) if isinstance(pts, list) else "no")))
            ok = False
        else:
            try:
                arr = np.array(pts, dtype=np.float64)
                if arr.ndim != 2 or arr.shape[1] != 3:
                    raise ValueError
            except Exception:
                c1.append((i, "%s: malformed pts" % ename(i, e)))
                arr = None
                ok = False
        if arr is not None:
            bad_nan = ~np.isfinite(arr).all(axis=1)
            if bad_nan.any():
                k = int(np.argmax(bad_nan))
                c1.append((i, "%s: %d NaN/inf points, first at pt %d" % (ename(i, e), int(bad_nan.sum()), k)))
                ok = False
            else:
                out = (np.abs(arr[:, 0]) > LIM) | (np.abs(arr[:, 2]) > LIM)
                if out.any():
                    k = int(np.argmax(out))
                    c1.append((i, "%s: %d points outside +-%d, first pt %d at %s" % (
                        ename(i, e), int(out.sum()), LIM, k, fmt_xyz(arr[k]))))
                    # still usable for other checks (terrain lookup clamps)
        E.append({"a": a if ok or True else None, "b": b, "arr": arr if (arr is not None and np.isfinite(arr).all()) else None,
                  "valid_nodes": isinstance(a, int) and isinstance(b, int) and 0 <= a < nn and 0 <= b < nn,
                  "e": e})

    # ---------------- Check 2: endpoint match ----------------
    c2 = []  # (dist, i, which, msg)
    for i, d in enumerate(E):
        if d["arr"] is None or not d["valid_nodes"]:
            continue
        for which, pt, nidx in (("start", d["arr"][0], d["a"]), ("end", d["arr"][-1], d["b"])):
            npnt = node_p[nidx]
            if npnt is None or not all(math.isfinite(v) for v in npnt):
                continue
            dist = float(np.linalg.norm(pt - np.array(npnt)))
            if dist > 1.0:
                c2.append((dist, i, "%s: %s pt %s vs node %d %s -> %.2f m" % (
                    ename(i, d["e"]), which, fmt_xyz(pt), nidx, fmt_xyz(npnt), dist)))
    c2.sort(reverse=True)

    # ---------------- Check 3: connectivity ----------------
    parent = list(range(nn))

    def find(x):
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    for d in E:
        if d["valid_nodes"]:
            ra, rb = find(d["a"]), find(d["b"])
            if ra != rb:
                parent[ra] = rb
    comp_edges = {}
    comp_nodes = {}
    for n in range(nn):
        comp_nodes.setdefault(find(n), []).append(n)
    for i, d in enumerate(E):
        if d["valid_nodes"]:
            comp_edges.setdefault(find(d["a"]), []).append(i)
    ncomp = len(comp_nodes)
    comp_sizes = sorted(((len(comp_edges.get(r, [])), r) for r in comp_nodes), reverse=True)
    largest_edges = comp_sizes[0][0] if comp_sizes else 0
    largest_nodes = max((len(v) for v in comp_nodes.values()), default=0)
    small = [(ne, r) for ne, r in comp_sizes if ne < SMALL_COMPONENT_EDGES and r != comp_sizes[0][1]]

    # ---------------- Check 4: grade ----------------
    g_rows = []  # (maxgrade, i, k, msg)
    n_road_over = 0
    n_any_over = 0
    degenerate = 0
    for i, d in enumerate(E):
        arr = d["arr"]
        if arr is None:
            continue
        dxz = np.hypot(np.diff(arr[:, 0]), np.diff(arr[:, 2]))
        dy = np.abs(np.diff(arr[:, 1]))
        m = dxz > 0.01
        degenerate += int((~m).sum())
        if not m.any():
            continue
        gr = np.zeros_like(dxz)
        gr[m] = dy[m] / dxz[m]
        k = int(np.argmax(gr))
        mg = float(gr[k])
        kind = d["e"].get("kind")
        if kind == "road" and mg > ROAD_GRADE:
            n_road_over += 1
        if mg > ANY_GRADE:
            n_any_over += 1
        g_rows.append((mg, i, k, "%s kind=%s type=%s: max grade %.1f%% at seg %d %s -> %s (dxz %.1f m, dy %.1f m)" % (
            ename(i, d["e"]), kind, d["e"].get("type"), mg * 100, k, fmt_xyz(arr[k]), fmt_xyz(arr[k + 1]),
            dxz[k], np.diff(arr[:, 1])[k])))
    g_rows.sort(reverse=True)

    # ---------------- Check 5: kinks ----------------
    kink_rows = []
    kink_total = 0
    for i, d in enumerate(E):
        arr = d["arr"]
        if arr is None or len(arr) < 3:
            continue
        v = np.diff(arr[:, [0, 2]], axis=0)
        L = np.hypot(v[:, 0], v[:, 1])
        v1, v2 = v[:-1], v[1:]
        L1, L2 = L[:-1], L[1:]
        ok = (L1 > 1e-6) & (L2 > 1e-6)
        cosang = np.zeros_like(L1)
        cosang[ok] = (v1[ok, 0] * v2[ok, 0] + v1[ok, 1] * v2[ok, 1]) / (L1[ok] * L2[ok])
        ang = np.degrees(np.arccos(np.clip(cosang, -1, 1)))
        kk = ok & (ang > KINK_DEG) & ((L1 + L2) < KINK_TRAVEL)
        cnt = int(kk.sum())
        if cnt:
            kink_total += cnt
            idx = np.where(kk)[0]
            w = int(idx[np.argmax(ang[idx])])
            kink_rows.append((cnt, float(ang[w]), i, "%s: %d kinks, worst %.0f deg at pt %d %s over %.1f m" % (
                ename(i, d["e"]), cnt, ang[w], w + 1, fmt_xyz(arr[w + 1]), L1[w] + L2[w])))
    kink_rows.sort(key=lambda r: (r[0], r[1]), reverse=True)

    # ---------------- Check 6: road vs terrain ----------------
    buried = []   # (depth, i, msg)
    floating = []
    n_buried_pts = n_float_pts = 0
    n_tunnel_skip = 0
    for i, d in enumerate(E):
        arr = d["arr"]
        if arr is None:
            continue
        e = d["e"]
        kind = e.get("kind")
        th = terrain_h(T, arr[:, 0], arr[:, 2])
        diff = arr[:, 1] - th
        if kind == "tunnel":
            n_tunnel_skip += 1
        else:
            bm = diff < -BURIED_M
            if bm.any():
                n_buried_pts += int(bm.sum())
                k = int(np.argmin(diff))
                buried.append((float(-diff[k]), i, "%s kind=%s: %d buried pts, worst %.1f m below terrain at pt %d %s (terrain y %.1f)" % (
                    ename(i, e), kind, int(bm.sum()), -diff[k], k, fmt_xyz(arr[k]), th[k])))
        exempt = bool(e.get("elevated")) or kind in NOFLOAT_KINDS
        if kind == "road" and not exempt:
            fm = diff > FLOAT_M
            if fm.any():
                n_float_pts += int(fm.sum())
                k = int(np.argmax(diff))
                floating.append((float(diff[k]), i, "%s: %d floating pts, worst %.1f m above terrain at pt %d %s (terrain y %.1f)" % (
                    ename(i, e), int(fm.sum()), diff[k], k, fmt_xyz(arr[k]), th[k])))
    buried.sort(reverse=True)
    floating.sort(reverse=True)

    # ---------------- Check 7: spawn ----------------
    c7 = []
    sp_desc = "none"
    if not isinstance(spawn, dict):
        c7.append("no spawn object")
    else:
        se = spawn.get("edge")
        ss = spawn.get("s")
        sd = spawn.get("dir")
        if not isinstance(se, int) or isinstance(se, bool) or se < 0 or se >= len(E):
            c7.append("spawn.edge %r invalid (0..%d)" % (se, len(E) - 1))
        else:
            d = E[se]
            e = d["e"]
            arr = d["arr"]
            if arr is None:
                c7.append("spawn edge %d has invalid geometry" % se)
            else:
                seg = np.linalg.norm(np.diff(arr, axis=0), axis=1)
                total = float(seg.sum())
                if not isinstance(ss, (int, float)) or isinstance(ss, bool) or not math.isfinite(ss) or ss < 0 or ss > total:
                    c7.append("spawn.s %r outside edge length 0..%.1f" % (ss, total))
                else:
                    cum = np.concatenate([[0.0], np.cumsum(seg)])
                    k = int(min(np.searchsorted(cum, ss, side="right") - 1, len(seg) - 1))
                    t = (ss - cum[k]) / seg[k] if seg[k] > 0 else 0.0
                    pt = arr[k] + (arr[k + 1] - arr[k]) * t
                    th = float(terrain_h(T, pt[0], pt[2]))
                    sp_desc = "edge %d '%s' kind=%s type=%s width=%s s=%.1f/%.1f dir=%s at %s terrain=%.1f" % (
                        se, e.get("name", ""), e.get("kind"), e.get("type"), e.get("width"), ss, total, sd, fmt_xyz(pt), th)
                    if e.get("kind") != "road":
                        c7.append("spawn edge kind is %r, not 'road'" % e.get("kind"))
                    w = e.get("width")
                    if not isinstance(w, (int, float)) or isinstance(w, bool) or not (WIDTH_MIN <= w <= WIDTH_MAX):
                        c7.append("spawn edge width %r not in [%.0f, %.0f] m" % (w, WIDTH_MIN, WIDTH_MAX))
                    if sd not in (1, -1):
                        c7.append("spawn.dir %r not +-1" % (sd,))
                    if abs(pt[1] - th) > 10:
                        c7.append("spawn point y %.1f is %.1f m from terrain %.1f" % (pt[1], pt[1] - th, th))

    # ---------------- Check 8: duplicates ----------------
    pair_map = {}
    pts_map = {}
    for i, d in enumerate(E):
        if d["valid_nodes"]:
            key = (min(d["a"], d["b"]), max(d["a"], d["b"]))
            pair_map.setdefault(key, []).append(i)
        if d["arr"] is not None:
            f = tuple(np.round(d["arr"], 2).ravel().tolist())
            r = tuple(np.round(d["arr"][::-1], 2).ravel().tolist())
            pts_map.setdefault(min(f, r), []).append(i)
    dup_pairs = [(k, v) for k, v in pair_map.items() if len(v) > 1]
    dup_pts = [(k, v) for k, v in pts_map.items() if len(v) > 1]
    dup_pairs.sort(key=lambda kv: -len(kv[1]))
    dup_pts.sort(key=lambda kv: -len(kv[1]))
    loops = [i for i, d in enumerate(E) if d["valid_nodes"] and d["a"] == d["b"]]

    # ---------------- Check 9: coverage ----------------
    land = T > LAND_H
    nland = int(land.sum())
    xs = ORIGIN + LATTICE * np.arange(N)
    gx, gz = np.meshgrid(xs, xs)  # [iz, ix]
    npos = np.array([[p[0], p[2]] for p in node_p if p is not None and all(math.isfinite(v) for v in p)], dtype=np.float64)
    dmin = np.full((N, N), np.inf)
    if len(npos):
        if _cKDTree is not None:
            tree = _cKDTree(npos)
            pts_grid = np.column_stack([gx.ravel(), gz.ravel()])
            dists, _ = tree.query(pts_grid, workers=1)
            dmin = dists.reshape(N, N)
        else:
            row_step = max(1, min(32, int(2000000 // max(N * len(npos), 1))))
            for r0 in range(0, N, row_step):
                sl = slice(r0, min(N, r0 + row_step))
                px = gx[sl].reshape(-1, 1)
                pz = gz[sl].reshape(-1, 1)
                dd = (px - npos[:, 0][None, :]) ** 2 + (pz - npos[:, 1][None, :]) ** 2
                dmin[sl] = np.sqrt(dd.min(axis=1)).reshape(-1, N)
    covered = land & (dmin <= COVER_R)
    uncovered = land & ~covered
    frac = float(covered.sum()) / nland if nland else float("nan")
    # label uncovered regions (4-connectivity)
    lab = np.zeros((N, N), dtype=np.int32)
    regions = []
    ys, xs_i = np.nonzero(uncovered)
    for z0, x0 in zip(ys.tolist(), xs_i.tolist()):
        if lab[z0, x0]:
            continue
        rid = len(regions) + 1
        stack = [(z0, x0)]
        lab[z0, x0] = rid
        cells = []
        while stack:
            z, x = stack.pop()
            cells.append((z, x))
            for dz, dx in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                zz, xx = z + dz, x + dx
                if 0 <= zz < N and 0 <= xx < N and uncovered[zz, xx] and not lab[zz, xx]:
                    lab[zz, xx] = rid
                    stack.append((zz, xx))
        c = np.array(cells)
        regions.append((len(cells), ORIGIN + LATTICE * c[:, 1].mean(), ORIGIN + LATTICE * c[:, 0].mean()))
    regions.sort(reverse=True)

    # =============== REPORT ===============
    def section(title):
        print()
        print("== %s ==" % title)

    section("1 STRUCTURE")
    print("failures: %d" % len(c1))
    for _, m in c1[:TOPN]:
        print("  " + m)
    section("2 ENDPOINT MATCH (>1 m from node)")
    print("failures: %d of %d edges" % (len(c2), len(E)))
    for dist, i, m in c2[:TOPN]:
        print("  " + m)
    section("3 CONNECTIVITY")
    print("components: %d  largest: %d edges / %d nodes  small(<%d edges): %d" % (
        ncomp, largest_edges, largest_nodes, SMALL_COMPONENT_EDGES, len(small)))
    for ne, r in small[:25]:
        names = sorted({str(E[i]["e"].get("name", "")) or "(unnamed)" for i in comp_edges.get(r, [])})
        nodes_l = comp_nodes[r]
        p0 = node_p[nodes_l[0]]
        print("  %d edge(s), %d node(s) near %s: %s" % (ne, len(nodes_l), fmt_xyz(p0) if p0 else "?", ", ".join(names)))
    if len(small) > 25:
        print("  ... %d more small components" % (len(small) - 25))
    section("4 GRADE")
    print("edges with grade >%.0f%% on kind 'road': %d   edges with grade >%.0f%% anywhere: %d   (zero-length segs skipped: %d)" % (
        ROAD_GRADE * 100, n_road_over, ANY_GRADE * 100, n_any_over, degenerate))
    print("worst %d edges by max grade:" % TOPN)
    for mg, i, k, m in g_rows[:TOPN]:
        print("  " + m)
    section("5 SHARP KINKS (>%.0f deg over <%.0f m of travel)" % (KINK_DEG, KINK_TRAVEL))
    print("total kinks: %d in %d edges" % (kink_total, len(kink_rows)))
    for cnt, a, i, m in kink_rows[:TOPN]:
        print("  " + m)
    section("6 ROAD VS TERRAIN")
    print("buried (>%.0f m below terrain, tunnels exempt): %d pts in %d edges" % (BURIED_M, n_buried_pts, len(buried)))
    for dep, i, m in buried[:TOPN]:
        print("  " + m)
    print("floating (>%.0f m above terrain on kind 'road', not elevated/bridge/overpass/tunnel): %d pts in %d edges" % (
        FLOAT_M, n_float_pts, len(floating)))
    for hh, i, m in floating[:TOPN]:
        print("  " + m)
    section("7 SPAWN")
    print("spawn: %s" % sp_desc)
    print("failures: %d" % len(c7))
    for m in c7:
        print("  " + m)
    section("8 DUPLICATE EDGES")
    print("same (a,b) pair: %d groups   identical pts: %d groups   self-loops (a==b): %d" % (
        len(dup_pairs), len(dup_pts), len(loops)))
    for k, v in dup_pairs[:TOPN]:
        print("  pair nodes %s: %s" % (k, ", ".join(ename(i, E[i]["e"]) for i in v)))
    for k, v in dup_pts[:TOPN]:
        print("  identical pts: %s" % ", ".join(ename(i, E[i]["e"]) for i in v))
    section("9 COVERAGE (land >%.1f m within %.0f km of a road node)" % (LAND_H, COVER_R / 1000))
    print("land cells: %d  covered: %d  fraction: %.1f%%  uncovered regions: %d" % (
        nland, int(covered.sum()), frac * 100, len(regions)))
    for cnt, cx, cz in regions[:5]:
        print("  uncovered land %.1f km2 (%d cells), centre x=%.0f z=%.0f" % (cnt * LATTICE * LATTICE / 1e6, cnt, cx, cz))

    # =============== SUMMARY ===============
    n_c1, n_c2, n_c7 = len(c1), len(c2), len(c7)
    print()
    print("==== SUMMARY (%s) ====" % mapdir)
    print("1 structure      : %d failures" % n_c1)
    print("2 endpoints      : %d failures" % n_c2)
    print("3 connectivity   : %d components, largest %d edges, %d isolated pieces (<%d edges)" % (
        ncomp, largest_edges, len(small), SMALL_COMPONENT_EDGES))
    print("4 grade          : %d road edges >%.0f%%, %d edges >%.0f%%" % (
        n_road_over, ROAD_GRADE * 100, n_any_over, ANY_GRADE * 100))
    print("5 kinks          : %d kinks in %d edges" % (kink_total, len(kink_rows)))
    print("6 terrain        : %d buried edges (%d pts), %d floating edges (%d pts)" % (
        len(buried), n_buried_pts, len(floating), n_float_pts))
    print("7 spawn          : %d failures" % n_c7)
    print("8 duplicates     : %d pair groups, %d identical-pts groups" % (len(dup_pairs), len(dup_pts)))
    print("9 coverage       : %.1f%% of land within %.0f km; %d uncovered regions" % (frac * 100, COVER_R / 1000, len(regions)))

    hard = n_c1 + n_c2 + n_c7
    warn_parts = []
    if n_any_over:
        warn_parts.append("grade>20%%: %d" % n_any_over)
    if buried:
        warn_parts.append("buried: %d" % len(buried))
    if hard:
        print("VALIDATE_BAKED FAIL %d (structure: %d, endpoints: %d, spawn: %d)%s" % (
            hard, n_c1, n_c2, n_c7, ("; also " + ", ".join(warn_parts)) if warn_parts else ""))
        return 1
    if warn_parts:
        print("VALIDATE_BAKED WARN %d (%s)" % (n_any_over + len(buried), ", ".join(warn_parts)))
        return 0
    print("VALIDATE_BAKED PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
