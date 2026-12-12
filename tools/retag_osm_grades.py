"""Grade-separate stacked crossings on the cruise network (no terrain rebake).

The cruise bake dropped OSM bridge/tunnel tags, so roads that cross in XZ at nearly the same height are drawn as two
decks in one place. For every centreline crossing (heading difference > 25 deg, |dY| < 3 m, no shared node within
JUNCTION_R) the higher-class road is lifted to GAP m over the lower one: a plateau of PLATEAU m either side, cosine
approaches of RAMP m. The lift spreads through the upper road's edges near the crossing (never the lower road's).
Short lifted edges become kind=bridge / elevated=true so the mesher builds a deck, girders and piers.
Writes only y of pts / node p, kind and elevated. XZ untouched. Re-running finds nothing new (crossings are then
> 3 m apart).

Usage: python tools/retag_osm_grades.py [data/world/cruise/network.json]
"""
import json
import math
import sys
from collections import defaultdict

GAP = 6.5
CLEAR_MIN = 5.5
LEVEL_DY = 2.5  # unliftable crossings closer than this become one at-grade crossing
LEVEL_R = 45.0  # crossings closer than this vertically are re-lifted to GAP (a car + deck needs ~5 m)
PLATEAU = 20.0
RAMP = 100.0
JUNCTION_R = 30.0
CELL = 32.0
BRIDGE_MAX_LEN = 250.0
RANK = {"highway": 5, "ramp": 4, "country": 3, "rural": 2, "mountain": 1, "city": 0}


def seg_cross(p, q, r, s):
    """t, u of the proper XZ intersection of p-q and r-s, else None."""
    d1x, d1z = q[0] - p[0], q[2] - p[2]
    d2x, d2z = s[0] - r[0], s[2] - r[2]
    den = d1x * d2z - d1z * d2x
    if abs(den) < 1e-9:
        return None
    ex, ez = r[0] - p[0], r[2] - p[2]
    t = (ex * d2z - ez * d2x) / den
    u = (ex * d1z - ez * d1x) / den
    if 0.0 <= t <= 1.0 and 0.0 <= u <= 1.0:
        return t, u, d1x, d1z, d2x, d2z
    return None


def lift(d):
    if d <= PLATEAU:
        return 1.0
    if d >= PLATEAU + RAMP:
        return 0.0
    return 0.5 + 0.5 * math.cos(math.pi * (d - PLATEAU) / RAMP)


def chain(e0, P, edges, nodes, node_edges, reach):
    """Edges reachable from e0 through nodes within reach (XZ) of P."""
    out = {e0}
    todo = [e0]
    while todo:
        e = todo.pop()
        for n in (edges[e]["a"], edges[e]["b"]):
            p = nodes[n]["p"]
            if math.hypot(p[0] - P[0], p[2] - P[1]) > reach:
                continue
            for o in node_edges[n]:
                if o not in out:
                    out.add(o)
                    todo.append(o)
    return out


def edge_len(e):
    pts = e["pts"]
    return sum(math.hypot(b[0] - a[0], b[2] - a[2]) for a, b in zip(pts, pts[1:]))


