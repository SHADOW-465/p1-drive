#!/usr/bin/env python3
"""Measure candidate 64 km and 80 km windows from Geofabrik OSM PBF extracts (cached in data/world/osm_cache_cruise/pbf/).

Prints for each candidate:
  id, size_km, S, W, N, E, total_km, motorway_trunk_km, longest_straight_km, straights_ge3km_sum, ways, est_edges
"""
import math
import sys
import time
from collections import defaultdict
from pathlib import Path

import osmium

ROOT = Path(__file__).resolve().parent.parent
PBF_DIR = ROOT / "data" / "world" / "osm_cache_cruise" / "pbf"

HIGHWAYS = {
    "motorway", "trunk", "primary", "secondary", "tertiary",
    "unclassified", "living_street", "residential",
    "motorway_link", "trunk_link", "primary_link", "secondary_link", "tertiary_link",
}

# (pbf_file, id, center_lat, center_lon, size_km, notes)
CANDIDATES = [
    # UAE / Oman (gcc-states-latest.osm.pbf)
    ("gcc-states-latest.osm.pbf", "uae_e66_alain_64",      24.58,  55.62, 64, "UAE E66 Dubai-Al Ain desert motorway + Al Ain N"),
    ("gcc-states-latest.osm.pbf", "uae_e66_e77_80",        24.68,  55.58, 80, "UAE E66/E77/E44/E102 desert + Al Madam/Mleiha 80km"),
    ("gcc-states-latest.osm.pbf", "uae_e11_ghantoot_64",   24.75,  54.88, 64, "UAE E11/E311/E75 Abu Dhabi-Dubai coast & desert"),
    ("gcc-states-latest.osm.pbf", "uae_e11_e66_80",        24.68,  55.05, 80, "UAE E11/E311/E611/E75/E77/E66 Abu Dhabi-Dubai corridor 80km"),
    ("gcc-states-latest.osm.pbf", "uae_e22_alain_ad_64",   24.30,  55.25, 64, "UAE E22/E30 Abu Dhabi-Al Ain desert straightaway"),
    ("gcc-states-latest.osm.pbf", "uae_e22_alain_ad_80",   24.30,  55.30, 80, "UAE E22/E30 Abu Dhabi-Al Ain + dunes 80km"),
    ("gcc-states-latest.osm.pbf", "uae_e84_fujairah_64",   25.18,  55.98, 64, "UAE E84/E102/E89 Fujairah coast + Hajar mountains"),
    ("gcc-states-latest.osm.pbf", "uae_e84_fujairah_80",   25.15,  55.92, 80, "UAE E84/E102/E44 Fujairah coast + desert + Hajar mtns 80km"),
    ("gcc-states-latest.osm.pbf", "uae_rak_e311_64",       25.60,  55.85, 64, "UAE E311/E611/E11 RAK coast + Jebel Jais foothills"),
    ("gcc-states-latest.osm.pbf", "uae_ad_e11_e22_64",     24.38,  54.82, 64, "UAE E11/E22/E30/E75 Abu Dhabi east desert + coast"),
    ("gcc-states-latest.osm.pbf", "uae_ad_e11_e22_80",     24.42,  54.90, 80, "UAE E11/E22/E30/E75 Abu Dhabi-Ghantoot desert + coast 80km"),
    # Arizona (arizona-latest.osm.pbf)
    ("arizona-latest.osm.pbf",    "az_i10_i8_cg_64",       32.88, -111.75, 64, "Arizona I-10/I-8 Casa Grande Sonoran desert"),
    ("arizona-latest.osm.pbf",    "az_i10_i8_cg_80",       32.85, -111.70, 80, "Arizona I-10/I-8 Casa Grande-Eloy-Picacho 80km"),
    ("arizona-latest.osm.pbf",    "az_i10_marana_64",      32.55, -111.30, 64, "Arizona I-10 Picacho-Marana desert + mountains"),
    ("arizona-latest.osm.pbf",    "az_i40_flagstaff_80",   35.15, -111.25, 80, "Arizona I-40 Flagstaff-Winslow pines + plateau 80km"),
    ("arizona-latest.osm.pbf",    "az_i10_west_80",        33.50, -112.95, 80, "Arizona I-10 Buckeye-Tonopah Sonoran straightaway 80km"),
]


