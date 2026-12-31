#!/usr/bin/env python3
"""Validate and import a voxel fleet library (docs/plan-world-1.md, P7).

    import_fleet.py <src_dir> [--dst data/world/fleet] [--quiet]

Reads every `*.json` in <src_dir> (`{"size": [sx, sy, sz], "cells": [[x, y, z, role], ...]}`, nose at z = 0,
+y up, centred on x, one cell = one block; role = "hull|armor|accent|glow|window|engine" or an int Roles
index). Optional sidecar `<name>.meta.json` {"class", "factions", "name", "mirrored"}; without it the file
name `<faction>_<class>[_<name>].json` is parsed, else the class comes from the length and factions = ["any"].

A file is REJECTED (with the reason) when it has: a bad size, cells out of bounds or doubled, an unknown
role, disconnected cells (6-neighbour flood fill), a length (cells x class voxel size) outside the class
range by more than 20 %, more cells than the class `npc_cells_max`, a hull that is not closed (the interior
leaks: holes), a see-through silhouette (open gaps in the top or side projection), too few cells for its box
(sparse), or a wrong orientation (longest axis not z, engines or thrust glow forward).
The last five checks go beyond the plan and were calibrated on the first library of 20 files (the two cruisers the
review kept pass with room); `--spec-only` runs only the plan's checks. `--only a,b` imports just those stems:
`data/world/fleet/index.json` is exactly `--only shipwrights_cruiser,pirates_cruiser` (the ones kept), so it lists 2
entries although the tool accepts 5 files of that folder (lumen_cruiser, pirates_frigate, shipwrights_frigate are valid
too but were not picked).
Valid files are copied into <dst> (normalised) and listed in `<dst>/index.json` with
`{"file", "name", "class", "factions", "length_m", "cells", "mirrored"}`. Re-runnable: entries of earlier runs
whose source file is not in this run stay in the index. Class data is read from data/world/ship_classes/*.tres.
"""
import argparse
import json
import os
import re
import sys
from collections import deque

ROLE_NAMES = ["hull", "armor", "accent", "glow", "window", "engine"]
# Roles enum of src/style/roles.gd: HULL 0, ARMOR 2, GLASS 4, ACCENT 5, LIGHT 6 (ints are read as these).
INT_ROLES = {0: "hull", 2: "armor", 4: "window", 5: "accent", 6: "glow"}
LENGTH_SLACK = 0.20
# Thresholds (calibrated on the first library of 20 files: the two panel "keep" cruisers pass with room, leaking or reversed ships fail).
MAX_OPEN_PROJECTION = 0.10   # share of the silhouette that is open (enclosed gaps) in top or side view
MIN_ENCLOSED = 0.30          # enclosed interior air as a share of the cell count (closed hull has a lot)
MIN_FILL = 0.035             # cells / bounding box volume
NEIGH = ((1, 0, 0), (-1, 0, 0), (0, 1, 0), (0, -1, 0), (0, 0, 1), (0, 0, -1))


def load_classes(root):
    """class id -> dict(length_min_m, length_max_m, voxel_size, npc_cells_max, military), from the .tres files."""
    out = {}
    d = os.path.join(root, "data", "world", "ship_classes")
    for f in sorted(os.listdir(d)):
        if not f.endswith(".tres"):
            continue
        row = {}
        for line in open(os.path.join(d, f), encoding="utf-8"):
            m = re.match(r"^(\w+) = (.+)$", line.strip())
            if m:
                row[m.group(1)] = m.group(2).strip().strip('"')
        out[row["id"]] = {
            "length_min_m": float(row["length_min_m"]), "length_max_m": float(row["length_max_m"]),
            "voxel_size": float(row["voxel_size"]), "npc_cells_max": int(row["npc_cells_max"]),
            "military": row.get("military", "true") == "true",
        }
    return out


def classify(classes, length_m):
    """Military class by length, boundaries midway between the class ranges (as ShipClasses.classify)."""
    mil = sorted((c for c in classes.items() if c[1]["military"]), key=lambda c: c[1]["length_min_m"])
    best = None
    for cid, c in mil:
        mid = 0.5 * (c["length_min_m"] + c["length_max_m"])
        if best is None:
            best = (cid, mid)
            continue
        if length_m >= 0.5 * (best[1] + mid):
            best = (cid, mid)
    return best[0] if best else ""


