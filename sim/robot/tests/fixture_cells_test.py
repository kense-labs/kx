"""Analytic reachability witnesses. These tests can see the machine's linkage geometry."""

import argparse
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "examples"))
import fixture_cells as cells
import fixture_audit


SEGMENTS = 60


def tape(scene):
    """Move under the bore, insert, follow the constraint, centre and retract."""
    m = {d["b"]: d for d in scene["drives"]}
    bodies = {b["id"]: b for b in scene["bodies"]}
    x0, _, z0 = bodies["tool"]["pos"]
    start, _, side = bodies["handle"]["pos"]
    end, _, goal = scene["goal"]["point"]
    a, _, b = m["bridge"]["axis"]
    c, _, d = m["sled"]["axis"]
    det = a*d - b*c
    slide = m["tool"]
    guide = m["handle"]
    moves = []

    def to(ticks, x, z, y):
        dx, dz = x-x0, z-z0
        command = {
            m["bridge"]["id"]: (dx*d-dz*c)/det,
            m["sled"]["id"]: (dz*a-dx*b)/det,
            slide["id"]: y / slide["axis"][1],
        }
        assert all(abs(command[q["id"]]) < q["high"] for q in scene["drives"] if not q.get("passive"))
        moves.append(dict(op="step", ticks=ticks, set=command))

    to(200, start, side, 0)
    to(100, start, side, .19)
    # Resolve the changing tangent every 0.1 s. Sixty segments keep the
    # individual moves below 20 mm on these guides, even on the outer arc.
    for i in range(SEGMENTS + 1):
        s = i / SEGMENTS
        if guide["type"] == "slide":
            dx, dz = end-start, goal-side
            x, z = start+s*dx, side+s*dz
        else:
            u, _, v = guide["anchor"]
            theta = math.atan2((side-v)*(end-u)-(start-u)*(goal-v),
                               (start-u)*(end-u)+(side-v)*(goal-v))
            co, si = math.cos(theta*s), math.sin(theta*s)
            x = u + co*(start-u) + si*(side-v)
            z = v + co*(side-v) - si*(start-u)
            dx, dz = theta*(z-v), -theta*(x-u)
        offset = (cells.BORE - cells.PIN_RADIUS) / math.hypot(dx, dz)
        to(12 if i else 60, x+dx*offset, z+dz*offset, .19)
    to(60, end+dx*offset, goal+dz*offset, .19)
    to(60, end, goal, .19)
    to(100, end, goal, 0)
    to(100, end, goal, 0)
    return moves


def guard(scene):
    """Instrument every collision-enabled pair involving a moving body."""
    from itertools import combinations
    links = [b for b in scene["bodies"] if not b.get("visual_only")]
    coupled = [{d["a"], d["b"]} for d in scene["drives"]]
    scene["touch_pairs"] = [["tool", "handle"]]
    scene["avoid_pairs"] = [
        [a["id"], b["id"]] for a, b in combinations(links, 2)
        if (a.get("dynamic") or b.get("dynamic"))
        and {a["id"], b["id"]} not in [*coupled, {"tool", "handle"}]
    ]


def replay(cmd, actions, *flags, code=0):
    result = subprocess.run([*cmd, *flags], text=True, capture_output=True, timeout=15,
                            input="".join(json.dumps(a) + "\n" for a in actions))
    assert result.returncode == code, (result.returncode, result.stderr, result.stdout[-650:])
    states = list(map(json.loads, result.stdout.splitlines()))
    assert len(states) == 1+len(actions)
    assert all(s["ok"] for s in states[:-1]) and states[-1]["ok"] == (code != 2)
    return states


