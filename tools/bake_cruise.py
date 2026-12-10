#!/usr/bin/env python3
"""
tools/bake_cruise.py - single resumable command to fetch OSM + SRTM 1-arc-sec elevation
and bake the Open Cruise map into data/world/cruise/ (load with --map=cruise).

Chosen window (ranked #1 in tools/measure_cruise_candidates.py for 64 km clean high-speed cruising):
  UAE East Coast & Desert Expressways (E84 Sheikh Khalifa Hwy, E102 Sharjah-Kalba, S142, E99 Fujairah Coast)
  Centre: 25.18 N, 55.98 E  |  65.536 km x 65.536 km (n=1025, lattice=64.0 m, origin=-32768.0 m)
  BBox:   S=24.8837, W=55.6547, N=25.4763, E=56.3053

Caches (git-ignored) in data/world/osm_cache_cruise/:
  pbf/gcc-states-latest.osm.pbf   Official Geofabrik OSM extract (resumable HTTP Range download)
  osm_window.json                 Filtered OSM roads/buildings/landuse/places/fuel for the exact window
  srtm/N*.hgt                     SRTM 1-arc-sec (30m) tiles from elevation-tiles-prod (skadi), NASA/USGS
  elev_grid.npy                   Bilinear-sampled N x N elevation grid (64 m lattice)

Outputs in data/world/cruise/ (same exact formats as world/osm_world.gd, road_graph.gd, city_chunks.gd):
  terrain.bin     N*N float32 little-endian, row-major [iz, ix], world = origin + lattice*i
  weights.bin     6 planes of N*N uint8: CITY, FOREST, DESERT, MOUNTAIN, HILLS, COAST (COUNTRY = remainder)
  network.json    road graph (nodes, edges with dense ~10 m pts, spawn on long straight highway)
  buildings.json  "tx,tz" (1024 m tiles) -> [[height_m, style, [x0, z0, ...]], ...] (CCW)
  meta.json       n / lattice / origin / regions / labels / petrol / sea / water / default_spawn / attribution

Usage:
  python tools/bake_cruise.py

Attribution: Road data (c) OpenStreetMap contributors, ODbL; elevation SRTM 30m (NASA/USGS)
"""

import gzip
import heapq
import json
import math
import os
import struct
import sys
import time
import urllib.request
from collections import defaultdict, deque
from pathlib import Path

import numpy as np
from scipy.ndimage import distance_transform_edt, gaussian_filter, gaussian_filter1d
from scipy.spatial import cKDTree

# ---------------------------------------------------------------------------------------------- config
ROOT = Path(__file__).resolve().parent.parent
CACHE = ROOT / "data" / "world" / "osm_cache_cruise"
PBF_DIR = CACHE / "pbf"
SRTM_DIR = CACHE / "srtm"
OUT = ROOT / "data" / "world" / "cruise"

MAP_ID = "cruise"
MAP_NAME = "Open Cruise"
PBF_NAME = "gcc-states-latest.osm.pbf"
PBF_URL = "https://download.geofabrik.de/asia/gcc-states-latest.osm.pbf"
USER_AGENT = "P1DriveOSMBuilder/2.0 (https://github.com/SHADOW-465; ODbL attribution in CREDITS.md)"
ATTRIBUTION = "Road data (c) OpenStreetMap contributors, ODbL; elevation SRTM 30m"

# Exact 64 m lattice window: 1024 * 64 = 65536 m (64 x 64 streamed 1024 m tiles, 16 x 16 Terrain3D regions)
CLAT, CLON = 25.18, 55.98
N = 1025
LAT = 64.0
X0 = -32768.0
HALF = 32768.0
TILE = 1024.0
KX = 111320.0 * math.cos(math.radians(CLAT))
KZ = 110574.0
ARID_BIOME = True  # UAE desert/mountain/coast biome profile

HIGHWAYS = {
    "motorway", "trunk", "primary", "secondary", "tertiary", "unclassified", "living_street", "residential",
    "motorway_link", "trunk_link", "primary_link", "secondary_link", "tertiary_link",
}
WIDTH = {"motorway": 22.0, "trunk": 16.0, "primary": 12.0, "secondary": 10.0, "tertiary": 8.0}
DEFAULT_WIDTH = 6.0
ROAD_STEP = 10.0
ROAD_LIFT = 0.5
MOUNTAIN_ROAD_M = 350.0

GRADE_PREF = {"highway": 0.055, "country": 0.095, "city": 0.095, "ramp": 0.095}
GRADE_DEFAULT = 0.115
GRADE_HARD = 0.12
PROFILE_SIGMA_M = 45.0
RESIDUAL_SIGMA_M = 150.0
CONFORM_RADIAL_M = 80.0
CONFORM_ITERS = 16
KINK_DEG = 35.0
KINK_TRAVEL_M = 10.0
LINK_MAX_GAP_M = 1500.0
LINK_MAX_GRADE = 0.12

CITY_LANDUSE = {"residential", "commercial", "retail", "industrial"}
FOREST_LANDUSE = {"forest", "orchard", "farmland", "meadow", "vineyard", "park", "recreation_ground"}
FOREST_NATURAL = {"wood", "tree_row"}
PLACES = {"city", "town", "village", "suburb"}
PLACE_RADIUS_M = 450.0
COAST_RANGE_M = 600.0
BLUR_SIGMA = 2.0

BUILDING_HEIGHT = {
    "house": 6.5, "detached": 6.5, "semidetached_house": 6.5, "residential": 8.0, "terrace": 7.5,
    "apartments": 14.0, "commercial": 10.0, "retail": 7.0, "industrial": 8.5, "warehouse": 7.5,
    "mosque": 12.0, "hotel": 16.0, "school": 9.0, "public": 9.0, "hospital": 14.0, "service": 4.5,
    "villa": 7.0, "farm_auxiliary": 5.0, "shed": 3.5, "garage": 3.5,
}
BUILDING_DEFAULT_HEIGHT = 7.0
BUILDING_STYLE = 1
BUILDING_MIN_AREA = 16.0


# ---------------------------------------------------------------------------------------------- projection & io
def proj(lat: float, lon: float):
    return (lon - CLON) * KX, -(lat - CLAT) * KZ


def inside(x: float, z: float) -> bool:
    return abs(x) <= HALF and abs(z) <= HALF


def bbox_latlon(pad_m: float = 2000.0):
    dlat = (HALF + pad_m) / KZ
    dlon = (HALF + pad_m) / KX
    return CLAT - dlat, CLON - dlon, CLAT + dlat, CLON + dlon


def dump_json(path: Path, obj) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        json.dump(obj, f, separators=(",", ":"))


# ---------------------------------------------------------------------------------------------- step 1: resumable PBF fetch
def ensure_pbf() -> Path:
    PBF_DIR.mkdir(parents=True, exist_ok=True)
    dst = PBF_DIR / PBF_NAME
    if dst.exists() and dst.stat().st_size > 10_000_000:
        print(f"[fetch] PBF cached: {dst.name} ({dst.stat().st_size / 1048576:.1f} MB)", flush=True)
        return dst
    tmp = PBF_DIR / (PBF_NAME + ".part")
    start = tmp.stat().st_size if tmp.exists() else 0
    headers = {"User-Agent": USER_AGENT}
    if start > 0:
        headers["Range"] = f"bytes={start}-"
    print(f"[fetch] Downloading {PBF_URL} (resume offset {start / 1048576:.1f} MB)...", flush=True)
    t0 = time.time()
    req = urllib.request.Request(PBF_URL, headers=headers)
    with urllib.request.urlopen(req, timeout=60) as r:
        total = int(r.headers.get("Content-Length", "0")) + start
        mode = "ab" if start > 0 and r.status == 206 else "wb"
        if mode == "wb":
            start = 0
        got = start
        with open(tmp, mode) as f:
            while True:
                buf = r.read(1024 * 1024)
                if not buf:
                    break
                f.write(buf)
                got += len(buf)
                if got % (50 * 1024 * 1024) < 1024 * 1024:
                    dt = max(time.time() - t0, 0.1)
                    print(f"  {PBF_NAME}: {got / 1048576:.1f}/{total / 1048576:.1f} MB ({(got - start) / 1048576 / dt:.1f} MB/s)", flush=True)
    tmp.replace(dst)
    print(f"[fetch] PBF done: {dst.stat().st_size / 1048576:.1f} MB in {time.time() - t0:.1f}s", flush=True)
    return dst


