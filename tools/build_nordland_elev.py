#!/usr/bin/env python3
"""
tools/build_nordland_elev.py - Fast SRTM 1-arc-second elevation grid for Nordland.

Reads data/world/nordland_raw/window.json (n, lattice, origin, centre, bbox),
downloads any missing 1x1 deg SRTM .hgt.gz tiles from the Mapzen/AWS Skadi mirror
(elevation-tiles-prod, same source as commit be1db21 / build_lofoten_elev_from_tiles.py)
into data/world/nordland_raw/srtm/, bilinear-samples the N x N grid with numpy,
and writes:
  data/world/nordland_raw/elev_grid.bin    N*N float32 LE (row-major z then x)
  data/world/nordland_raw/elev_meta.json   grid metadata & tile provenance

Ocean-only tiles (HTTP 404 on Skadi) are treated as 0 m sea level.
SRTM voids (-32768) and below-sea values are clamped to 0.0 m.
"""

import gzip
import json
import math
import os
import sys
import urllib.error
import urllib.request
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parent.parent
RAW_DIR = ROOT / "data" / "world" / "nordland_raw"
WINDOW_PATH = RAW_DIR / "window.json"
SRTM_DIR = RAW_DIR / "srtm"
OUT_BIN = RAW_DIR / "elev_grid.bin"
OUT_META = RAW_DIR / "elev_meta.json"

SKADI_BASE = "https://s3.amazonaws.com/elevation-tiles-prod/skadi"
USER_AGENT = "P1DriveNordlandBuilder/1.0 (https://github.com/SHADOW-465; SRTM 1-arc-sec)"
KZ = 110574.0
SAMP = 3601


def tile_name(lat_i: int, lon_i: int) -> tuple[str, str]:
    ns = "N" if lat_i >= 0 else "S"
    ew = "E" if lon_i >= 0 else "W"
    folder = f"{ns}{abs(lat_i):02d}"
    stem = f"{folder}{ew}{abs(lon_i):03d}"
    return folder, stem


def ensure_tile(lat_i: int, lon_i: int) -> np.ndarray | None:
    """Download/decompress SRTM .hgt tile and return (3601, 3601) float32 array, or None for ocean-only 404."""
    SRTM_DIR.mkdir(parents=True, exist_ok=True)
    folder, stem = tile_name(lat_i, lon_i)
    hgt_path = SRTM_DIR / f"{stem}.hgt"
    ocean_marker = SRTM_DIR / f"{stem}.ocean"
    if ocean_marker.exists():
        return None
    if not hgt_path.exists():
        url = f"{SKADI_BASE}/{folder}/{stem}.hgt.gz"
        print(f"  downloading SRTM {stem} from {url} ...", flush=True)
        req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
        try:
            with urllib.request.urlopen(req, timeout=90) as resp:
                gz_bytes = resp.read()
        except urllib.error.HTTPError as err:
            if err.code == 404:
                ocean_marker.write_text("404 ocean tile\n", encoding="utf-8")
                print(f"  SRTM {stem}: 404 (ocean tile -> 0 m)", flush=True)
                return None
            raise
        raw = gzip.decompress(gz_bytes)
        expected = SAMP * SAMP * 2
        if len(raw) != expected:
            raise RuntimeError(f"{stem}.hgt unexpected size {len(raw)}, expected {expected}")
        tmp = hgt_path.with_suffix(".tmp")
        tmp.write_bytes(raw)
        os.replace(tmp, hgt_path)
    arr = np.fromfile(hgt_path, dtype=">i2").reshape(SAMP, SAMP)
    out = arr.astype(np.float32)
    out[arr == -32768] = 0.0
    np.maximum(out, 0.0, out=out)
    return out