def camera(cmd, moves):
    scan = dict(op="scan", ray="cam", width=128, height=96, rgb=True)
    states = replay(cmd, [scan, moves[0], scan, moves[1], scan], "--sensors-only")
    for s in states:
        assert list(s["drives"]) == ["m0", "m1", "m2"] and list(s["touch"]) == ["tool"]
        assert not {"bodies", "goal", "checkpoints", "touch_pairs"} & s.keys()
    for s, top in zip(states[1::2], (.75, .75, .94)):
        image = s["scan"]
        assert set(image) == {"width", "height", "fov_y", "aspect", "ray", "rgb", "distances"}
        assert image["width"] == 128 and image["height"] == 96
        assert len(image["distances"]) == len(image["rgb"]) == 128*96
        tip, rim, dot = [int.from_bytes(bytes(colour), "big")
                         for colour in (cells.TOOL, cells.HANDLE, cells.TARGET)]
        assert image["rgb"].count(rim) > 70 and image["rgb"].count(dot) > 16
        # Orthogonal distance to the pin cap, undoing the off-axis ray angle.
        scale = math.tan(image["fov_y"]/2)
        y = []
        for i, rgb in enumerate(image["rgb"]):
            if rgb == tip:
                u = ((i%128+.5)/64-1)*scale*image["aspect"]
                v = ((i//128+.5)/48-1)*scale
                y.append(3-image["distances"][i]/math.sqrt(1+u*u+v*v))
        assert len(y) >= 6 and abs(max(y)-top) < .003, (top, y)
    return states[1]


def trial(kx, model, rig, guide, seed):
    original = cells.machine(rig, guide, seed)
    locked = cells.machine(rig, guide, seed, locked=True)
    bearing = original["drives"][-1]
    assert bearing["passive"] and bearing["effort"] == 0
    assert original == cells.machine(rig, guide, seed)
    # A mechanical jam changes only the two stops, never the target.
    jammed = locked["drives"][-1]
    assert -.015 < jammed["low"] < 0 < jammed["high"] < .015
    assert dict(jammed, low=bearing["low"], high=bearing["high"]) == bearing
    assert dict(locked, drives=[*locked["drives"][:-1], bearing]) == original
    moves = tape(original)
    cmd = [kx, "robot", "run", model]
    guard(original)
    model.write_text(json.dumps(original))
    audit = fixture_audit.audit(kx, model, moves)
    assert audit["success"], (rig, guide, seed, audit)
    image = camera(cmd, moves)
    if seed == 0:
        bad = dict(op="step", ticks=2, set={"guide": .1})
        assert replay(cmd, [bad], code=2)[-1]["error"] == "unknown_drive"
    rows = replay(cmd, moves, "--require-held")
    end = rows[-1]
    pair = end["touch_pairs"][0]
    assert end["safety"]["violation_at"] == -1 and end["passed"] == 1
    assert rows[2]["tick"] < pair["first_at"] <= end["checkpoints"][0]["completed_at"]
    assert pair["ticks"] > 50 and pair["last_at"] < rows[-2]["tick"]
    assert end["tick"] - rows[-2]["tick"] >= 60
    for row in rows[-2:]:
        assert not row["bodies"]["handle"]["contacts"] and not row["touch"]["tool"]["contact"]
        assert row["bodies"]["tool"]["p"][1] < .59
        assert row["goal"]["success"] and row["goal"]["held"] >= 60
        assert row["goal"]["distance"] < .035
    assert math.dist(rows[-2]["bodies"]["handle"]["p"], end["bodies"]["handle"]["p"]) < .001
    hinge = bearing["type"] == "hinge"
    assert all(row["drives"]["guide"]["torque" if hinge else "force"] == 0 for row in rows)
    progress = [row["drives"]["guide"]["angle" if hinge else "position"] for row in rows]
    assert min(progress) > bearing["low"]+.05 and max(progress) < bearing["high"]-.05
    for fraction, reference in ((0, rows[0]["bodies"]["handle"]["p"]), (1, end["goal"]["point"])):
        assert math.dist(cells.path(guide, seed, fraction), reference[::2]) < .00001

    # Same horizontal commands under the rim, with the pin never lifted.
    lift = next(d["id"] for d in original["drives"] if d["b"] == "tool")
    flat = [dict(a, set={**a["set"], lift: 0}) for a in moves]
    miss = replay(cmd, flat, "--require-held", code=3)[-1]
    assert miss["passed"] == miss["touch_pairs"][0]["ticks"] == 0
    assert miss["safety"]["violation_at"] == -1 and miss["goal"]["distance"] > .7

    guard(locked)
    model.write_text(json.dumps(locked))
    assert replay(cmd, [dict(op="scan", ray="cam", width=128, height=96, rgb=True)],
                  "--sensors-only")[-1] == image
    stop = replay(cmd, moves, "--require-held", code=3)[-1]
    assert stop["passed"] == 1 and stop["touch_pairs"][0]["ticks"] > 0
    assert stop["safety"]["violation_at"] == -1 and stop["goal"]["distance"] > .7
    assert math.dist(stop["bodies"]["handle"]["p"], rows[0]["bodies"]["handle"]["p"]) < .007
    return image, end["goal"]["distance"], pair["ticks"]


def main():
    root = Path(__file__).resolve().parents[3]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", type=Path, nargs="?", default=root/"build/kx")
    parser.add_argument("--seeds", type=int, default=3)
    args = parser.parse_args()
    if not 1 <= args.seeds <= 1024:
        parser.error("expected 1 to 1024 seeds")
    with tempfile.TemporaryDirectory() as work:
        for rig in cells.RIGS:
            distances, ticks = [], []
            for seed in range(args.seeds):
                first = None
                for guide in cells.GUIDES:
                    frame, distance, touched = trial(args.kx, Path(work)/"model.json", rig, guide, seed)
                    if first is None:
                        first = frame
                    assert frame == first, (rig, guide, seed, "initial sensor leak")
                    distances.append(distance)
                    ticks.append(touched)
            print(json.dumps(dict(rig=rig, held=len(ticks), jammed=len(ticks), no_lift=len(ticks),
                                  min_contact_ticks=min(ticks), max_final_mm=1000*max(distances))))


if __name__ == "__main__":
    main()
