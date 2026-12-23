# P1 Drive audit, 23 Dec 2026

Commit checked: `a191e9e`. Nothing in the game was changed. Your saves and settings are unchanged (checksums match).
Coordinates are X, Z as shown at the top left of the screen. **Driven** = a test car went there. **Seen** = checked in a screenshot. **Measured** = from the game's own road and ground data only.

![Worst faults](audit_worst_faults.jpg)

## How it was tested
- Read the roads and ground the game builds for all three maps (173 km, 421 km and 4,814 km of road).
- 120 random autopilot drives, 40 per map: 102 clean, 14 faults, 4 where the car left the road.
- Drove at every Triland tunnel, 3 Triland bridges and 7 Cruise humps at 250 km/h.
- About 60 screenshots; 5 timed drives with memory logging on Cruise.

## Triland (Tokyo, Monaco, Dubai)
| # | Fault | Where | Proof |
|---|---|---|---|
| T1 | Tunnels blocked by ground. 6 tunnels, 12 entrances. 3 entrances open onto one junction where the car gets stuck first. Of the other 9: 1 clear, 5 stop the car dead, 1 nearly stops it, 2 slow it from 150 to under 40 km/h | Stops: -5774,-3000 / -5443,-3040 / -3807,-2159 / 6863,-4753 / -6158,-1358. Nearly stops: 6014,-5070. Slows: 1642,-2160 / 6575,-5112. Clear: -9583,820 | Driven, seen |
| T2 | Junction where three tunnels meet stops the car; also a 39 m ground spike | -8879,-350 | Driven, seen |
| T3 | Monaco is flooded: 1.27 km of road under water (up to 15.5 m deep), 728 buildings standing in the sea, zig-zag shoreline. 48 more buildings in water on the Tokyo side | Deepest -8166,774; also -8913,819 / -8066,455. Boulevard de Monte-Carlo, Avenue Princesse Grace | Seen, measured |
| T4 | 13.7 km of road hanging in the air, 7 roads | See list below | Seen, measured |
| T5 | Ground cuts through bridge decks, 0.24 km | 6575,-5112 (slows car to 34 km/h), -5434,-3042 (stops car). -2628,-105 drove clean. Not driven: -6015,-1292 / -9527,1079 / -8198,-129 | Driven |
| T6 | Tokyo, Hakone and Monaco ground looks like desert | Whole map | Seen |
| T7 | Humps that throw the car | -9634,897 / 10416,-1272 (highway), -5262,-892 (country) | Measured |
| T8 | Too steep: 7.55 km over 12 %, worst 25 % | -5613,-3130 | Measured |

Roads hanging in the air (length in the air, greatest height above ground):
- Hakone Turnpike: 4.45 of 4.59 km, 237 m, at 6315,-5270
- Col de Turini East Ascent: 3.04 of 5.04 km, 151 m, at -5643,-3217
- Tokyo Northern Grand Avenue: 1.96 of 2.40 km, 120 m
- Yoyogi Park Avenue: 1.30 of 1.55 km, 121 m
- La Grande Corniche: 1.27 of 3.09 km, 82 m
- Lake Ashinoko Skyline: 1.02 of 3.23 km, 132 m
- Central Highlands North Parkway: 0.63 of 2.78 km, 39 m

This is not a recent break: road and ground heights already disagreed by this much in the first saved version of the map (24 Nov).

Random-drive faults: -8879,-351 / 6574,-5123 / -9648,915 / 5246,1693 / -8234,-181 / -8908,-328 (hard hit, 8.6 m/s).

## Lofoten
| # | Fault | Where | Proof |
|---|---|---|---|
| L1 | Sea is broken. The sea floor is at 0.00 m, the same height as the water, on 99 % of 408 km2, so sand and water show through each other | Whole coast, e.g. 4643,-12222 / 12982,4993 | Seen, measured |
| L2 | Norway looks like desert: one straw-coloured ground texture for the whole map | Whole map | Seen |
| L3 | Two roads cross 0.9 m apart, neither a junction nor a bridge | 14181,-6050 | Driven (hit at 121 km/h), seen |
| L4 | Autopilot left the road, each time within 25 m of a three-way junction. Could be the road or the autopilot | -14783,9649 / -14089,10265 / -9312,942 / 15671,-4670 | Driven, cause unknown |
| L5 | Humps: 14 country places at 140 km/h, 14 town places at 80 km/h. Highways clean up to 250 km/h | 14047,284 / -2307,8866 / 2763,-7238 | Measured |
| L6 | Roads side by side at different heights, 0.19 km | -16150,6397 (2.7 m) | Measured |
| L7 | A highway that just ends | 15904,146 | Measured |