def box_for(clat: float, clon: float, size_km: float):
    # Match exact 64m lattice grid span: 64 km -> 1024*64 = 65536 m (half=32768), 80 km -> 1280*64 = 81920 m (half=40960)
    half_m = 32768.0 if size_km == 64 else 40960.0
    kx = 111320.0 * math.cos(math.radians(clat))
    kz = 110574.0
    dlat = half_m / kz
    dlon = half_m / kx
    return (
        round(clat - dlat, 4),
        round(clon - dlon, 4),
        round(clat + dlat, 4),
        round(clon + dlon, 4),
        half_m,
        kx,
        kz,
    )


def ang_diff_deg(a: float, b: float) -> float:
    return abs((b - a + 180.0) % 360.0 - 180.0)


def _resample(pts, step=100.0):
    out = [pts[0]]
    acc = 0.0
    for k in range(len(pts) - 1):
        x0, z0 = pts[k]
        x1, z1 = pts[k + 1]
        L = math.hypot(x1 - x0, z1 - z0)
        if L < 1e-6:
            continue
        d = step - acc
        while d <= L:
            t = d / L
            out.append((x0 + (x1 - x0) * t, z0 + (z1 - z0) * t))
            d += step
        acc = L - (d - step)
    if math.hypot(pts[-1][0] - out[-1][0], pts[-1][1] - out[-1][1]) > 10.0:
        out.append(pts[-1])
    return out


def straight_length_km(pts, max_deg=8.0):
    """Longest continuous sub-run along polyline where total heading spread <= max_deg (after 100m resample)."""
    r = _resample(pts, 100.0)
    if len(r) < 2:
        return 0.0
    lens = []
    angs = []
    for k in range(len(r) - 1):
        dx = r[k + 1][0] - r[k][0]
        dz = r[k + 1][1] - r[k][1]
        L = math.hypot(dx, dz)
        if L < 1.0:
            continue
        lens.append(L)
        angs.append(math.degrees(math.atan2(dz, dx)))
    if not lens:
        return 0.0
    unw = [angs[0]]
    for k in range(1, len(angs)):
        d = (angs[k] - unw[-1] + 180.0) % 360.0 - 180.0
        unw.append(unw[-1] + d)
    pref = [0.0]
    for L in lens:
        pref.append(pref[-1] + L)
    best = 0.0
    i = 0
    for j in range(len(lens)):
        while i <= j:
            sub = unw[i:j + 1]
            if max(sub) - min(sub) <= max_deg:
                break
            i += 1
        cur = pref[j + 1] - pref[i]
        if cur > best:
            best = cur
    return best / 1000.0