def main(path):
    net = json.load(open(path))
    nodes, edges = net["nodes"], net["edges"]
    node_edges = defaultdict(list)
    for i, e in enumerate(edges):
        node_edges[e["a"]].append(i)
        node_edges[e["b"]].append(i)
    grid = defaultdict(list)
    for ei, e in enumerate(edges):
        pts = e["pts"]
        for si in range(len(pts) - 1):
            a, b = pts[si], pts[si + 1]
            for gx in range(math.floor(min(a[0], b[0]) / CELL), math.floor(max(a[0], b[0]) / CELL) + 1):
                for gz in range(math.floor(min(a[2], b[2]) / CELL), math.floor(max(a[2], b[2]) / CELL) + 1):
                    grid[(gx, gz)].append((ei, si))
    cos25 = math.cos(math.radians(25.0))
    crossings = {}
    for segs in grid.values():
        for x in range(len(segs)):
            ea, sa = segs[x]
            for y in range(x + 1, len(segs)):
                eb, sb = segs[y]
                if ea == eb or (min(ea, eb), max(ea, eb)) in crossings:
                    continue
                A, B = edges[ea], edges[eb]
                pa, qa = A["pts"][sa], A["pts"][sa + 1]
                pb, qb = B["pts"][sb], B["pts"][sb + 1]
                c = seg_cross(pa, qa, pb, qb)
                if c is None:
                    continue
                t, u, d1x, d1z, d2x, d2z = c
                if abs(d1x * d2x + d1z * d2z) / max(math.hypot(d1x, d1z) * math.hypot(d2x, d2z), 1e-9) > cos25:
                    continue  # parallel: dual carriageway / merge, not a crossing
                ya = pa[1] + (qa[1] - pa[1]) * t
                yb = pb[1] + (qb[1] - pb[1]) * u
                if abs(ya - yb) >= CLEAR_MIN:
                    continue
                P = (pa[0] + d1x * t, pa[2] + d1z * t)
                shared = {A["a"], A["b"]} & {B["a"], B["b"]}
                if any(math.hypot(nodes[n]["p"][0] - P[0], nodes[n]["p"][2] - P[1]) < JUNCTION_R for n in shared):
                    continue  # at-grade junction: the mesher's pad handles it
                ka = (RANK.get(A["type"], 0), ya)
                kb = (RANK.get(B["type"], 0), yb)
                up, lo, y_up, y_lo = (ea, eb, ya, yb) if ka >= kb else (eb, ea, yb, ya)
                crossings[(min(ea, eb), max(ea, eb))] = (up, lo, P, y_lo + GAP - y_up)
    # Per-point lift = max over crossings (two lower carriageways under one deck do not stack).
    reach = PLATEAU + RAMP
    lift_pt = defaultdict(float)  # (edge, i) -> m
    lift_node = defaultdict(float)
    raised_edges = defaultdict(float)
    for up, lo, P, h in crossings.values():
        down = chain(lo, P, edges, nodes, node_edges, reach)
        for e in chain(up, P, edges, nodes, node_edges, reach) - down:
            for i, p in enumerate(edges[e]["pts"]):
                dz = h * lift(math.hypot(p[0] - P[0], p[2] - P[1]))
                if dz > lift_pt[(e, i)]:
                    lift_pt[(e, i)] = dz
                    raised_edges[e] = max(raised_edges[e], dz)
            for n in (edges[e]["a"], edges[e]["b"]):
                p = nodes[n]["p"]
                lift_node[n] = max(lift_node[n], h * lift(math.hypot(p[0] - P[0], p[2] - P[1])))
    for (e, i), dz in lift_pt.items():
        edges[e]["pts"][i][1] = round(edges[e]["pts"][i][1] + dz, 2)
    for n, dz in lift_node.items():
        nodes[n]["p"][1] = round(nodes[n]["p"][1] + dz, 2)
    bridges = 0
    for e, dz in raised_edges.items():
        if dz >= 3.0 and edge_len(edges[e]) <= BRIDGE_MAX_LEN and edges[e]["kind"] == "road":
            edges[e]["kind"] = "bridge"
            edges[e]["elevated"] = True
            bridges += 1
    leveled = level_crossings(nodes, edges, grid)
    with open(path, "w") as f:
        json.dump(net, f, separators=(",", ":"))
    print("RETAG crossings %d lifted_edges %d bridge_edges %d leveled %d" % (len(crossings), len(raised_edges), bridges, leveled))


def level_crossings(nodes, edges, grid):
    """Crossings still within LEVEL_DY after lifting (no lift possible: a ramp joins the two roads nearby) become one
    flat at-grade crossing: both edges blend to the mean height at P, the blend ending before either end node."""
    done = set()
    count = 0
    for segs in grid.values():
        for x in range(len(segs)):
            ea, sa = segs[x]
            for y in range(x + 1, len(segs)):
                eb, sb = segs[y]
                if ea == eb or (min(ea, eb), max(ea, eb)) in done:
                    continue
                A, B = edges[ea], edges[eb]
                if A["kind"] != "road" or B["kind"] != "road" or {A["a"], A["b"]} & {B["a"], B["b"]}:
                    continue
                pa, qa = A["pts"][sa], A["pts"][sa + 1]
                pb, qb = B["pts"][sb], B["pts"][sb + 1]
                c = seg_cross(pa, qa, pb, qb)
                if c is None:
                    continue
                t, u, d1x, d1z, d2x, d2z = c
                ya = pa[1] + (qa[1] - pa[1]) * t
                yb = pb[1] + (qb[1] - pb[1]) * u
                if not 0.15 < abs(ya - yb) < LEVEL_DY:
                    continue
                P = (pa[0] + d1x * t, pa[2] + d1z * t)
                ym = 0.5 * (ya + yb)
                ok = True
                plan = []
                for e, y0 in ((ea, ya), (eb, yb)):
                    ends = min(math.hypot(nodes[n]["p"][0] - P[0], nodes[n]["p"][2] - P[1]) for n in (edges[e]["a"], edges[e]["b"]))
                    r = min(LEVEL_R, ends * 0.9)
                    if r < 8.0:
                        ok = False
                        break
                    plan.append((e, ym - y0, r))
                if not ok:
                    continue
                done.add((min(ea, eb), max(ea, eb)))
                for e, dy, r in plan:
                    for p in edges[e]["pts"]:
                        dd = math.hypot(p[0] - P[0], p[2] - P[1])
                        if dd < r:
                            w = 1.0 if dd < 3.0 else 0.5 + 0.5 * math.cos(math.pi * (dd - 3.0) / (r - 3.0))
                            p[1] = round(p[1] + dy * w, 2)
                count += 1
    return count


def _self_check():
    assert lift(0.0) == 1.0 and lift(PLATEAU + RAMP) == 0.0 and 0.49 < lift(PLATEAU + RAMP / 2) < 0.51
    assert seg_cross([0, 0, 0], [10, 0, 0], [5, 0, -5], [5, 0, 5])[:2] == (0.5, 0.5)
    assert seg_cross([0, 0, 0], [10, 0, 0], [0, 0, 1], [10, 0, 1]) is None


if __name__ == "__main__":
    _self_check()
    main(sys.argv[1] if len(sys.argv) > 1 else "data/world/cruise/network.json")
