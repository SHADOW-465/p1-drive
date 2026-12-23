#!/usr/bin/env python3
"""
tools/measure_nordland.py - Step 1 of Nordland map: measure drivable OSM highway km
across the Nordland / Lofoten-Vesteralen-Bodo-Ofoten coastal corridor via Overpass.

Resumable: caches per-tile highway geometry in data/world/osm_cache_nordland/measure_tile_*.json.
Computes exact deduplicated highway km for sliding 32.8 km (n=513), 65.5 km (n=1025),
and 81.9 km (n=1281) windows (lattice=64 m), picks the best coastal box >= 2000 km
(preferring 65.5 km if >= 2000 km, else 81.9 km), and saves data/world/nordland_raw/window.json.

Attribution: Road data (c) OpenStreetMap contributors, ODbL (https://www.openstreetmap.org/copyright)
"""

import json
import math
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CACHE_DIR = ROOT / "data" / "world" / "osm_cache_nordland"
RAW_DIR = ROOT / "data" / "world" / "nordland_raw"
WINDOW_PATH = RAW_DIR / "window.json"

USER_AGENT = "P1DriveNordlandBuilder/1.0 (https://github.com/SHADOW-465; ODbL attribution)"
OVERPASS_MIRRORS = [
    "https://overpass-api.de/api/interpreter",
    "https://overpass.kumi.systems/api/interpreter",
    "https://lz4.overpass-api.de/api/interpreter",
]

# Candidate Nordland / Lofoten-Vesteralen-Harstad-Narvik-Bodo-Salten corridor
CORRIDOR_S = 66.90
CORRIDOR_N = 69.10
CORRIDOR_W = 13.00
CORRIDOR_E = 17.60

# Tile size for Overpass highway-only measurement (~40 km x 30 km per tile -> ~30-40 light queries)
TILE_LAT = 0.44
TILE_LON = 0.77

TARGET_KM = 2000.0
LATTICE = 64.0
# Candidate game windows: (label, n, origin) -> side = (n-1)*64
WINDOWS = [
    ("32.8km", 513, -16384.0),
    ("65.5km", 1025, -32768.0),
    ("81.9km", 1281, -40960.0),
]

HW_REGEX = (
    "^(motorway|trunk|primary|secondary|tertiary|unclassified|living_street|residential|"
    "motorway_link|trunk_link|primary_link|secondary_link|tertiary_link)$"
)
HIGHWAYS = {
    "motorway", "trunk", "primary", "secondary", "tertiary", "unclassified",
    "living_street", "residential",
    "motorway_link", "trunk_link", "primary_link", "secondary_link", "tertiary_link",
}

KZ = 110574.0


def haversine_m(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    r = 6371000.0
    p1 = math.radians(lat1)
    p2 = math.radians(lat2)
    dp = p2 - p1
    dl = math.radians(lon2 - lon1)
    a = math.sin(dp * 0.5) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl * 0.5) ** 2
    return 2.0 * r * math.asin(min(1.0, math.sqrt(a)))


def make_tiles() -> list[tuple[float, float, float, float]]:
    out = []
    lat = CORRIDOR_S
    while lat < CORRIDOR_N - 1e-9:
        lon = CORRIDOR_W
        nlat = min(lat + TILE_LAT, CORRIDOR_N)
        while lon < CORRIDOR_E - 1e-9:
            elon = min(lon + TILE_LON, CORRIDOR_E)
            out.append((round(lat, 4), round(lon, 4), round(nlat, 4), round(elon, 4)))
            lon += TILE_LON
        lat += TILE_LAT
    return out


def overpass_highways(bbox: tuple[float, float, float, float], timeout_s: int = 90) -> list[dict]:
    """Fetch drivable highway ways with inline geometry (out geom qt) using User-Agent header."""
    s, w, n, e = bbox
    q = (
        f"[out:json][timeout:{timeout_s}][bbox:{s:.4f},{w:.4f},{n:.4f},{e:.4f}];\n"
        f'way["highway"~"{HW_REGEX}"];\n'
        f"out tags geom qt;\n"
    )
    payload = urllib.parse.urlencode({"data": q}).encode("utf-8")
    last_err = None
    for attempt in range(6):
        url = OVERPASS_MIRRORS[attempt % len(OVERPASS_MIRRORS)]
        req = urllib.request.Request(
            url,
            data=payload,
            headers={
                "User-Agent": USER_AGENT,
                "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8",
                "Accept": "application/json",
            },
        )
        try:
            with urllib.request.urlopen(req, timeout=timeout_s + 20) as resp:
                parsed = json.loads(resp.read().decode("utf-8"))
            remark = str(parsed.get("remark", ""))
            if "runtime error" in remark or "timed out" in remark:
                raise RuntimeError(f"Overpass remark: {remark}")
            if "elements" not in parsed:
                raise RuntimeError("Missing elements in Overpass response")
            ways = []
            for el in parsed["elements"]:
                if el.get("type") != "way":
                    continue
                tags = el.get("tags", {})
                hw = tags.get("highway")
                if hw not in HIGHWAYS:
                    continue
                geom = el.get("geometry") or []
                if len(geom) < 2:
                    continue
                ways.append({
                    "id": el["id"],
                    "hw": hw,
                    "pts": [[round(float(p["lat"]), 6), round(float(p["lon"]), 6)] for p in geom],
                })
            return ways
        except Exception as exc:
            last_err = exc
            wait = min(30.0, 2.5 * (attempt + 1))
            print(f"    [overpass] {url} failed ({exc}); retrying in {wait:.1f}s...", flush=True)
            time.sleep(wait)
    raise RuntimeError(f"Overpass failed for bbox {bbox}: {last_err}")