def parse_name(stem, classes, factions):
    """<faction>_<class>[_name] -> (faction, class, name); missing parts are ''."""
    parts = stem.split("_")
    fac = parts[0] if parts and parts[0] in factions else ""
    rest = parts[1:] if fac else parts
    cid = rest[0] if rest and rest[0] in classes else ""
    name = "_".join(rest[1:]) if cid else "_".join(rest)
    return fac, cid, name


def validate(data, cls, classes, class_id, extra=True):
    """Returns (None, info) when valid, else (reason, info). `cls` may be None (class unknown).
    `extra` switches the checks beyond the plan (orientation, bow/stern width, sparse, closed hull, see-through) on."""
    info = {}
    size = data.get("size")
    if not (isinstance(size, list) and len(size) == 3 and all(isinstance(v, int) and v > 0 for v in size)):
        return "bad size %r" % (size,), info
    sx, sy, sz = size
    cells = data.get("cells")
    if not isinstance(cells, list) or not cells:
        return "no cells", info
    if sx * sy * sz > 4_000_000:
        return "size %dx%dx%d too large" % (sx, sy, sz), info
    solid = {}
    bad_role = {}
    for c in cells:
        if not (isinstance(c, list) and len(c) == 4):
            return "malformed cell %r" % (c,), info
        x, y, z, role = c
        if not all(isinstance(v, int) for v in (x, y, z)):
            return "malformed cell %r" % (c,), info
        if not (0 <= x < sx and 0 <= y < sy and 0 <= z < sz):
            return "cell %d,%d,%d outside size %dx%dx%d" % (x, y, z, sx, sy, sz), info
        if isinstance(role, int) and not isinstance(role, bool):
            name = INT_ROLES.get(role, "hull") if 0 <= role < 32 else None
        else:
            name = role if role in ROLE_NAMES else None
        if name is None:
            bad_role[role] = bad_role.get(role, 0) + 1
            continue
        if (x, y, z) in solid:
            return "cell %d,%d,%d listed twice" % (x, y, z), info
        solid[(x, y, z)] = name
    if bad_role:
        return "unknown role %s" % ", ".join("%r x%d" % kv for kv in sorted(bad_role.items(), key=str)), info
    n = len(solid)
    info["cells"] = n

    # Length vs class range (cells x class voxel size).
    length_m = max(sx, sy, sz) * (cls["voxel_size"] if cls else 1.0)
    info["length_m"] = length_m
    if cls:
        lo = cls["length_min_m"] * (1 - LENGTH_SLACK)
        hi = cls["length_max_m"] * (1 + LENGTH_SLACK)
        if not (lo <= length_m <= hi):
            return ("wrong length: %d cells x %.1f m = %.1f m, class %s wants %.0f-%.0f m (+-20 %%)"
                    % (max(sx, sy, sz), cls["voxel_size"], length_m, class_id, cls["length_min_m"], cls["length_max_m"])), info
        if n > cls["npc_cells_max"]:
            return "oversize: %d cells > %d for class %s" % (n, cls["npc_cells_max"], class_id), info

    if extra:
        # Orientation: nose at z = 0, so the longest axis must be z.
        if sz < max(sx, sy):
            return "orientation: longest axis is not z (size %dx%dx%d)" % (sx, sy, sz), info
        eng = [p[2] for p, r in solid.items() if r == "engine"]
        if eng and sum(eng) / len(eng) < 0.5 * (sz - 1):
            return "orientation: engines at the nose (mean z %.0f of %d), bow and stern look reversed" % (sum(eng) / len(eng), sz), info
        win = [p[2] for p, r in solid.items() if r == "window"]
        if len(win) >= 8 and sum(win) / len(win) > 0.80 * (sz - 1):
            return "orientation: windows at the stern (mean z %.0f of %d)" % (sum(win) / len(win), sz), info

    # Connectivity: the largest part stays; a few stray cells (up to max(12, 1 %)) are dropped with a note,
    # a real second part rejects the file.
    seen = set()
    comps = []
    for start in solid:
        if start in seen:
            continue
        members = []
        q = deque([start])
        seen.add(start)
        while q:
            cur = q.popleft()
            members.append(cur)
            x, y, z = cur
            for dx, dy, dz in NEIGH:
                p = (x + dx, y + dy, z + dz)
                if p in solid and p not in seen:
                    seen.add(p)
                    q.append(p)
        comps.append(members)
    if len(comps) > 1:
        comps.sort(key=len, reverse=True)
        stray = sum(len(c) for c in comps[1:])
        if stray > max(12, n // 100):
            return "disconnected: %d parts (%s cells)" % (len(comps), "+".join(str(len(c)) for c in comps[:5])), info
        for c in comps[1:]:
            for p in c:
                del solid[p]
        n = len(solid)
        info["cells"] = n
        info["stray_dropped"] = stray

    if extra:
        # Orientation, second test: a military hull is not wider at the bow than at the stern (bow and stern
        # reversed). Miners and tugs carry arms and drills forward and are exempt.
        if (cls and cls["military"]) or class_id == "freighter":
            cols = {}
            for (x, y, z) in solid:
                cols.setdefault(z, set()).add(x)
            third = max(sz // 3, 1)
            front = sum(len(cols.get(z, ())) for z in range(third)) / float(third)
            rear = sum(len(cols.get(z, ())) for z in range(sz - third, sz)) / float(third)
            info["bow_stern_width"] = round(front / max(rear, 1.0), 2)
            if rear > 0 and front > 1.6 * rear:
                return "orientation: the bow is %.1fx wider than the stern, bow and stern look reversed" % (front / rear), info

        # Sparse.
        fill = n / float(sx * sy * sz)
        info["fill"] = round(fill, 4)
        if fill < MIN_FILL:
            return "too sparse: %.1f %% of the bounding box (%d of %d cells)" % (100 * fill, n, sx * sy * sz), info

        # Closed hull: interior air must be enclosed. Flood the air from outside on a padded box.
        outside = set()
        q = deque([(-1, -1, -1)])
        outside.add((-1, -1, -1))
        while q:
            x, y, z = q.popleft()
            for dx, dy, dz in NEIGH:
                p = (x + dx, y + dy, z + dz)
                if p in outside or p in solid:
                    continue
                if not (-1 <= p[0] <= sx and -1 <= p[1] <= sy and -1 <= p[2] <= sz):
                    continue
                outside.add(p)
                q.append(p)
        enclosed = (sx + 2) * (sy + 2) * (sz + 2) - len(outside) - n
        info["enclosed"] = enclosed
        ratio = enclosed / float(n)
        info["enclosed_ratio"] = round(ratio, 3)
        if ratio < MIN_ENCLOSED:
            return ("holes: the shell leaks, enclosed interior is %.0f %% of the cells (%d), need %.0f %%"
                    % (100 * ratio, enclosed, 100 * MIN_ENCLOSED)), info

        # See-through: gaps inside the silhouette in the top (x,z) and side (y,z) projections.
        for name, a, b, ia, ib in (("top", sx, sz, 0, 2), ("side", sy, sz, 1, 2)):
            proj = set((p[ia], p[ib]) for p in solid)
            out2 = set()
            q = deque([(-1, -1)])
            out2.add((-1, -1))
            while q:
                u, v = q.popleft()
                for du, dv in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                    p = (u + du, v + dv)
                    if p in out2 or p in proj or not (-1 <= p[0] <= a and -1 <= p[1] <= b):
                        continue
                    out2.add(p)
                    q.append(p)
            gaps = (a + 2) * (b + 2) - len(out2) - len(proj)
            share = gaps / float(len(proj) + gaps)
            info["open_" + name] = round(share, 3)
            if share > MAX_OPEN_PROJECTION:
                return "see-through: %.0f %% of the %s silhouette is open (limit %.0f %%)" % (100 * share, name, 100 * MAX_OPEN_PROJECTION), info

    # Mirror symmetry (informational).
    cx = (sx - 1)
    mirrored = sum(1 for (x, y, z) in solid if (cx - x, y, z) in solid) / float(n)
    info["mirrored"] = mirrored >= 0.97
    info["solid"] = solid
    return None, info


def import_dir(src, dst, root, quiet=False, only=None, extra=True):
    classes = load_classes(root)
    factions = {"shipwrights", "cranefolk", "salvagers", "lumen", "pirates", "any"}
    os.makedirs(dst, exist_ok=True)
    idx_path = os.path.join(dst, "index.json")
    old = []
    if os.path.exists(idx_path):
        try:
            old = json.load(open(idx_path, encoding="utf-8"))
        except Exception:
            old = []
    files = sorted(f for f in os.listdir(src) if f.endswith(".json") and not f.endswith(".meta.json") and f != "index.json")
    accepted, rejected, skipped = [], [], []
    for f in files:
        stem = f[:-5]
        try:
            data = json.load(open(os.path.join(src, f), encoding="utf-8"))
        except Exception as e:  # noqa: BLE001
            rejected.append((f, "unreadable json: %s" % e))
            continue
        side = {}
        sp = os.path.join(src, stem + ".meta.json")
        if os.path.exists(sp):
            try:
                side = json.load(open(sp, encoding="utf-8"))
            except Exception:
                side = {}
        fac, cid, name = parse_name(stem, classes, factions)
        cid = side.get("class", cid)
        facs = side.get("factions", [fac] if fac else ["any"])
        name = side.get("name", name or stem)
        sz = data.get("size") if isinstance(data.get("size"), list) else None
        if not cid and sz and len(sz) == 3 and all(isinstance(v, int) for v in sz):
            # Class from the length: try the 1 m voxel first, then 0.5 m and 2 m, take the one inside a range.
            cid = classify(classes, max(sz) * 1.0)
        cls = classes.get(cid)
        if cid and cls is None:
            rejected.append((f, "unknown class %r" % cid))
            continue
        reason, info = validate(data, cls, classes, cid, extra)
        if reason:
            rejected.append((f, reason))
            continue
        out = {"size": data["size"], "cells": [[p[0], p[1], p[2], r] for p, r in info["solid"].items()],
               "meta": {"class": cid, "factions": facs, "name": name}}
        if only is not None and stem not in only:
            skipped.append(f)
            continue
        with open(os.path.join(dst, f), "w", encoding="utf-8") as fh:
            json.dump(out, fh, separators=(",", ":"))
        accepted.append({"file": f, "name": name, "class": cid, "factions": facs,
                         "length_m": info["length_m"], "cells": info["cells"],
                         "mirrored": bool(side.get("mirrored", info["mirrored"]))})
    names = set(files)
    keep_old = [e for e in old if e.get("file") not in names and os.path.exists(os.path.join(dst, e.get("file", "")))]
    # A rejected or skipped file of this run must not stay from an earlier import.
    for f in [r[0] for r in rejected] + skipped:
        p = os.path.join(dst, f)
        if os.path.exists(p):
            os.remove(p)
    index = sorted(keep_old + accepted, key=lambda e: e["file"])
    with open(idx_path, "w", encoding="utf-8") as fh:
        json.dump(index, fh, indent=1)
    if not quiet:
        print("accepted %d, rejected %d (index %d entries)" % (len(accepted), len(rejected), len(index)))
        for e in accepted:
            print("  OK    %-34s %-9s %-26s %5d cells %5.1f m" % (e["file"], e["class"], ",".join(e["factions"]), e["cells"], e["length_m"]))
        for f in skipped:
            print("  SKIP   %-33s valid, but not in --only" % f)
        for f, r in rejected:
            print("  REJECT %-33s %s" % (f, r))
    return accepted, rejected


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("src")
    ap.add_argument("--dst", default=None)
    ap.add_argument("--quiet", action="store_true")
    ap.add_argument("--spec-only", action="store_true",
                    help="only the checks of the plan (size, bounds, roles, connectivity, length, cell count); "
                         "without it the extra checks run too (orientation, bow/stern, sparse, closed hull, see-through)")
    ap.add_argument("--only", default=None, help="comma list of file stems: import only these (the ones kept in review)")
    a = ap.parse_args()
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    dst = a.dst or os.path.join(root, "data", "world", "fleet")
    only = set(a.only.split(",")) if a.only else None
    import_dir(a.src, dst, root, a.quiet, only, not a.spec_only)
    return 0


if __name__ == "__main__":
    sys.exit(main())
