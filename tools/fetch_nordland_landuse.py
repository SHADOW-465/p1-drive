#!/usr/bin/env python3
"""
tools/fetch_nordland_landuse.py - Optional landuse / forest / place polygons for Nordland.

Resumable: caches into data/world/osm_cache_nordland/landuse_NNN.json using the window
from data/world/nordland_raw/window.json.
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
CACHE_DIR = ROOT / "data" / "world" / "osm_cache_nordland"
WINDOW_PATH = ROOT / "data" / "world" / "nordland_raw" / "window.json"

OVERPASS_MIRRORS = [
    "https://overpass-api.de/api/interpreter",
    "https://overpass.kumi.systems/api/interpreter",
    "https://lz4.overpass-api.de/api/interpreter",
]

MARGIN_DEG = 0.004
LAT_TILES, LON_TILES = 4, 5
SLEEP_S = 2.0
OVERPASS_TIMEOUT_S = 120

LANDUSE = "residential|commercial|retail|industrial|forest"
PLACE = "city|town|village|suburb"
LANDUSE_SET = set(LANDUSE.split("|"))
PLACE_SET = set(PLACE.split("|"))


def tiles(bbox: list[float]) -> list[tuple[float, float, float, float]]:
    s, w, n, e = bbox[0] - MARGIN_DEG, bbox[1] - MARGIN_DEG, bbox[2] + MARGIN_DEG, bbox[3] + MARGIN_DEG
    dlat = (n - s) / LAT_TILES
    dlon = (e - w) / LON_TILES
    out = []
    for r in range(LAT_TILES):
        for c in range(LON_TILES):
            out.append((s + r * dlat, w + c * dlon, s + (r + 1) * dlat, w + (c + 1) * dlon))
    return out


def query(bbox: tuple[float, float, float, float]) -> str:
    s, w, n, e = bbox
    return (
        f"[out:json][timeout:90][bbox:{s:.6f},{w:.6f},{n:.6f},{e:.6f}];\n"
        f"(\n"
        f'  way["landuse"~"^({LANDUSE})$"];\n'
        f'  way["natural"="wood"];\n'
        f'  rel["landuse"~"^({LANDUSE})$"];\n'
        f'  rel["natural"="wood"];\n'
        f'  node["place"~"^({PLACE})$"];\n'
        f'  way["place"~"^({PLACE})$"];\n'
        f");\n"
        f"out body;\n>;\nout skel qt;\n"
    )


def relevant_tags(tags: dict) -> bool:
    if not tags:
        return False
    return tags.get("landuse") in LANDUSE_SET or tags.get("natural") == "wood" or tags.get("place") in PLACE_SET


def compact(elements: list) -> list:
    out = []
    for el in elements:
        t = el.get("type")
        if t == "node":
            entry = {"type": "node", "id": el["id"], "lat": round(float(el["lat"]), 7), "lon": round(float(el["lon"]), 7)}
            if el.get("tags") and relevant_tags(el["tags"]):
                entry["tags"] = {k: v for k, v in el["tags"].items() if k in ("place", "name", "landuse", "natural")}
            out.append(entry)
        elif t == "way":
            entry = {"type": "way", "id": el["id"], "nodes": el.get("nodes", [])}
            if el.get("tags"):
                entry["tags"] = {k: v for k, v in el["tags"].items() if k in ("landuse", "natural", "place", "name")}
            out.append(entry)
        elif t == "relation":
            out.append({
                "type": "relation", "id": el["id"],
                "members": [{"type": m["type"], "ref": m["ref"], "role": m.get("role", "")} for m in el.get("members", [])],
                "tags": {k: v for k, v in el.get("tags", {}).items() if k in ("type", "landuse", "natural", "name")},
            })
    return out


def overpass(bbox: tuple[float, float, float, float]):
    data = urllib.parse.urlencode({"data": query(bbox)}).encode("utf-8")
    for attempt in range(3):
        url = OVERPASS_MIRRORS[attempt % len(OVERPASS_MIRRORS)]
        req = urllib.request.Request(url, data=data, headers={
            "User-Agent": osm_fetch.USER_AGENT,
            "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8",
            "Accept": "application/json",
        })
        try:
            with urllib.request.urlopen(req, timeout=OVERPASS_TIMEOUT_S) as resp:
                parsed = json.loads(resp.read().decode("utf-8"))
            remark = str(parsed.get("remark", ""))
            if "runtime error" in remark or "timed out" in remark:
                raise RuntimeError(remark)
            if "elements" in parsed:
                return parsed["elements"]
        except Exception as exc:
            print(f"    [overpass] {url} unavailable ({exc})", flush=True)
            time.sleep(3.0 * (attempt + 1))
    return None


def cache_ok(path: Path) -> bool:
    try:
        d = json.loads(path.read_text(encoding="utf-8"))
        return isinstance(d.get("elements"), list) and d.get("complete") is True
    except Exception:
        return False


def main() -> int:
    if not WINDOW_PATH.exists():
        raise SystemExit(f"Missing {WINDOW_PATH}; run `python tools/measure_nordland.py` first.")
    win = json.loads(WINDOW_PATH.read_text(encoding="utf-8"))
    CACHE_DIR.mkdir(parents=True, exist_ok=True)
    todo = tiles(win["bbox"])
    failed = []
    first_req = True
    for idx, bbox in enumerate(todo, 1):
        path = CACHE_DIR / f"landuse_{idx:03d}.json"
        if cache_ok(path):
            print(f"[{idx}/{len(todo)}] cached {path.name}", flush=True)
            continue
        if not first_req:
            time.sleep(SLEEP_S)
        first_req = False
        print(f"[{idx}/{len(todo)}] fetching {path.name} {tuple(round(v, 4) for v in bbox)}", flush=True)
        els = overpass(bbox)
        if els is None:
            print(f"    failed {path.name}; left uncached for retry", flush=True)
            failed.append(path.name)
            continue
        els = compact(els)
        out = {
            "version": 0.6,
            "copyright": "Road data (c) OpenStreetMap contributors, ODbL",
            "bbox": [round(v, 6) for v in bbox],
            "source": "overpass",
            "complete": True,
            "elements": els,
        }
        tmp = path.with_suffix(".tmp")
        tmp.write_text(json.dumps(out, separators=(",", ":")), encoding="utf-8")
        os.replace(tmp, path)
        print(f"    saved {path.name}: {len(els)} elements", flush=True)
    if failed:
        print("LANDUSE INCOMPLETE, missing: " + ", ".join(failed), flush=True)
        return 1
    print(f"Nordland landuse fetch complete: {len(todo)} tiles in {CACHE_DIR}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