# ---------------------------------------------------------------------------------------------- step 2: resumable window extract
def ensure_osm_window() -> dict:
    CACHE.mkdir(parents=True, exist_ok=True)
    win_path = CACHE / "osm_window.json"
    sig = {"clat": CLAT, "clon": CLON, "n": N, "lat": LAT, "x0": X0, "pbf": PBF_NAME}
    if win_path.exists():
        data = json.loads(win_path.read_text(encoding="utf-8"))
        if data.get("sig") == sig:
            print(
                f"[osm] Window cache hit: {len(data['roads'])} road ways, {len(data['buildings'])} buildings, "
                f"{len(data['landuse'])} landuse, {len(data['places'])} places, {len(data['fuel'])} fuel",
                flush=True,
            )
            return data

    import osmium  # noqa: E402

    pbf = ensure_pbf()
    s, w, n, e = bbox_latlon(pad_m=2500.0)
    roads = []
    buildings = []
    landuse = []
    places = []
    fuel = []
    nodes_out = {}  # nid -> [x, z]

    t0 = time.time()
    print(f"[osm] Extracting window S={s:.4f} W={w:.4f} N={n:.4f} E={e:.4f} from {pbf.name} (C++ KeyFilter)...", flush=True)
    fp = (
        osmium.FileProcessor(str(pbf))
        .with_locations()
        .with_filter(osmium.filter.KeyFilter("highway", "building", "landuse", "natural", "place", "amenity"))
    )
    for obj in fp:
        if obj.is_node():
            if not obj.location.valid():
                continue
            lat, lon = obj.location.lat, obj.location.lon
            if lat < s or lat > n or lon < w or lon > e:
                continue
            tags = obj.tags
            pl = tags.get("place")
            if pl in PLACES:
                x, z = proj(lat, lon)
                if inside(x, z):
                    nm = tags.get("name:en") or tags.get("int_name") or tags.get("name") or ""
                    places.append({"place": pl, "name": nm, "x": round(x, 1), "z": round(z, 1)})
            if tags.get("amenity") == "fuel":
                x, z = proj(lat, lon)
                if inside(x, z):
                    nm = tags.get("brand:en") or tags.get("brand") or tags.get("name:en") or tags.get("name") or "Fuel"
                    fuel.append({"name": nm, "x": round(x, 1), "z": round(z, 1)})
        elif obj.is_way():
            if len(obj.nodes) < 2:
                continue
            tags = obj.tags
            hw = tags.get("highway")
            bld = tags.get("building")
            lu = tags.get("landuse")
            nat = tags.get("natural")
            pl = tags.get("place")
            is_road = hw in HIGHWAYS
            is_bld = bld is not None and bld != "no"
            is_city_lu = lu in CITY_LANDUSE
            is_for_lu = (lu in FOREST_LANDUSE) or (nat in FOREST_NATURAL)
            is_place = pl in PLACES
            if not (is_road or is_bld or is_city_lu or is_for_lu or is_place):
                continue
            pts_raw = []
            for nd in obj.nodes:
                if nd.location.valid():
                    pts_raw.append((nd.ref, nd.location.lat, nd.location.lon))
            if len(pts_raw) < 2:
                continue
            lats = [p[1] for p in pts_raw]
            lons = [p[2] for p in pts_raw]
            if max(lats) < s or min(lats) > n or max(lons) < w or min(lons) > e:
                continue
            nids = []
            pts_xz = []
            for nid, lat, lon in pts_raw:
                x, z = proj(lat, lon)
                nids.append(nid)
                pts_xz.append((x, z))
            if is_road:
                if any(inside(x, z) for x, z in pts_xz):
                    for nid, (x, z) in zip(nids, pts_xz):
                        if nid not in nodes_out:
                            nodes_out[nid] = [round(x, 2), round(z, 2)]
                    nm = tags.get("ref") or tags.get("name:en") or tags.get("name") or ""
                    roads.append({
                        "id": obj.id,
                        "hw": hw,
                        "name": nm,
                        "oneway": tags.get("oneway", ""),
                        "bridge": tags.get("bridge") not in (None, "no"),
                        "tunnel": tags.get("tunnel") not in (None, "no"),
                        "nodes": nids,
                    })
            elif is_bld:
                if len(pts_xz) >= 4 and all(inside(x, z) for x, z in pts_xz):
                    buildings.append({
                        "id": obj.id,
                        "b": bld,
                        "h": tags.get("height") or tags.get("building:height") or "",
                        "lv": tags.get("building:levels") or "",
                        "pts": [[round(x, 1), round(z, 1)] for x, z in pts_xz],
                    })
            if is_city_lu or is_for_lu:
                if len(pts_xz) >= 4 and nids[0] == nids[-1]:
                    landuse.append({
                        "k": "city" if is_city_lu else "forest",
                        "pts": [[round(x, 1), round(z, 1)] for x, z in pts_xz],
                    })
            if is_place:
                cx = sum(x for x, _ in pts_xz) / len(pts_xz)
                cz = sum(z for _, z in pts_xz) / len(pts_xz)
                if inside(cx, cz):
                    nm = tags.get("name:en") or tags.get("int_name") or tags.get("name") or ""
                    places.append({"place": pl, "name": nm, "x": round(cx, 1), "z": round(cz, 1)})
    # Sort deterministically
    roads.sort(key=lambda r: r["id"])
    buildings.sort(key=lambda b: b["id"])
    data = {
        "sig": sig,
        "nodes": {str(k): v for k, v in sorted(nodes_out.items())},
        "roads": roads,
        "buildings": buildings,
        "landuse": landuse,
        "places": places,
        "fuel": fuel,
    }
    dump_json(win_path, data)
    print(
        f"[osm] Extracted in {time.time() - t0:.1f}s -> {win_path.name}: "
        f"{len(roads)} road ways, {len(buildings)} buildings, {len(landuse)} landuse, {len(places)} places, {len(fuel)} fuel",
        flush=True,
    )
    return data


# ---------------------------------------------------------------------------------------------- step 3: SRTM 1-arc-sec
def srtm_tile_name(ilat: int, ilon: int) -> str:
    ns = "N" if ilat >= 0 else "S"
    ew = "E" if ilon >= 0 else "W"
    return f"{ns}{abs(ilat):02d}{ew}{abs(ilon):03d}"


