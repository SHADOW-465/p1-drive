#!/usr/bin/env python3
"""
tools/fetch_nordland.py - Step 2 of Nordland map: fetch OSM roads, buildings, coastline,
and POIs in resumable tiles into data/world/osm_cache_nordland/.

Reads the selected window from data/world/nordland_raw/window.json (produced by
tools/measure_nordland.py). Uses Overpass (with User-Agent + mirror rotation) first,
falling back to OSM API v0.6 if Overpass is unavailable.

Attribution: Road data (c) OpenStreetMap contributors, ODbL (https://www.openstreetmap.org/copyright)
"""

import json
import os
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import osm_fetch  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "data" / "world" / "osm_cache_nordland"
WINDOW_PATH = ROOT / "data" / "world" / "nordland_raw" / "window.json"

OVERPASS_MIRRORS = [
    "https://overpass-api.de/api/interpreter",
    "https://overpass.kumi.systems/api/interpreter",
    "https://lz4.overpass-api.de/api/interpreter",
]

MARGIN_DEG = 0.004
TILE_LAT = 0.14
TILE_LON = 0.28


def load_window() -> dict:
    if not WINDOW_PATH.exists():
        raise SystemExit(f"Missing {WINDOW_PATH}; run `python tools/measure_nordland.py` first.")
    return json.loads(WINDOW_PATH.read_text(encoding="utf-8"))


def make_tiles(bbox: list[float]) -> list[tuple[float, float, float, float]]:
    s = bbox[0] - MARGIN_DEG
    w = bbox[1] - MARGIN_DEG
    n = bbox[2] + MARGIN_DEG
    e = bbox[3] + MARGIN_DEG
    out = []
    lat = s
    while lat < n - 1e-9:
        nlat = min(lat + TILE_LAT, n)
        lon = w
        while lon < e - 1e-9:
            elon = min(lon + TILE_LON, e)
            out.append((round(lat, 5), round(lon, 5), round(nlat, 5), round(elon, 5)))
            lon += TILE_LON
        lat += TILE_LAT
    return out


def build_query(bbox: tuple[float, float, float, float]) -> str:
    s, w, n, e = bbox
    hw_regex = (
        "^(motorway|trunk|primary|secondary|tertiary|residential|unclassified|living_street|"
        "(motorway|trunk|primary|secondary|tertiary)_link)$"
    )
    return (
        f"[out:json][timeout:90][bbox:{s:.5f},{w:.5f},{n:.5f},{e:.5f}];\n"
        f"(\n"
        f'  way["highway"~"{hw_regex}"];\n'
        f'  way["building"];\n'
        f'  way["natural"~"^(coastline|water|beach|wood)$"];\n'
        f'  way["landuse"~"^(forest|residential|commercial|retail|industrial)$"];\n'
        f'  node["place"~"^(city|town|village|suburb)$"];\n'
        f'  node["amenity"="fuel"];\n'
        f");\n"
        f"out body;\n>;\nout skel qt;\n"
    )


def fetch_overpass(bbox: tuple[float, float, float, float], timeout_s: int = 110) -> dict | None:
    payload = urllib.parse.urlencode({"data": build_query(bbox)}).encode("utf-8")
    for attempt in range(4):
        url = OVERPASS_MIRRORS[attempt % len(OVERPASS_MIRRORS)]
        req = urllib.request.Request(
            url,
            data=payload,
            headers={
                "User-Agent": osm_fetch.USER_AGENT,
                "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8",
                "Accept": "application/json",
            },
        )
        try:
            with urllib.request.urlopen(req, timeout=timeout_s) as resp:
                parsed = json.loads(resp.read().decode("utf-8"))
            remark = str(parsed.get("remark", ""))
            if "runtime error" in remark or "timed out" in remark:
                raise RuntimeError(f"Overpass incomplete: {remark}")
            if "elements" in parsed:
                return parsed
        except Exception as exc:
            print(f"    [overpass] {url} failed ({exc})", flush=True)
            time.sleep(3.0 * (attempt + 1))
    return None


def compact(data: dict) -> dict:
    elements = []
    for el in data.get("elements", []):
        et = el.get("type")
        if et == "way":
            elements.append({
                "type": "way",
                "id": el["id"],
                "nodes": el.get("nodes", []),
                "tags": el.get("tags", {}),
            })
        elif et == "node":
            entry = {
                "type": "node",
                "id": el["id"],
                "lat": round(float(el["lat"]), 7),
                "lon": round(float(el["lon"]), 7),
            }
            tags = el.get("tags")
            if tags and (tags.get("place") or tags.get("amenity") == "fuel" or osm_fetch._is_relevant_node(tags)):
                entry["tags"] = tags
            elements.append(entry)
    return {
        "version": 0.6,
        "generator": data.get("generator", "Overpass API"),
        "copyright": "Road data (c) OpenStreetMap contributors, ODbL",
        "complete": True,
        "elements": elements,
    }


def main() -> int:
    win = load_window()
    OUT.mkdir(parents=True, exist_ok=True)
    ts = make_tiles(win["bbox"])
    print(f"Nordland OSM fetch: {len(ts)} tiles for {win['label']} box {win['bbox']}", flush=True)
    total_ways = 0
    failed = []
    first_net = True
    for i, bbox in enumerate(ts, 1):
        f = OUT / f"tile_{i:03d}.json"
        if f.exists():
            try:
                d = json.loads(f.read_text(encoding="utf-8"))
                if d.get("complete", True) and isinstance(d.get("elements"), list):
                    ways = sum(1 for e in d["elements"] if e.get("type") == "way" and "highway" in e.get("tags", {}))
                    total_ways += ways
                    print(f"[{i}/{len(ts)}] cached ({ways} highway ways)", flush=True)
                    continue
            except Exception:
                pass
        if not first_net:
            time.sleep(1.8)
        first_net = False
        t0 = time.time()
        raw = fetch_overpass(bbox)
        src = "overpass"
        if raw is not None:
            data = compact(raw)
        else:
            try:
                data = osm_fetch.fetch_via_osm_v06(bbox)
                data["complete"] = True
                src = "osm-api"
            except Exception as exc:
                print(f"[{i}/{len(ts)}] FAILED {bbox}: {exc} (re-run to resume)", flush=True)
                failed.append(f.name)
                continue
        data["bbox"] = list(bbox)
        data["source"] = src
        tmp = f.with_suffix(".tmp")
        tmp.write_text(json.dumps(data, separators=(",", ":")), encoding="utf-8")
        os.replace(tmp, f)
        ways = sum(1 for e in data.get("elements", []) if e.get("type") == "way" and "highway" in e.get("tags", {}))
        total_ways += ways
        print(f"[{i}/{len(ts)}] {bbox} via {src}: {ways} highway ways ({len(data['elements'])} els) in {time.time() - t0:.1f}s", flush=True)
    if failed:
        print(f"NORDLAND FETCH INCOMPLETE: {len(failed)} failed tiles ({', '.join(failed[:10])}). Re-run to resume.", flush=True)
        return 1
    print(f"NORDLAND FETCH DONE: {len(ts)} tiles, {total_ways} highway way entries (deduplicated at bake)", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