def chain_and_score_straights(mt_ways):
    """Chain connected motorway/trunk runs across continuation nodes (matching heading < 15 deg)."""
    def quant(p):
        return (round(p[0] / 3.0), round(p[1] / 3.0))

    adj = defaultdict(list)
    for idx, (pts, _nm) in enumerate(mt_ways):
        adj[quant(pts[0])].append((idx, 0))
        adj[quant(pts[-1])].append((idx, -1))

    used = set()
    chains = []
    for idx in range(len(mt_ways)):
        if idx in used:
            continue
        used.add(idx)
        chain = list(mt_ways[idx][0])
        name = mt_ways[idx][1]
        for forward in (True, False):
            while True:
                tip = chain[-1] if forward else chain[0]
                if forward:
                    ref_pt = chain[max(0, len(chain) - 3)]
                    h_out = math.degrees(math.atan2(tip[1] - ref_pt[1], tip[0] - ref_pt[0]))
                else:
                    ref_pt = chain[min(len(chain) - 1, 2)]
                    h_out = math.degrees(math.atan2(tip[1] - ref_pt[1], tip[0] - ref_pt[0]))
                best_cand = None
                q = quant(tip)
                for dq0 in (-1, 0, 1):
                    for dq1 in (-1, 0, 1):
                        for wi, ei in adj.get((q[0] + dq0, q[1] + dq1), ()):
                            if wi in used:
                                continue
                            wpts = mt_ways[wi][0]
                            ep = wpts[0] if ei == 0 else wpts[-1]
                            if math.hypot(ep[0] - tip[0], ep[1] - tip[1]) > 5.0:
                                continue
                            nxt = wpts[min(len(wpts) - 1, 2)] if ei == 0 else wpts[max(0, len(wpts) - 3)]
                            h_in = math.degrees(math.atan2(nxt[1] - ep[1], nxt[0] - ep[0]))
                            diff = ang_diff_deg(h_out, h_in)
                            if diff < 16.0 and (best_cand is None or diff < best_cand[0]):
                                best_cand = (diff, wi, ei)
                if best_cand is None:
                    break
                _, wi, ei = best_cand
                used.add(wi)
                wpts = mt_ways[wi][0]
                if forward:
                    add = wpts[1:] if ei == 0 else wpts[-2::-1]
                    chain.extend(add)
                else:
                    add = wpts[1:][::-1] if ei == 0 else wpts[:-1]
                    chain = add + chain
                if not name and mt_ways[wi][1]:
                    name = mt_ways[wi][1]
        chains.append((chain, name))

    scored = sorted(((straight_length_km(ch, 8.0), nm) for ch, nm in chains), key=lambda x: x[0], reverse=True)
    longest = scored[0][0] if scored else 0.0
    longest_name = scored[0][1] if scored else ""
    ge3_sum = sum(st for st, _ in scored if st >= 3.0)
    top3 = ", ".join(f"{st:.1f}({nm or '?'})" for st, nm in scored[:3])
    return longest, longest_name, ge3_sum, top3