def ensure_srtm_grid() -> np.ndarray:
    SRTM_DIR.mkdir(parents=True, exist_ok=True)
    grid_path = CACHE / f"elev_grid_{N}.npy"
    meta_path = CACHE / f"elev_grid_{N}.json"
    sig = {"clat": CLAT, "clon": CLON, "n": N, "lat": LAT, "x0": X0}
    if grid_path.exists() and meta_path.exists():
        if json.loads(meta_path.read_text(encoding="utf-8")) == sig:
            T = np.load(grid_path)
            if T.shape == (N, N):
                print(f"[srtm] Elevation grid cached: {N}x{N}, min={T.min():.1f}m max={T.max():.1f}m", flush=True)
                return T.astype(np.float32)

    s, w, n, e = bbox_latlon(pad_m=500.0)
    lat0, lat1 = math.floor(s), math.floor(n)
    lon0, lon1 = math.floor(w), math.floor(e)
    tiles = {}
    SAMP = 3601
    for ilat in range(lat0, lat1 + 1):
        for ilon in range(lon0, lon1 + 1):
            name = srtm_tile_name(ilat, ilon)
            hgt = SRTM_DIR / f"{name}.hgt"
            if not (hgt.exists() and hgt.stat().st_size == SAMP * SAMP * 2):
                url = f"https://s3.amazonaws.com/elevation-tiles-prod/skadi/{name[:3]}/{name}.hgt.gz"
                print(f"[srtm] Fetching {url}...", flush=True)
                t0 = time.time()
                req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
                try:
                    with urllib.request.urlopen(req, timeout=60) as r:
                        raw = gzip.decompress(r.read())
                    assert len(raw) == SAMP * SAMP * 2
                    hgt.write_bytes(raw)
                    print(f"  saved {hgt.name} in {time.time() - t0:.1f}s", flush=True)
                except urllib.error.HTTPError as err:
                    if err.code == 404:
                        # Ocean-only SRTM tile
                        print(f"  {name} is ocean-only (404) -> 0 m", flush=True)
                        tiles[(ilat, ilon)] = None
                        continue
                    raise
            arr = np.fromfile(hgt, dtype=">i2").reshape(SAMP, SAMP)
            tiles[(ilat, ilon)] = arr

    # Vectorized bilinear sample on the N x N game grid
    iz = np.arange(N, dtype=np.float64)
    ix = np.arange(N, dtype=np.float64)
    z_m = X0 + LAT * iz
    x_m = X0 + LAT * ix
    lats = CLAT - z_m / KZ  # shape (N,)
    lons = CLON + x_m / KX  # shape (N,)
    LAT2, LON2 = np.meshgrid(lats, lons, indexing="ij")  # [iz, ix]

    out = np.zeros((N, N), dtype=np.float64)
    for (ilat, ilon), arr in tiles.items():
        if arr is None:
            continue
        m = (np.floor(LAT2).astype(np.int64) == ilat) & (np.floor(LON2).astype(np.int64) == ilon)
        if not m.any():
            continue
        # Replace SRTM voids (-32768) cleanly with nearest valid neighbor
        valid = arr != -32768
        if not valid.all():
            if valid.any():
                _, idx_nn = distance_transform_edt(~valid, return_indices=True)
                arr_clean = arr[idx_nn[0], idx_nn[1]].astype(np.float64)
            else:
                arr_clean = np.zeros_like(arr, dtype=np.float64)
        else:
            arr_clean = arr.astype(np.float64)
        fy = ((ilat + 1.0) - LAT2[m]) * (SAMP - 1)
        fx = (LON2[m] - ilon) * (SAMP - 1)
        r0 = np.clip(np.floor(fy).astype(np.int64), 0, SAMP - 2)
        c0 = np.clip(np.floor(fx).astype(np.int64), 0, SAMP - 2)
        ty = fy - r0
        tx = fx - c0
        v00 = arr_clean[r0, c0]
        v10 = arr_clean[r0, c0 + 1]
        v01 = arr_clean[r0 + 1, c0]
        v11 = arr_clean[r0 + 1, c0 + 1]
        out[m] = (v00 * (1.0 - tx) + v10 * tx) * (1.0 - ty) + (v01 * (1.0 - tx) + v11 * tx) * ty

    T = np.maximum(out, 0.0).astype(np.float32)
    np.save(grid_path, T)
    dump_json(meta_path, sig)
    land_pct = 100.0 * float((T > 0.5).mean())
    print(f"[srtm] Sampled {N}x{N}: land={land_pct:.1f}%, min={T.min():.1f}m, max={T.max():.1f}m", flush=True)
    return T


# ---------------------------------------------------------------------------------------------- terrain math
def _cr(t):
    t2 = t * t
    t3 = t2 * t
    return (
        0.5 * (-t3 + 2.0 * t2 - t),
        0.5 * (3.0 * t3 - 5.0 * t2 + 2.0),
        0.5 * (-3.0 * t3 + 4.0 * t2 + t),
        0.5 * (t3 - t2),
    )


def height(T: np.ndarray, wx, wz) -> np.ndarray:
    """Catmull-Rom bicubic height (exact match to OsmWorld.height)."""
    wx = np.atleast_1d(np.asarray(wx, dtype=np.float64))
    wz = np.atleast_1d(np.asarray(wz, dtype=np.float64))
    fx = np.clip((wx - X0) / LAT, 0.0, N - 1.001)
    fz = np.clip((wz - X0) / LAT, 0.0, N - 1.001)
    ix = fx.astype(np.int64)
    iz = fz.astype(np.int64)
    wxs = _cr(fx - ix)
    wzs = _cr(fz - iz)
    h = np.zeros_like(fx)
    for j in range(4):
        row = np.clip(iz + j - 1, 0, N - 1)
        acc = np.zeros_like(fx)
        for i in range(4):
            acc += wxs[i] * T[row, np.clip(ix + i - 1, 0, N - 1)]
        h += wzs[j] * acc
    return h


def height_bilinear(T: np.ndarray, wx, wz) -> np.ndarray:
    """Bilinear terrain height (exact match to tools/validate_baked_map.py)."""
    wx = np.atleast_1d(np.asarray(wx, dtype=np.float64))
    wz = np.atleast_1d(np.asarray(wz, dtype=np.float64))
    fx = np.clip((wx - X0) / LAT, 0.0, N - 1.0)
    fz = np.clip((wz - X0) / LAT, 0.0, N - 1.0)
    ix = np.minimum(np.floor(fx).astype(np.int64), N - 2)
    iz = np.minimum(np.floor(fz).astype(np.int64), N - 2)
    tx = fx - ix
    tz = fz - iz
    return (T[iz, ix] * (1.0 - tx) + T[iz, ix + 1] * tx) * (1.0 - tz) + (T[iz + 1, ix] * (1.0 - tx) + T[iz + 1, ix + 1] * tx) * tz


def worst_gap(T: np.ndarray, wx, wz, target: np.ndarray) -> np.ndarray:
    a = target - height(T, wx, wz)
    b = target - height_bilinear(T, wx, wz)
    lo = np.minimum(a, b)
    return np.where(lo < 0.0, lo, 0.5 * (a + b))


def sea_mask(T: np.ndarray) -> np.ndarray:
    zero = T <= 0.0
    sea = np.zeros((N, N), dtype=bool)
    dq = deque()
    for i in range(N):
        for r, c in ((0, i), (N - 1, i), (i, 0), (i, N - 1)):
            if zero[r, c] and not sea[r, c]:
                sea[r, c] = True
                dq.append((r, c))
    while dq:
        r, c = dq.popleft()
        for rr, cc in ((r - 1, c), (r + 1, c), (r, c - 1), (r, c + 1)):
            if 0 <= rr < N and 0 <= cc < N and zero[rr, cc] and not sea[rr, cc]:
                sea[rr, cc] = True
                dq.append((rr, cc))
    return sea


# ---------------------------------------------------------------------------------------------- road building & cleaning
def _hlen(p: np.ndarray) -> np.ndarray:
    return np.hypot(np.diff(p[:, 0]), np.diff(p[:, 2]))


def _arc(p: np.ndarray) -> np.ndarray:
    return np.concatenate([[0.0], np.cumsum(_hlen(p))])


def resample_xz(xz: np.ndarray, step: float = ROAD_STEP) -> np.ndarray:
    xz = np.asarray(xz, dtype=np.float64)
    if len(xz) < 2:
        return xz.copy()
    seg = np.hypot(np.diff(xz[:, 0]), np.diff(xz[:, 1]))
    keep = np.concatenate([[True], seg >= 0.05])
    keep[-1] = True
    xz = xz[keep]
    if len(xz) < 2:
        return xz.copy()
    seg = np.hypot(np.diff(xz[:, 0]), np.diff(xz[:, 1]))
    s = np.concatenate([[0.0], np.cumsum(seg)])
    total = float(s[-1])
    if total < 0.05:
        return xz[[0, -1]].copy()
    count = max(1, int(round(total / step)))
    u = np.linspace(0.0, total, count + 1)
    out = np.column_stack([np.interp(u, s, xz[:, 0]), np.interp(u, s, xz[:, 1])])
    out[0] = xz[0]
    out[-1] = xz[-1]
    return out