def fetch_measure_tiles() -> dict[int, dict]:
    CACHE_DIR.mkdir(parents=True, exist_ok=True)
    ts = make_tiles()
    print(f"Nordland corridor measurement: {len(ts)} Overpass tiles "
          f"({CORRIDOR_S}..{CORRIDOR_N}N, {CORRIDOR_W}..{CORRIDOR_E}E)", flush=True)
    ways_by_id: dict[int, dict] = {}
    first_net = True
    for i, bbox in enumerate(ts, 1):
        path = CACHE_DIR / f"measure_tile_{i:03d}.json"
        if path.exists():
            try:
                d = json.loads(path.read_text(encoding="utf-8"))
                if d.get("complete") is True and isinstance(d.get("ways"), list):
                    for w in d["ways"]:
                        ways_by_id[w["id"]] = w
                    print(f"[{i}/{len(ts)}] cached {path.name}: {len(d['ways'])} ways", flush=True)
                    continue
            except Exception:
                pass
        if not first_net:
            time.sleep(1.8)
        first_net = False
        t0 = time.time()
        ways = overpass_highways(bbox)
        out = {
            "bbox": list(bbox),
            "complete": True,
            "copyright": "Road data (c) OpenStreetMap contributors, ODbL",
            "ways": ways,
        }
        tmp = path.with_suffix(".tmp")
        tmp.write_text(json.dumps(out, separators=(",", ":")), encoding="utf-8")
        os.replace(tmp, path)
        for w in ways:
            ways_by_id[w["id"]] = w
        print(f"[{i}/{len(ts)}] fetched {bbox}: {len(ways)} ways in {time.time() - t0:.1f}s", flush=True)
    return ways_by_id


def build_segments(ways_by_id: dict[int, dict]) -> list[tuple[float, float, float]]:
    """Return list of (mid_lat, mid_lon, length_m) for all deduplicated highway segments."""
    segs = []
    for wid in sorted(ways_by_id):
        pts = ways_by_id[wid]["pts"]
        for (la0, lo0), (la1, lo1) in zip(pts[:-1], pts[1:]):
            d = haversine_m(la0, lo0, la1, lo1)
            if d > 0.01:
                segs.append((0.5 * (la0 + la1), 0.5 * (lo0 + lo1), d))
    return segs


def box_bounds(clat: float, clon: float, half_m: float) -> tuple[float, float, float, float]:
    kx = 111320.0 * math.cos(math.radians(clat))
    dlat = half_m / KZ
    dlon = half_m / kx
    return (clat - dlat, clon - dlon, clat + dlat, clon + dlon)


