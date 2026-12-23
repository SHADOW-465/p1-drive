"""Lists highway humps for a held-speed drive. Read-only."""
import json
import math
import sys

import numpy as np

sys.path.insert(0, "tools/audit")
from analyze import load, spread, TYPE  # noqa: E402

root, kmh = sys.argv[1], float(sys.argv[2])
vs = kmh / 3.6
for m in ("triland", "lofoten", "cruise"):
    g = load(root, m)
    p, start = g["pts"], g["start"]
    rows = []
    for e in np.where((g["e_type"] == 0) & (g["e_kind"] != 3))[0]:
        q = p[start[e]:start[e + 1]]
        if len(q) < 6:
            continue
        s = np.concatenate([[0], np.cumsum(np.hypot(np.diff(q[:, 0]), np.diff(q[:, 2])))])
        x = np.arange(0, s[-1], 4.0)
        y0 = np.interp(x, s, q[:, 1])
        for d, y in ((1, y0), (-1, y0[::-1])):
            n = len(y)
            if n < 6:
                continue
            sl = np.zeros(n)
            sl[2:] = (y[2:] - y[:-2]) / 8.0
            k = int(math.ceil(vs * 0.6 / 4.0))
            dist = np.arange(1, k + 1) * 4.0
            for i in range(2, n - 2):
                kk = min(k, n - 1 - i)
                gap = y[i] + sl[i] * dist[:kk] - 9.81 * dist[:kk] ** 2 / (2 * vs * vs) - y[i + 1:i + 1 + kk]
                if (gap > 0.12).sum() * 4.0 / vs > 0.15:
                    room = i * 4.0  # metres of this road before the hump, in the travel direction
                    j = i if d == 1 else n - 1 - i
                    at = [float(np.interp(x[j], s, q[:, c])) for c in range(3)]
                    back = min(room, 450.0)
                    b = x[j] - d * back
                    st = [float(np.interp(b, s, q[:, c])) for c in range(3)]
                    rows.append((float(gap.max()), at[0], at[2], room, e, d, st, at))
    rows.sort(key=lambda r: -r[0])
    places = spread(rows, 100000, 80.0)
    drive = [r for r in places if r[3] >= 110.0]
    pick = drive[:14 if m == "cruise" else 4]
    json.dump([{"name": "hump_%d_%d" % (round(r[1]), round(r[2])), "pos": r[6], "dir": r[5], "drive": min(r[3], 450.0) / vs + 4.0, "kmh": kmh, "hump": r[7]} for r in pick],
              open("logs/audit/tour_%s_hump.json" % m, "w"), indent=1)
    print("%s: %d highway humps at %.0f km/h; %d have a run-up of 110 m or more on the same road; testing %d" % (m, len(places), kmh, len(drive), len(pick)))