def smooth_along_fast(s: np.ndarray, v: np.ndarray, sigma_m: float) -> np.ndarray:
    """Fast O(M) Gaussian along uniform-ish arc length s with odd reflection so endpoints stay exact."""
    m = len(v)
    if m < 3 or s[-1] <= 0.0 or sigma_m <= 1e-6:
        return v.copy()
    ds = float(s[-1]) / (m - 1)
    if ds <= 1e-6:
        return v.copy()
    sig = sigma_m / ds
    pad = min(m - 1, max(3, int(math.ceil(4.0 * sig))))
    # Odd reflection keeps endpoint values exact
    left = 2.0 * v[0] - v[pad:0:-1]
    right = 2.0 * v[-1] - v[-2:-pad - 2:-1]
    ve = np.concatenate([left, v, right])
    sm = gaussian_filter1d(ve, sigma=sig, mode="nearest")
    out = sm[pad:pad + m].copy()
    out[0] = v[0]
    out[-1] = v[-1]
    return out


def kink_points(p: np.ndarray, deg: float, max_travel: float = KINK_TRAVEL_M) -> np.ndarray:
    v = np.diff(p[:, [0, 2]], axis=0)
    L = np.hypot(v[:, 0], v[:, 1])
    ok = (L[:-1] > 1e-6) & (L[1:] > 1e-6)
    cosang = np.ones(len(L) - 1)
    cosang[ok] = (v[:-1, 0][ok] * v[1:, 0][ok] + v[:-1, 1][ok] * v[1:, 1][ok]) / (L[:-1][ok] * L[1:][ok])
    ang = np.degrees(np.arccos(np.clip(cosang, -1.0, 1.0)))
    return np.flatnonzero(ok & (ang > deg) & ((L[:-1] + L[1:]) < max_travel)) + 1


def unkink(p: np.ndarray) -> int:
    if len(p) < 3:
        return 0
    for it in range(60):
        idx = kink_points(p, KINK_DEG - 3.0, KINK_TRAVEL_M + 2.0)
        if len(idx) == 0:
            return 0
        q = p.copy()
        w = 1 + it // 4
        for k in idx:
            for j in range(max(1, k - w), min(len(p) - 2, k + w) + 1):
                q[j, [0, 2]] = 0.25 * p[j - 1, [0, 2]] + 0.5 * p[j, [0, 2]] + 0.25 * p[j + 1, [0, 2]]
                q[j, 0] = min(max(q[j, 0], -HALF), HALF)
                q[j, 2] = min(max(q[j, 2], -HALF), HALF)
        p[:] = q
    return len(kink_points(p, KINK_DEG, KINK_TRAVEL_M))


def road_type(hw: str, mean_elev: float) -> str:
    if hw in ("motorway", "trunk"):
        return "highway"
    if hw.endswith("_link"):
        return "ramp"
    if mean_elev > MOUNTAIN_ROAD_M:
        return "mountain"
    if hw in ("primary", "secondary", "tertiary"):
        return "country"
    if hw in ("residential", "living_street"):
        return "city"
    return "rural"


def components(nn: int, E):
    parent = list(range(nn))

    def find(x):
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    for e in E:
        ra, rb = find(e["a"]), find(e["b"])
        if ra != rb:
            parent[ra] = rb
    comp = [find(i) for i in range(nn)]
    ne = {}
    for e in E:
        ne[comp[e["a"]]] = ne.get(comp[e["a"]], 0) + 1
    return comp, ne


def lipschitz_env(y: np.ndarray, nbrs) -> np.ndarray:
    dist = y.astype(np.float64).tolist()
    heap = [(d, i) for i, d in enumerate(dist)]
    heapq.heapify(heap)
    while heap:
        d, i = heapq.heappop(heap)
        if d > dist[i]:
            continue
        for j, w in nbrs[i]:
            nd = d + w
            if nd < dist[j]:
                dist[j] = nd
                heapq.heappush(heap, (nd, j))
    return np.asarray(dist, dtype=np.float64)


class PointGraph:
    def __init__(self, nn: int, E):
        self.vid = []
        nxt = nn
        for e in E:
            k = len(e["pts"]) - 2
            self.vid.append(np.concatenate([[e["a"]], np.arange(nxt, nxt + k), [e["b"]]]).astype(np.int64))
            nxt += k
        self.n = nxt

    def scatter(self, ys) -> np.ndarray:
        v = np.zeros(self.n, dtype=np.float64)
        cnt = np.zeros(self.n, dtype=np.float64)
        for ids, y in zip(self.vid, ys):
            v[ids] += y
            cnt[ids] += 1.0
        return np.where(cnt > 0.0, v / np.maximum(cnt, 1.0), 0.0)

    def gather(self, v: np.ndarray):
        return [v[ids].copy() for ids in self.vid]

    def nbrs(self, E, g_edge):
        nb = [[] for _ in range(self.n)]
        for e, ids, g in zip(E, self.vid, g_edge):
            d = _hlen(e["pts"]) * g
            for k in range(len(d)):
                a, b = int(ids[k]), int(ids[k + 1])
                w = float(d[k])
                nb[a].append((b, w))
                nb[b].append((a, w))
        return nb


def limit_grades(E, G: PointGraph, ys, g_edge, sigma: float):
    nb = G.nbrs(E, g_edge)

    def env(v):
        return 0.5 * (lipschitz_env(v, nb) - lipschitz_env(-v, nb))

    v = env(G.scatter(ys))
    sm = [smooth_along_fast(_arc(e["pts"]), y, sigma) for e, y in zip(E, G.gather(v))]
    v2 = env(G.scatter(sm))
    out = G.gather(v2)
    for idx, (e, y, g) in enumerate(zip(E, out, g_edge)):
        if len(y) < 4:
            continue
        ys_pol = smooth_along_fast(_arc(e["pts"]), y, sigma * 0.5)
        ys_pol[0] = y[0]
        ys_pol[-1] = y[-1]
        d = _hlen(e["pts"])
        m = d > 0.01
        if m.any() and float((np.abs(np.diff(ys_pol))[m] / d[m]).max()) <= g:
            out[idx] = ys_pol
    return out


def spread_residual(px: np.ndarray, pz: np.ndarray, res: np.ndarray, radial_m: float = CONFORM_RADIAL_M, damp: float = 0.25) -> np.ndarray:
    cutoff = radial_m * 2.75
    K = int(math.ceil(cutoff / LAT)) + 1
    fxi, fzi = (px - X0) / LAT, (pz - X0) / LAT
    bx, bz = np.floor(fxi).astype(np.int64), np.floor(fzi).astype(np.int64)
    num = np.zeros(N * N, dtype=np.float64)
    den = np.zeros(N * N, dtype=np.float64)
    inv_2s2 = 0.5 / (radial_m * radial_m)
    cut2 = cutoff * cutoff
    for dz in range(-K, K + 2):
        for dx in range(-K, K + 2):
            cx, cz = bx + dx, bz + dz
            ok = (cx >= 0) & (cx < N) & (cz >= 0) & (cz < N)
            if not ok.any():
                continue
            ddx = (cx[ok] - fxi[ok]) * LAT
            ddz = (cz[ok] - fzi[ok]) * LAT
            d2 = ddx * ddx + ddz * ddz
            m = d2 < cut2
            if not m.any():
                continue
            q = d2[m] / cut2
            w = np.exp(-d2[m] * inv_2s2) * (1.0 - q) ** 2
            idx = cz[ok][m] * N + cx[ok][m]
            num += np.bincount(idx, weights=w * res[ok][m], minlength=N * N)
            den += np.bincount(idx, weights=w, minlength=N * N)
    return (num / (den + damp)).reshape(N, N)