def evaluate_windows(segs: list[tuple[float, float, float]]):
    import numpy as np

    arr = np.asarray(segs, dtype=np.float64)
    if len(arr) == 0:
        raise RuntimeError("No highway segments found in corridor")
    slat = arr[:, 0]
    slon = arr[:, 1]
    slen = arr[:, 2]
    total_corridor_km = float(slen.sum()) / 1000.0
    print(f"\nTotal unique drivable highway length in scanned corridor: {total_corridor_km:.1f} km "
          f"({len(arr)} segments)", flush=True)

    results = {}
    for label, n, origin in WINDOWS:
        half_m = abs(origin)
        dlat = half_m / KZ
        # Slide centres in ~0.08 deg lat (~9 km) x ~0.20 deg lon (~8 km) steps
        lat_min = CORRIDOR_S + dlat
        lat_max = CORRIDOR_N - dlat
        if lat_max < lat_min:
            lat_vals = [0.5 * (CORRIDOR_S + CORRIDOR_N)]
        else:
            steps_lat = max(1, int(round((lat_max - lat_min) / 0.08)))
            lat_vals = [lat_min + (lat_max - lat_min) * k / steps_lat for k in range(steps_lat + 1)]

        candidates = []
        for clat in lat_vals:
            kx = 111320.0 * math.cos(math.radians(clat))
            dlon = half_m / kx
            lon_min = CORRIDOR_W + dlon
            lon_max = CORRIDOR_E - dlon
            if lon_max < lon_min:
                lon_vals = [0.5 * (CORRIDOR_W + CORRIDOR_E)]
            else:
                steps_lon = max(1, int(round((lon_max - lon_min) / 0.20)))
                lon_vals = [lon_min + (lon_max - lon_min) * k / steps_lon for k in range(steps_lon + 1)]
            in_lat = (slat >= clat - dlat) & (slat <= clat + dlat)
            if not in_lat.any():
                continue
            sub_lon = slon[in_lat]
            sub_len = slen[in_lat]
            for clon in lon_vals:
                m = (sub_lon >= clon - dlon) & (sub_lon <= clon + dlon)
                km = float(sub_len[m].sum()) / 1000.0
                s, w, n_lat, e = clat - dlat, clon - dlon, clat + dlat, clon + dlon
                candidates.append((km, clat, clon, s, w, n_lat, e))

        candidates.sort(reverse=True)
        # Fine local refinement (+/- 0.06 deg lat, +/- 0.15 deg lon) around top 3
        refined = list(candidates[:3])
        for _, c0_lat, c0_lon, *_ in candidates[:3]:
            for d_la in (-0.04, -0.02, 0.0, 0.02, 0.04):
                clat = min(max(c0_lat + d_la, CORRIDOR_S + dlat), CORRIDOR_N - dlat)
                kx = 111320.0 * math.cos(math.radians(clat))
                dlon = half_m / kx
                in_lat = (slat >= clat - dlat) & (slat <= clat + dlat)
                sub_lon = slon[in_lat]
                sub_len = slen[in_lat]
                for d_lo in (-0.10, -0.05, 0.0, 0.05, 0.10):
                    clon = min(max(c0_lon + d_lo, CORRIDOR_W + dlon), CORRIDOR_E - dlon)
                    m = (sub_lon >= clon - dlon) & (sub_lon <= clon + dlon)
                    km = float(sub_len[m].sum()) / 1000.0
                    refined.append((km, clat, clon, clat - dlat, clon - dlon, clat + dlat, clon + dlon))
        refined.sort(reverse=True)
        results[label] = (n, origin, refined)

        print(f"\n== Top {label} windows (n={n}, origin={origin:.0f}, lattice={LATTICE:.0f}) ==", flush=True)
        shown = []
        for row in refined:
            km, clat, clon, s, w, n_lat, e = row
            if any(abs(clat - r[1]) < 0.12 and abs(clon - r[2]) < 0.30 for r in shown):
                continue
            shown.append(row)
            print(f"  {km:7.1f} km | centre=({clat:.4f}, {clon:.4f}) | "
                  f"S={s:.4f} W={w:.4f} N={n_lat:.4f} E={e:.4f}", flush=True)
            if len(shown) >= 6:
                break

    return results


def pick_window(results: dict) -> dict:
    # Prefer 65.5 km if >= TARGET_KM, else 81.9 km if >= TARGET_KM, else best overall
    for pref in ("65.5km", "81.9km"):
        n, origin, rows = results[pref]
        if rows and rows[0][0] >= TARGET_KM:
            km, clat, clon, s, w, n_lat, e = rows[0]
            return {
                "label": pref, "n": n, "lattice": LATTICE, "origin": origin,
                "centre": [round(clat, 5), round(clon, 5)],
                "bbox": [round(s, 5), round(w, 5), round(n_lat, 5), round(e, 5)],
                "measured_km": round(km, 2),
                "meets_target": True,
            }
    # Fallback: pick largest km among 81.9km and 65.5km (never fake >= 2000 km)
    best = None
    for pref in ("81.9km", "65.5km", "32.8km"):
        n, origin, rows = results[pref]
        if rows and (best is None or rows[0][0] > best["measured_km"]):
            km, clat, clon, s, w, n_lat, e = rows[0]
            best = {
                "label": pref, "n": n, "lattice": LATTICE, "origin": origin,
                "centre": [round(clat, 5), round(clon, 5)],
                "bbox": [round(s, 5), round(w, 5), round(n_lat, 5), round(e, 5)],
                "measured_km": round(km, 2),
                "meets_target": km >= TARGET_KM,
            }
    return best


def main() -> int:
    allow_under = "--allow-under" in sys.argv
    ways = fetch_measure_tiles()
    segs = build_segments(ways)
    results = evaluate_windows(segs)
    chosen = pick_window(results)
    RAW_DIR.mkdir(parents=True, exist_ok=True)
    tmp = WINDOW_PATH.with_suffix(".tmp")
    tmp.write_text(json.dumps(chosen, indent=2), encoding="utf-8")
    os.replace(tmp, WINDOW_PATH)

    s, w, n_lat, e = chosen["bbox"]
    clat, clon = chosen["centre"]
    print("\nSELECTED WINDOW ->", WINDOW_PATH, flush=True)
    print(f"  size={chosen['label']} n={chosen['n']} lattice={chosen['lattice']} origin={chosen['origin']}", flush=True)
    print(f"  S={s:.5f} W={w:.5f} N={n_lat:.5f} E={e:.5f}", flush=True)
    print(f"  centre=({clat:.5f}, {clon:.5f}) measured_km={chosen['measured_km']:.1f} km "
          f"(target >= {TARGET_KM:.0f} km: {'OK' if chosen['meets_target'] else 'UNDER TARGET'})", flush=True)
    if not chosen["meets_target"] and not allow_under:
        print("ERROR: Measured highway km is below 2000 km target. Expand corridor or pass --allow-under.", flush=True)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