## Open Cruise
| # | Fault | Where | Proof |
|---|---|---|---|
| C1 | Humps on highways, mostly at interchanges: 46 suspected at 250 km/h. 7 driven: 2 threw the car, 2 crashed in tight bends (23-66 m radius) without a real jump, 3 fine | Threw the car: -6429,-5685 (1.8 s in the air, 5.8 m up, game had to reset it) / 3453,-13152 (1.4 s). Crashed: -12739,-18889 / -9956,-12621 | Driven |
| C2 | Roads that cross 0.5-1.5 m apart, 4 places | -1545,-3503 / 13090,29632 / -11840,8910 / -6240,-4502 | Measured |
| C3 | Roads that cross flat with no junction, 10 places | Highway: -20540,25295 / -8019,2017 / 14896,22133 / -11826,8916 / 4621,10852. Other: 13137,29619 / -31023,-11318 / -7122,11905 / -30989,-11348 / -17415,-31541 | Measured, one seen |
| C4 | Overlapping side-by-side roads with a height step, 7.0 km | -20393,29581 (2.9 m) / 22680,26474 (2.6 m) / -30977,-11308 (2.5 m) | Measured |
| C5 | Highways and ramps that just end: 21 | -32453,-28016 / -20190,32141 / -31404,-30317 / -9207,-10199 / -9182,-9273 / -17825,32325 / -18058,30679 | Measured |
| C6 | Map edge: road stops with no barrier, bare red floor beyond | 32752,20986 | Seen |
| C7 | Side street sits lower than the main road, open gap between them | 24940,-1692 | Seen |
| C8 | Too steep: 1.79 km over 20 % in 300 roads, worst 56 % | -30916,-11313 / 19149,-25635 / 7785,-8147 | Measured, one seen |
| C9 | Mountain road hanging up to 85 m, 0.23 km | 26758,21618 | Measured |
| C10 | Ground through bridge decks, 0.37 km | 14945,22194 (2.8 m) / 16685,24277 | Measured |
| C11 | Test car touching a building wall or prop at its start point. Not visible in screenshots taken 6-11 m away | 14313,29254 / 12425,-10396 / -2322,7332 | Not confirmed |

2,079 dead ends in total. Most are small streets and are probably real cul-de-sacs, so I would leave them alone.

## Speed and memory
| | Triland | Lofoten | Cruise |
|---|---|---|---|
| Loading | 15-21 s | 21-26 s | **70-118 s** |
| Driving, average | 45 fps at 160 km/h | 31 fps at 160 km/h | 39-50 fps at 250 km/h |
| M map, dragging | 47 fps | 32 fps | **8-11 fps** |
| M map, not moving | 47 fps | 26 fps | **10-15 fps** |

- Repeating freeze on Cruise: 0.21, 0.26 and 0.39 s in three drives, each when the game re-centres the world. That happens every ~4 km, about once a minute at 250 km/h.
- No 20-second pattern showed up in these drives.
- This PC has 7.3 GB of RAM and the graphics chip shares it. On Cruise the game reserved up to 2.7 GB and free RAM fell to 456 MB.
- Cruise loading: building the road network took 56 s. It is redone on every start. The ground is already saved after the first load (31 s the first time, 0.2 s after).
- M map: the road lines and the 3D world behind the map both appear to be redrawn every frame (from reading the code, not yet proven).
- The graphics chip is the limit while driving: 17-29 ms of each frame.

## Already fine
- Ground poking through ordinary roads: 0.004 % of road length or less on every map, worst 0.33 m.
- Road ends meeting junctions: 0 of 43,598 are more than 10 cm off.
- Cruise flyovers: 257 crossings have 4.5 m or more of clearance.

## Backup
- 65 commits exist only on this laptop. The last push was 25 Nov.
- The disk is 99 % full (4.5 GB free).
- The ground plugin (`addons/terrain_3d`) is not in git, so a fresh copy from GitHub would be missing the ground.
- `assets_nc` (454 non-commercial car files) is already in the public GitHub repo.

## Not covered
- Night, rain, traffic and police behaviour, garage and shops.
- What each graphics effect costs: the PC's own speed drifted too much during that test (20 to 29 ms for the same view), and the Triland run failed.
- How the M map feels by hand.

Test tools: `tools/audit/`. Raw logs stay local in `logs/audit/`.