def scan_pbf(pbf_path: Path, cands):
    """Single-pass scan of a PBF for all candidate windows in cands."""
    # Precompute window metadata
    wins = []
    for _pbf, cid, clat, clon, size_km, notes in cands:
        s, w, n, e, half_m, kx, kz = box_for(clat, clon, size_km)
        wins.append({
            "id": cid, "clat": clat, "clon": clon, "size_km": size_km, "notes": notes,
            "S": s, "W": w, "N": n, "E": e, "half_m": half_m, "kx": kx, "kz": kz,
            "total_m": 0.0, "mt_m": 0.0, "major_m": 0.0, "n_ways": 0, "n_mt_ways": 0,
            "mt_ways": [],
        })
    # Overall union bbox to fast-reject ways outside all candidates
    uS = min(w["S"] for w in wins) - 0.05
    uW = min(w["W"] for w in wins) - 0.05
    uN = max(w["N"] for w in wins) + 0.05
    uE = max(w["E"] for w in wins) + 0.05

    class Handler(osmium.SimpleHandler):
        def way(self, w):
            hw = w.tags.get("highway")
            if hw not in HIGHWAYS:
                return
            if len(w.nodes) < 2:
                return
            # Quick check first node roughly in union bbox
            try:
                pts_ll = [(nd.lat, nd.lon) for nd in w.nodes if nd.location.valid()]
            except Exception:
                return
            if len(pts_ll) < 2:
                return
            lats = [p[0] for p in pts_ll]
            lons = [p[1] for p in pts_ll]
            if max(lats) < uS or min(lats) > uN or max(lons) < uW or min(lons) > uE:
                return
            name = w.tags.get("ref") or w.tags.get("name") or ""
            is_mt = hw in ("motorway", "trunk")
            is_major = hw in ("motorway", "trunk", "primary", "secondary", "tertiary",
                              "motorway_link", "trunk_link", "primary_link", "secondary_link", "tertiary_link")
            for win in wins:
                if max(lats) < win["S"] or min(lats) > win["N"] or max(lons) < win["W"] or min(lons) > win["E"]:
                    continue
                clat, clon, kx, kz, half_m = win["clat"], win["clon"], win["kx"], win["kz"], win["half_m"]
                pts = [((lon - clon) * kx, -(lat - clat) * kz) for lat, lon in pts_ll]
                wlen = 0.0
                any_in = False
                for k in range(len(pts) - 1):
                    x0, z0 = pts[k]
                    x1, z1 = pts[k + 1]
                    if abs(x0) <= half_m and abs(z0) <= half_m and abs(x1) <= half_m and abs(z1) <= half_m:
                        wlen += math.hypot(x1 - x0, z1 - z0)
                        any_in = True
                if not any_in:
                    continue
                win["total_m"] += wlen
                win["n_ways"] += 1
                if is_major:
                    win["major_m"] += wlen
                if is_mt:
                    win["mt_m"] += wlen
                    win["n_mt_ways"] += 1
                    cur = []
                    for p in pts:
                        if abs(p[0]) <= half_m and abs(p[1]) <= half_m:
                            cur.append(p)
                        else:
                            if len(cur) >= 2:
                                win["mt_ways"].append((cur, name))
                            cur = []
                    if len(cur) >= 2:
                        win["mt_ways"].append((cur, name))

    t0 = time.time()
    print(f"Scanning {pbf_path.name} ({len(wins)} candidate windows)...", flush=True)
    h = Handler()
    h.apply_file(str(pbf_path), locations=True)
    print(f"  scanned {pbf_path.name} in {time.time()-t0:.1f}s", flush=True)

    results = []
    for win in wins:
        longest, lname, ge3_sum, top3 = chain_and_score_straights(win["mt_ways"])
        res = {
            "id": win["id"], "size_km": win["size_km"],
            "S": win["S"], "W": win["W"], "N": win["N"], "E": win["E"],
            "clat": win["clat"], "clon": win["clon"],
            "total_km": round(win["total_m"] / 1000.0, 1),
            "major_km": round(win["major_m"] / 1000.0, 1),
            "mt_km": round(win["mt_m"] / 1000.0, 1),
            "n_ways": win["n_ways"],
            "longest_straight_km": round(longest, 2),
            "longest_name": lname,
            "straights_ge3km_sum": round(ge3_sum, 1),
            "top3": top3,
            "notes": win["notes"],
        }
        print(
            f"  {res['id']:20s} | {res['size_km']:2d}km | S={res['S']:.4f} W={res['W']:.4f} N={res['N']:.4f} E={res['E']:.4f} | "
            f"total={res['total_km']:7.1f}km (maj={res['major_km']:6.1f}) | m+t={res['mt_km']:6.1f}km | "
            f"long_str={res['longest_straight_km']:5.2f}km | str>=3km={res['straights_ge3km_sum']:5.1f}km | "
            f"ways={res['n_ways']:6d} | top3: {top3}",
            flush=True,
        )
        results.append(res)
    return results


def main():
    by_pbf = defaultdict(list)
    for c in CANDIDATES:
        by_pbf[c[0]].append(c)
    all_res = []
    for pbf_name, cands in by_pbf.items():
        p = PBF_DIR / pbf_name
        if not p.exists():
            print(f"SKIP {pbf_name} (not downloaded yet)", flush=True)
            continue
        all_res.extend(scan_pbf(p, cands))

    print("\n=== RANKED CANDIDATES (total >= 2000 km) ===")
    qual = [r for r in all_res if r["total_km"] >= 2000.0]
    qual.sort(key=lambda r: (r["longest_straight_km"], r["straights_ge3km_sum"], r["mt_km"]), reverse=True)
    for r in qual:
        print(
            f"  {r['id']:20s} | {r['size_km']}km | total={r['total_km']:7.1f}km | m+t={r['mt_km']:6.1f}km | "
            f"longest={r['longest_straight_km']:5.2f}km ({r['longest_name']}) | str>=3km={r['straights_ge3km_sum']:5.1f}km | "
            f"ways={r['n_ways']:6d} | S={r['S']} W={r['W']} N={r['N']} E={r['E']}"
        )


if __name__ == "__main__":
    main()