def main() -> int:
    if not WINDOW_PATH.exists():
        raise SystemExit(f"Missing {WINDOW_PATH}; run `python tools/measure_nordland.py` first.")
    win = json.loads(WINDOW_PATH.read_text(encoding="utf-8"))
    n = int(win["n"])
    step = float(win["lattice"])
    origin = float(win["origin"])
    clat, clon = float(win["centre"][0]), float(win["centre"][1])
    kx = 111320.0 * math.cos(math.radians(clat))

    # Compute exact lat/lon arrays for the N x N grid
    coords = origin + step * np.arange(n, dtype=np.float64)
    lats = clat - coords / KZ          # shape (N,) indexed by iz
    lons = clon + coords / kx          # shape (N,) indexed by ix

    lat_min_i = int(math.floor(float(lats.min())))
    lat_max_i = int(math.floor(float(lats.max())))
    lon_min_i = int(math.floor(float(lons.min())))
    lon_max_i = int(math.floor(float(lons.max())))

    print(f"Nordland SRTM elevation: grid {n}x{n} (step {step} m, origin {origin}) "
          f"lat [{float(lats.min()):.4f}, {float(lats.max()):.4f}] "
          f"lon [{float(lons.min()):.4f}, {float(lons.max()):.4f}]", flush=True)

    tiles = {}
    used_names = []
    for li in range(lat_min_i, lat_max_i + 1):
        for lo in range(lon_min_i, lon_max_i + 1):
            _, stem = tile_name(li, lo)
            arr = ensure_tile(li, lo)
            tiles[(li, lo)] = arr
            if arr is not None:
                used_names.append(stem)

    grid = np.zeros((n, n), dtype=np.float32)
    lat_grid = np.broadcast_to(lats[:, None], (n, n))
    lon_grid = np.broadcast_to(lons[None, :], (n, n))
    t_lat = np.floor(lat_grid).astype(np.int32)
    t_lon = np.floor(lon_grid).astype(np.int32)

    for (li, lo), arr in tiles.items():
        if arr is None:
            continue
        mask = (t_lat == li) & (t_lon == lo)
        if not mask.any():
            continue
        fy = ((li + 1.0) - lat_grid[mask]) * (SAMP - 1)
        fx = (lon_grid[mask] - lo) * (SAMP - 1)
        r0 = np.clip(np.floor(fy).astype(np.int32), 0, SAMP - 2)
        c0 = np.clip(np.floor(fx).astype(np.int32), 0, SAMP - 2)
        ty = (fy - r0).astype(np.float32)
        tx = (fx - c0).astype(np.float32)
        a = arr[r0, c0]
        b = arr[r0, c0 + 1]
        c = arr[r0 + 1, c0]
        d = arr[r0 + 1, c0 + 1]
        val = (a * (1.0 - tx) + b * tx) * (1.0 - ty) + (c * (1.0 - tx) + d * tx) * ty
        grid[mask] = np.maximum(val, 0.0)

    RAW_DIR.mkdir(parents=True, exist_ok=True)
    tmp_bin = OUT_BIN.with_suffix(".tmp")
    grid.astype("<f4").tofile(tmp_bin)
    os.replace(tmp_bin, OUT_BIN)

    meta = {
        "n": n,
        "step": step,
        "origin": origin,
        "centre": [clat, clon],
        "source": f"SRTM 1 arc-second tiles ({', '.join(used_names)}) via Skadi (local bilinear)",
        "tiles": used_names,
        "min_m": round(float(grid.min()), 2),
        "max_m": round(float(grid.max()), 2),
        "land_pct": round(100.0 * float((grid > 0.5).mean()), 2),
    }
    tmp_meta = OUT_META.with_suffix(".tmp")
    tmp_meta.write_text(json.dumps(meta, indent=2), encoding="utf-8")
    os.replace(tmp_meta, OUT_META)

    print(f"SRTM ELEV DONE: {n}x{n} float32 -> {OUT_BIN} ({OUT_BIN.stat().st_size} bytes) | "
          f"land {meta['land_pct']:.1f}% min {meta['min_m']:.1f}m max {meta['max_m']:.1f}m", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