def conform_terrain(T0: np.ndarray, E, target, sea_orig: np.ndarray):
    px = np.concatenate([e["pts"][:, 0] for e in E])
    pz = np.concatenate([e["pts"][:, 2] for e in E])
    tt = np.concatenate(target)
    land = ~sea_orig
    T = T0.astype(np.float64).copy()

    r0 = [t - height(T, e["pts"][:, 0], e["pts"][:, 2]) for e, t in zip(E, target)]
    rs = np.concatenate([smooth_along_fast(_arc(e["pts"]), r, RESIDUAL_SIGMA_M) for e, r in zip(E, r0)])
    T = np.where(land, np.maximum(T + spread_residual(px, pz, rs, radial_m=CONFORM_RADIAL_M * 1.15, damp=0.25), 0.3), 0.0)

    hist = []
    for it in range(CONFORM_ITERS):
        res = worst_gap(T, px, pz, tt)
        hist.append((float(np.abs(res).mean()), float(np.abs(res).max())))
        rad = CONFORM_RADIAL_M if it < CONFORM_ITERS - 4 else CONFORM_RADIAL_M * 0.75
        damp = 0.20 if it < CONFORM_ITERS - 4 else 0.06
        T = np.where(land, np.maximum(T + 0.85 * spread_residual(px, pz, res, radial_m=rad, damp=damp), 0.3), 0.0)

    # Targeted anti-burial pass
    fx = np.clip((px - X0) / LAT, 0.0, N - 1.001)
    fz = np.clip((pz - X0) / LAT, 0.0, N - 1.001)
    ix = np.minimum(np.floor(fx).astype(np.int64), N - 2)
    iz = np.minimum(np.floor(fz).astype(np.int64), N - 2)
    tx, tz = fx - ix, fz - iz
    c_weights = [
        (iz, ix, (1.0 - tx) * (1.0 - tz)),
        (iz, ix + 1, tx * (1.0 - tz)),
        (iz + 1, ix, (1.0 - tx) * tz),
        (iz + 1, ix + 1, tx * tz),
    ]
    road_y = tt + ROAD_LIFT
    for _ in range(12):
        h_max = np.maximum(height(T, px, pz), height_bilinear(T, px, pz))
        excess = h_max - (road_y - 0.15)
        bad = excess > 0.0
        if not bad.any():
            break
        drop = np.zeros((N, N), dtype=np.float64)
        for cz, cx, cw in c_weights:
            m = bad & (cw > 0.05) & land[cz, cx]
            if m.any():
                need = np.minimum(excess[m] * np.minimum(cw[m] * 1.5, 1.0), excess[m])
                np.maximum.at(drop, (cz[m], cx[m]), need)
        if float(drop.max()) < 1e-4:
            break
        T = np.where(land, np.maximum(T - drop, 0.3), 0.0)

    res = worst_gap(T, px, pz, tt)
    hist.append((float(np.abs(res).mean()), float(np.abs(res).max())))
    return T.astype(np.float32), hist


def road_grade_max(p: np.ndarray) -> float:
    d = _hlen(p)
    m = d > 0.01
    return float((np.abs(np.diff(p[:, 1]))[m] / d[m]).max()) if m.any() else 0.0


def pick_straight_highway_spawn(nodes_out, edges_out, oneway_flags):
    """Pick spawn on a wide, long straightaway of a highway (motorway/trunk), far from junctions (>= 400 m)
    and window edges (>= 4 km), facing along the longest straight stretch ahead (respecting oneway).
    """
    nn = len(nodes_out)
    deg = [0] * nn
    adj = [[] for _ in range(nn)]
    for i, e in enumerate(edges_out):
        deg[e["a"]] += 1
        deg[e["b"]] += 1
        adj[e["a"]].append(i)
        adj[e["b"]].append(i)

    junc_pts = np.array([[nodes_out[n]["p"][0], nodes_out[n]["p"][2]] for n in range(nn) if deg[n] >= 3], dtype=np.float64)
    junc_tree = cKDTree(junc_pts) if len(junc_pts) else None

    def ang_diff(a, b):
        return abs((b - a + 180.0) % 360.0 - 180.0)

    def walk_straight_ahead(ei: int, k: int, direction: int, max_deg: float = 7.0) -> float:
        """Walk forward along highway chain from (ei, k) in direction (+1 or -1) while heading stays within max_deg."""
        p = np.asarray(edges_out[ei]["pts"], dtype=np.float64)
        k2 = min(k + 5, len(p) - 1) if direction > 0 else max(k - 5, 0)
        if k2 == k:
            return 0.0
        ref_h = math.degrees(math.atan2(p[k2, 2] - p[k, 2], p[k2, 0] - p[k, 0]))
        total = 0.0
        cur_e, cur_d = ei, direction
        visited = {ei}
        start_idx = k
        while True:
            pts = np.asarray(edges_out[cur_e]["pts"], dtype=np.float64)
            idxs = range(start_idx, len(pts) - 1) if cur_d > 0 else range(start_idx, 0, -1)
            stopped = False
            step_acc = 0.0
            anchor = pts[start_idx]
            for j in idxs:
                jn = j + 1 if cur_d > 0 else j - 1
                dx = pts[jn, 0] - pts[j, 0]
                dz = pts[jn, 2] - pts[j, 2]
                seg = math.hypot(dx, dz)
                step_acc += seg
                if step_acc >= 80.0:
                    ch = math.degrees(math.atan2(pts[jn, 2] - anchor[2], pts[jn, 0] - anchor[0]))
                    if ang_diff(ref_h, ch) > max_deg:
                        stopped = True
                        break
                    total += step_acc
                    step_acc = 0.0
                    anchor = pts[jn]
            if stopped:
                break
            total += step_acc
            end_node = edges_out[cur_e]["b"] if cur_d > 0 else edges_out[cur_e]["a"]
            # Follow best collinear highway continuation
            best_nxt = None
            for ne in adj[end_node]:
                if ne in visited or edges_out[ne]["type"] != "highway":
                    continue
                nd = 1 if edges_out[ne]["a"] == end_node else -1
                np_pts = np.asarray(edges_out[ne]["pts"], dtype=np.float64)
                j2 = min(5, len(np_pts) - 1) if nd > 0 else max(len(np_pts) - 6, 0)
                j0 = 0 if nd > 0 else len(np_pts) - 1
                nh = math.degrees(math.atan2(np_pts[j2, 2] - np_pts[j0, 2], np_pts[j2, 0] - np_pts[j0, 0]))
                ad = ang_diff(ref_h, nh)
                if ad <= max_deg and (best_nxt is None or ad < best_nxt[0]):
                    best_nxt = (ad, ne, nd)
            if best_nxt is None:
                break
            _, cur_e, cur_d = best_nxt
            visited.add(cur_e)
            start_idx = 0 if cur_d > 0 else len(edges_out[cur_e]["pts"]) - 1
        return total

    best = None  # (score, ei, k, direction, ahead_m, jdist)
    margin = 4000.0
    for i, e in enumerate(edges_out):
        if e["type"] != "highway" or e["width"] < 16.0:
            continue
        p = np.asarray(e["pts"], dtype=np.float64)
        if len(p) < 30 or p[:, 1].min() < 2.0:
            continue
        # Sample candidate indices every ~250 m along this highway edge
        step_k = max(1, int(round(250.0 / ROAD_STEP)))
        ow = oneway_flags[i] if i < len(oneway_flags) else ""
        dirs = [1] if ow in ("yes", "1", "true") else ([-1] if ow == "-1" else [1, -1])
        for k in range(10, len(p) - 10, step_k):
            x, y, z = p[k]
            if abs(x) > HALF - margin or abs(z) > HALF - margin:
                continue
            jdist = float(junc_tree.query([x, z])[0]) if junc_tree is not None else 9999.0
            if jdist < 400.0:
                continue
            for d in dirs:
                ahead = walk_straight_ahead(i, k, d, max_deg=6.0)
                if ahead < 2000.0:
                    continue
                # Prefer huge straight ahead, wide motorway (22m), and moderately central location
                center_bonus = 1.0 - 0.15 * (math.hypot(x, z) / HALF)
                width_bonus = 1.15 if e["width"] >= 20.0 else 1.0
                score = ahead * width_bonus * center_bonus
                if best is None or score > best[0]:
                    best = (score, i, k, d, ahead, jdist)

    if best is None:
        # Fallback: relax junction distance to 220 m and any highway/country edge
        for i, e in enumerate(edges_out):
            if e["type"] not in ("highway", "country"):
                continue
            p = np.asarray(e["pts"], dtype=np.float64)
            if len(p) < 10 or p[:, 1].min() < 1.5:
                continue
            k = len(p) // 2
            x, y, z = p[k]
            jdist = float(junc_tree.query([x, z])[0]) if junc_tree is not None else 9999.0
            if jdist < 220.0:
                continue
            ahead = walk_straight_ahead(i, k, 1, max_deg=10.0)
            score = ahead + (5000.0 if e["type"] == "highway" else 0.0)
            if best is None or score > best[0]:
                best = (score, i, k, 1, ahead, jdist)

    _, ei, k, d, ahead, jdist = best
    p = np.asarray(edges_out[ei]["pts"], dtype=np.float64)
    seg3 = np.linalg.norm(np.diff(p, axis=0), axis=1)
    arc3 = np.concatenate([[0.0], np.cumsum(seg3)])
    k = int(min(max(k, 1), len(p) - 2))
    fx = (p[k + 1, 0] - p[k - 1, 0]) * d
    fz = (p[k + 1, 2] - p[k - 1, 2]) * d
    yaw = math.degrees(math.atan2(-fx, -fz))
    spawn = {"edge": ei, "s": round(float(arc3[k]), 2), "dir": int(d)}
    return spawn, yaw, edges_out[ei]["name"], ahead, jdist, p[k]


def build_and_fix_roads(osm: dict, T0: np.ndarray, sea_orig: np.ndarray):
    t0 = time.time()
    raw_nodes = {int(k): (float(v[0]), float(v[1])) for k, v in osm["nodes"].items()}

    # 1. clip ways to runs of consecutive in-window nodes
    runs = []
    for rw in osm["roads"]:
        cur = []
        for nid in rw["nodes"]:
            p = raw_nodes.get(nid)
            if p is not None and inside(p[0], p[1]):
                if not cur or cur[-1] != nid:
                    cur.append(nid)
            else:
                if len(cur) >= 2:
                    runs.append((rw, cur))
                cur = []
        if len(cur) >= 2:
            runs.append((rw, cur))

    # 2. graph nodes at run ends + shared nodes
    use = {}
    for _, ids in runs:
        for nid in ids:
            use[nid] = use.get(nid, 0) + 1
        use[ids[0]] += 2
        use[ids[-1]] += 2

    # 3. cut runs into edges (split loops at midpoint)
    pieces = []
    for rw, ids in runs:
        cuts = [0] + [i for i in range(1, len(ids) - 1) if use[ids[i]] >= 2] + [len(ids) - 1]
        for c0, c1 in zip(cuts[:-1], cuts[1:]):
            if ids[c0] == ids[c1]:
                if c1 - c0 < 4:
                    continue
                mid = (c0 + c1) // 2
                mk = ("mid", rw["id"], mid)
                pieces.append((rw, ids[c0], mk, [raw_nodes[i] for i in ids[c0:mid + 1]]))
                pieces.append((rw, mk, ids[c1], [raw_nodes[i] for i in ids[mid:c1 + 1]]))
            else:
                pieces.append((rw, ids[c0], ids[c1], [raw_nodes[i] for i in ids[c0:c1 + 1]]))

    nodes_xz = {}
    node_order = []
    E = []
    for rw, ka, kb, xz_list in pieces:
        xz = resample_xz(np.asarray(xz_list, dtype=np.float64), ROAD_STEP)
        if len(xz) < 2:
            continue
        xz[0] = xz_list[0]
        xz[-1] = xz_list[-1]
        y = height(T0, xz[:, 0], xz[:, 1]) + ROAD_LIFT
        hw = rw["hw"]
        t = road_type(hw, float(y.mean()))
        E.append({
            "ka": ka, "kb": kb, "hw": hw, "type": t,
            "name": rw["name"], "oneway": rw["oneway"],
            "width": WIDTH.get(hw, DEFAULT_WIDTH),
            "bridge": rw["bridge"], "tunnel": rw["tunnel"],
            "pts": np.column_stack([xz[:, 0], y, xz[:, 1]]),
        })
        for key, p in ((ka, xz_list[0]), (kb, xz_list[-1])):
            if key not in nodes_xz:
                nodes_xz[key] = p
                node_order.append(key)

    index = {k: i for i, k in enumerate(node_order)}
    node_xz = np.array([nodes_xz[k] for k in node_order], dtype=np.float64)
    for e in E:
        e["a"] = index[e["ka"]]
        e["b"] = index[e["kb"]]

    # 4. deduplicate (a, b) pairs (keep higher-class or longer/more-detailed edge)
    class_rank = {"highway": 4, "ramp": 3, "country": 2, "mountain": 2, "city": 1, "rural": 0}
    best_pair = {}
    for i, e in enumerate(E):
        if e["a"] == e["b"]:
            continue
        key = (min(e["a"], e["b"]), max(e["a"], e["b"]))
        score = (class_rank.get(e["type"], 0), len(e["pts"]))
        if key not in best_pair or score > best_pair[key][0]:
            best_pair[key] = (score, i)
    keep = sorted(v[1] for v in best_pair.values())
    n_dup = len(E) - len(keep)
    E = [E[i] for i in keep]

    # 5. unkink & resample uniformly
    n_kinked = 0
    kinks_left = 0
    for e in E:
        p = e["pts"]
        if len(kink_points(p, KINK_DEG, KINK_TRAVEL_M)):
            n_kinked += 1
        unkink(p)
        xz_res = resample_xz(p[:, [0, 2]], ROAD_STEP)
        xz_res[0] = node_xz[e["a"]]
        xz_res[-1] = node_xz[e["b"]]
        y_res = height(T0, xz_res[:, 0], xz_res[:, 1]) + ROAD_LIFT
        p_new = np.column_stack([xz_res[:, 0], y_res, xz_res[:, 1]])
        kinks_left += unkink(p_new)
        e["pts"] = p_new
    print(f"[roads] Built {len(E)} edges (removed {n_dup} dups), unkinked {n_kinked} ({kinks_left} left) in {time.time() - t0:.1f}s", flush=True)

    # 6. link isolated components via cKDTree
    nn = len(node_order)
    comp, ne = components(nn, E)
    main_c = max(ne, key=lambda c: ne[c])
    used_nodes = sorted({e["a"] for e in E} | {e["b"] for e in E})
    main_list = [i for i in used_nodes if comp[i] == main_c]
    linked_cnt = 0
    # Process components closest to main first
    other_comps = sorted([c for c in ne if c != main_c], key=lambda c: (-ne[c], c))
    main_arr = np.array(main_list, dtype=np.int64)
    tree = cKDTree(node_xz[main_arr])
    for c in other_comps:
        cn = np.array([i for i in used_nodes if comp[i] == c], dtype=np.int64)
        dists, idxs = tree.query(node_xz[cn], k=1)
        order = np.argsort(dists)[:5]
        for o in order:
            gap = float(dists[o])
            if gap >= LINK_MAX_GAP_M:
                break
            a = int(cn[o])
            b = int(main_arr[idxs[o]])
            xz_link = resample_xz(np.array([node_xz[a], node_xz[b]], dtype=np.float64), ROAD_STEP)
            th = height(T0, xz_link[:, 0], xz_link[:, 1])
            if float(th.min()) <= 0.05:
                continue
            lp = np.column_stack([xz_link[:, 0], th + ROAD_LIFT, xz_link[:, 1]])
            gr = road_grade_max(np.column_stack([xz_link[:, 0], smooth_along_fast(_arc(lp), lp[:, 1], PROFILE_SIGMA_M), xz_link[:, 1]]))
            if gr > LINK_MAX_GRADE:
                continue
            E.append({
                "a": a, "b": b, "type": "rural", "hw": "unclassified", "name": "connector",
                "oneway": "", "width": DEFAULT_WIDTH, "bridge": False, "tunnel": False, "pts": lp,
            })
            linked_cnt += 1
            break
    print(f"[roads] Linked {linked_cnt} of {len(other_comps)} isolated components", flush=True)

    # 7. grade-limited vertical profile
    t1 = time.time()
    G = PointGraph(nn, E)
    nat = [height(T0, e["pts"][:, 0], e["pts"][:, 2]) + ROAD_LIFT for e in E]
    g_edge = [GRADE_PREF.get(e["type"], GRADE_DEFAULT) for e in E]
    y1 = limit_grades(E, G, nat, g_edge, PROFILE_SIGMA_M)
    print(f"[roads] Grade limiting pass 1 ({G.n} pts) in {time.time() - t1:.1f}s", flush=True)

    # 8. conform terrain + recompute road y + re-limit + polish terrain
    t2 = time.time()
    T, hist1 = conform_terrain(T0, E, [y - ROAD_LIFT for y in y1], sea_orig)
    cur = [
        np.maximum(height(T, e["pts"][:, 0], e["pts"][:, 2]), height_bilinear(T, e["pts"][:, 0], e["pts"][:, 2])) + ROAD_LIFT
        for e in E
    ]
    y2 = limit_grades(E, G, cur, g_edge, PROFILE_SIGMA_M)
    for e, y in zip(E, y2):
        e["pts"][:, 1] = y
    T, hist2 = conform_terrain(T, E, [e["pts"][:, 1] - ROAD_LIFT for e in E], sea_orig)
    print(
        f"[roads] Terrain conform in {time.time() - t2:.1f}s: "
        f"pass1 |gap| {hist1[0][0]:.2f}/{hist1[0][1]:.2f} -> {hist1[-1][0]:.2f}/{hist1[-1][1]:.2f} m; "
        f"polish {hist2[-1][0]:.2f}/{hist2[-1][1]:.2f} m",
        flush=True,
    )

    # 9. compact nodes + finalize JSON dicts
    used = sorted({e["a"] for e in E} | {e["b"] for e in E})
    remap = {o: i for i, o in enumerate(used)}
    nodes_out = [
        {"p": [round(float(node_xz[o, 0]), 2), 0.0, round(float(node_xz[o, 1]), 2)], "kind": "normal", "radius": 0.0}
        for o in used
    ]
    for e in E:
        e["a"], e["b"] = remap[e["a"]], remap[e["b"]]
        for key, row in (("a", 0), ("b", -1)):
            q = nodes_out[e[key]]["p"]
            q[1] = round(float(e["pts"][row, 1]), 2)
            e["pts"][row] = q

    edges_out = []
    oneway_flags = []
    km_by_type = defaultdict(float)
    for e in E:
        pts = [[round(float(r[0]), 2), round(float(r[1]), 2), round(float(r[2]), 2)] for r in e["pts"]]
        pts[0] = list(nodes_out[e["a"]]["p"])
        pts[-1] = list(nodes_out[e["b"]]["p"])
        d = {
            "a": e["a"], "b": e["b"], "type": e["type"], "kind": "road", "elevated": False,
            "width": e["width"], "name": e["name"], "dense": True, "pts": pts,
        }
        arr = np.asarray(pts, dtype=np.float64)
        km_by_type[e["type"]] += float(_arc(arr)[-1]) / 1000.0
        if road_grade_max(arr) > GRADE_HARD:
            d["grade_exception"] = True
        edges_out.append(d)
        oneway_flags.append(e["oneway"])

    spawn, yaw, sp_name, ahead_m, jdist, sp_pt = pick_straight_highway_spawn(nodes_out, edges_out, oneway_flags)
    total_km = sum(km_by_type.values())
    print(
        f"[roads] Final: {len(nodes_out)} nodes, {len(edges_out)} edges, {total_km:.1f} km "
        f"(highway={km_by_type['highway']:.1f}, country={km_by_type['country']:.1f}, "
        f"city={km_by_type['city']:.1f}, rural={km_by_type['rural']:.1f}, ramp={km_by_type['ramp']:.1f}, mtn={km_by_type['mountain']:.1f})",
        flush=True,
    )
    print(
        f"[spawn] edge={spawn['edge']} '{sp_name}' s={spawn['s']} dir={spawn['dir']} yaw={yaw:.1f} "
        f"pos=({sp_pt[0]:.1f},{sp_pt[1]:.1f},{sp_pt[2]:.1f}) straight_ahead={ahead_m / 1000:.2f} km junc_dist={jdist:.0f} m",
        flush=True,
    )
    return T, nodes_out, edges_out, spawn, yaw, total_km, dict(km_by_type)


# ---------------------------------------------------------------------------------------------- buildings
def building_height(b: dict) -> float:
    h = b.get("h", "")
    if h:
        try:
            v = float(str(h).lower().replace("m", "").replace(",", ".").strip())
            if 2.0 <= v <= 120.0:
                return v
        except ValueError:
            pass
    lv = b.get("lv", "")
    if lv:
        try:
            v = float(str(lv).replace(",", ".").strip())
            if 0.5 <= v <= 40.0:
                return max(3.0, round(v * 3.0 + 1.0, 1))
        except ValueError:
            pass
    return BUILDING_HEIGHT.get(b.get("b", ""), BUILDING_DEFAULT_HEIGHT)


def build_buildings(osm: dict):
    bld = {}
    count = 0
    for b in osm["buildings"]:
        pts = b["pts"]
        if len(pts) > 1 and pts[0] == pts[-1]:
            pts = pts[:-1]
        if len(pts) < 3:
            continue
        area = 0.0
        for i in range(len(pts)):
            x1, z1 = pts[i]
            x2, z2 = pts[(i + 1) % len(pts)]
            area += x1 * z2 - x2 * z1
        if abs(area) < 2.0 * BUILDING_MIN_AREA:
            continue
        if area < 0:
            pts = pts[::-1]
        cx = sum(p[0] for p in pts) / len(pts)
        cz = sum(p[1] for p in pts) / len(pts)
        key = "%d,%d" % (math.floor(cx / TILE), math.floor(cz / TILE))
        flat = []
        for p in pts:
            flat += [p[0], p[1]]
        bld.setdefault(key, []).append([round(building_height(b), 1), BUILDING_STYLE, flat])
        count += 1
    return bld, count


# ---------------------------------------------------------------------------------------------- rasters & weights
def smoothstep(e0: float, e1: float, x: np.ndarray) -> np.ndarray:
    t = np.clip((x - e0) / (e1 - e0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def fill_poly_mask(mask: np.ndarray, pts) -> None:
    a = np.asarray(pts, dtype=np.float64)
    if len(a) < 3:
        return
    g = np.column_stack([(a[:, 0] - X0) / LAT, (a[:, 1] - X0) / LAT])
    j0 = max(int(math.ceil(float(g[:, 1].min()))), 0)
    j1 = min(int(math.ceil(float(g[:, 1].max()))) - 1, N - 1)
    if j1 < j0:
        return
    diff = np.zeros((j1 - j0 + 1, N + 1), dtype=np.int32)
    p0 = g
    p1 = np.roll(g, -1, axis=0)
    for (u0, v0), (u1, v1) in zip(p0, p1):
        if v0 == v1:
            continue
        lo, hi = (v0, v1) if v0 < v1 else (v1, v0)
        ja = max(int(math.ceil(lo)), j0)
        jb = min(int(math.ceil(hi)) - 1, j1)
        if jb < ja:
            continue
        js = np.arange(ja, jb + 1)
        u = u0 + (js - v0) * (u1 - u0) / (v1 - v0)
        i0 = np.clip(np.ceil(u), 0, N).astype(np.int64)
        np.add.at(diff, (js - j0, i0), 1)
    mask[j0:j1 + 1] |= (np.cumsum(diff, axis=1)[:, :N] % 2) == 1


def make_weights(T: np.ndarray, sea: np.ndarray, osm: dict) -> np.ndarray:
    city_m = np.zeros((N, N), dtype=bool)
    forest_m = np.zeros((N, N), dtype=bool)
    for lu in osm["landuse"]:
        fill_poly_mask(city_m if lu["k"] == "city" else forest_m, lu["pts"])

    R = int(math.ceil(PLACE_RADIUS_M / LAT)) + 1
    for pl in osm["places"]:
        ci, cj = (pl["x"] - X0) / LAT, (pl["z"] - X0) / LAT
        i0, i1 = max(int(ci) - R, 0), min(int(ci) + R + 1, N)
        j0, j1 = max(int(cj) - R, 0), min(int(cj) + R + 1, N)
        if i1 <= i0 or j1 <= j0:
            continue
        ii, jj = np.meshgrid(np.arange(i0, i1), np.arange(j0, j1))
        city_m[j0:j1, i0:i1] |= np.hypot((ii - ci) * LAT, (jj - cj) * LAT) <= PLACE_RADIUS_M

    e = T.astype(np.float64)
    land = (~sea).astype(np.float64)
    gz, gx = np.gradient(e, LAT)
    slope = np.hypot(gx, gz)

    city = np.clip(gaussian_filter(city_m * land, sigma=BLUR_SIGMA, mode="nearest"), 0.0, 1.0)
    forest = np.clip(gaussian_filter(forest_m * land, sigma=BLUR_SIGMA, mode="nearest"), 0.0, 1.0)
    mountain = np.clip(gaussian_filter(np.maximum(smoothstep(280.0, 420.0, e), smoothstep(0.24, 0.42, slope)) * land, sigma=BLUR_SIGMA, mode="nearest"), 0.0, 1.0)
    hills_elev = smoothstep(80.0, 150.0, e) * (1.0 - smoothstep(280.0, 420.0, e))
    hills = np.clip(gaussian_filter(hills_elev * smoothstep(0.06, 0.22, slope) * land, sigma=BLUR_SIGMA, mode="nearest"), 0.0, 1.0)
    if sea.any():
        dist_m = distance_transform_edt(~sea) * LAT
        coast = np.clip(gaussian_filter(np.clip(1.0 - dist_m / COAST_RANGE_M, 0.0, 1.0), sigma=BLUR_SIGMA, mode="nearest"), 0.0, 1.0)
    else:
        coast = np.zeros((N, N), dtype=np.float64)

    if ARID_BIOME:
        # Open arid desert lowlands & dunes; oasis/farmland stays green (forest), mountains stay rock, coast stays beach
        arid_base = land * (1.0 - np.clip(city + forest + mountain + coast, 0.0, 1.0)) * (1.0 - 0.5 * hills)
        desert = np.clip(gaussian_filter(arid_base * 0.90, sigma=BLUR_SIGMA, mode="nearest"), 0.0, 1.0)
    else:
        desert = np.zeros((N, N), dtype=np.float64)

    planes = [city, forest, desert, mountain, hills, coast]
    return np.stack([np.clip(np.round(p * 255.0), 0, 255).astype(np.uint8) for p in planes])


def sea_polygons(sea: np.ndarray):
    rects = []
    active = {}

    def edge(i):
        return max(min(X0 + LAT * i, HALF), -HALF)

    def close(key, j_first, j_last):
        i0, i1 = key
        xa, xb = edge(i0 - 0.5), edge(i1 + 0.5)
        za, zb = edge(j_first - 0.5), edge(j_last + 0.5)
        rects.append([[round(xa, 1), round(za, 1)], [round(xb, 1), round(za, 1)], [round(xb, 1), round(zb, 1)], [round(xa, 1), round(zb, 1)]])

    for j in range(N):
        row = sea[j]
        d = np.diff(np.concatenate([[0], row.astype(np.int8), [0]]))
        starts = np.flatnonzero(d == 1)
        ends = np.flatnonzero(d == -1) - 1
        cur = {(int(s), int(e)) for s, e in zip(starts, ends)}
        for key in sorted(set(active) - cur):
            close(key, active.pop(key), j - 1)
        for key in sorted(cur - set(active)):
            active[key] = j
    for key in sorted(active):
        close(key, active[key], N - 1)
    return rects


def build_labels_and_petrol(osm: dict, T: np.ndarray):
    # Deduplicated place labels for FullMap / HUD
    seen = set()
    labels = []
    # Prefer cities/towns first
    rank = {"city": 0, "town": 1, "suburb": 2, "village": 3}
    for pl in sorted(osm["places"], key=lambda p: (rank.get(p["place"], 9), p["name"])):
        nm = pl["name"].strip()
        if not nm:
            continue
        key = nm.upper()
        if key in seen:
            continue
        seen.add(key)
        labels.append({
            "name": key,
            "pos": [round(float(pl["x"]), 1), round(float(pl["z"]), 1)],
            "region": MAP_ID,
            "major": pl["place"] in ("city", "town"),
        })
        if len(labels) >= 40:
            break

    petrol = []
    for f in osm["fuel"][:80]:
        y = float(height(T, f["x"], f["z"])[0])
        if y < 1.0:
            continue
        petrol.append({
            "name": f["name"] or "Fuel",
            "pos": [round(float(f["x"]), 1), round(y, 2), round(float(f["z"]), 1)],
            "yaw": 0.0,
            "region": MAP_ID,
        })
    return labels, petrol


# ---------------------------------------------------------------------------------------------- main
def main() -> int:
    t_start = time.time()
    OUT.mkdir(parents=True, exist_ok=True)
    osm = ensure_osm_window()
    T0 = ensure_srtm_grid()
    sea_orig = sea_mask(T0)

    T, nodes, edges, spawn, yaw, total_km, km_by_type = build_and_fix_roads(osm, T0, sea_orig)

    T.astype("<f4").tofile(OUT / "terrain.bin")
    print(f"[out] terrain.bin  {N}x{N} float32 LE  min={T.min():.1f} max={T.max():.1f} m", flush=True)

    dump_json(OUT / "network.json", {"nodes": nodes, "edges": edges, "spawn": spawn})
    print(f"[out] network.json {len(nodes)} nodes, {len(edges)} edges, {total_km:.1f} km", flush=True)

    bld, n_b = build_buildings(osm)
    dump_json(OUT / "buildings.json", bld)
    print(f"[out] buildings.json {n_b} footprints in {len(bld)} tiles", flush=True)

    sea = sea_mask(T) if bool(((T <= 0.0) != (T0 <= 0.0)).any()) else sea_orig
    W = make_weights(T, sea, osm)
    W.tofile(OUT / "weights.bin")
    names = ["city", "forest", "desert", "mountain", "hills", "coast"]
    print("[out] weights.bin  mean: " + ", ".join(f"{nm}={float(W[i].mean()) / 255.0:.3f}" for i, nm in enumerate(names)), flush=True)

    rects = sea_polygons(sea)
    labels, petrol = build_labels_and_petrol(osm, T)
    default_spawn = {"edge": spawn["edge"], "s": spawn["s"], "id": "cruise_spawn", "region": MAP_ID, "yaw": round(yaw, 1)}
    meta = {
        "n": N, "lattice": LAT, "origin": X0,
        "regions": [{"id": MAP_ID, "name": MAP_NAME, "bounds": [X0, X0, HALF, HALF]}],
        "spawns": [], "petrol": petrol, "landmarks": [], "water": [], "sea": rects, "labels": labels,
        "default_spawn": default_spawn, "attribution": ATTRIBUTION,
    }
    dump_json(OUT / "meta.json", meta)
    print(f"[out] meta.json    {len(rects)} sea rects, {len(labels)} labels, {len(petrol)} petrol", flush=True)
    print(
        f"BAKE CRUISE DONE in {time.time() - t_start:.1f}s: "
        f"nodes={len(nodes)} edges={len(edges)} total_km={total_km:.1f} highway_km={km_by_type.get('highway', 0.0):.1f} buildings={n_b}",
        flush=True,
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
