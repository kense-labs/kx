"""Independent motor, visibility and unmarked tool checks. No pose controller."""

import itertools
import json
import math
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "sim/robot/examples"), str(ROOT / "tools")]
import bare_tools
import pose_rig
import robot_pose
import unseen_pose


KX = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build/kx").resolve()
SCANS = [robot_pose.scan(name) for name in robot_pose.VIEWS]
SEEDS = (*range(16), 2**31-2, 2**31-1)


def simulate(path, m, actions, code=0):
    path.write_text(json.dumps(m))
    args = [KX, "robot", "run", path]
    if "goal" in m:
        args.append("--require-held")
    tape = "".join(json.dumps(action)+"\n" for action in actions)
    p = subprocess.run(args, input=tape, text=True, capture_output=True, timeout=15)
    assert p.returncode == code, (p.stderr, p.stdout[-440:])
    rows = [json.loads(line) for line in p.stdout.splitlines()]
    assert len(rows) == len(actions)+1 and all(s["ok"] for s in rows)
    return rows


def corners(shape):
    # A cylinder is enclosed by its local bounding box before both rotations.
    if "radius" in shape:
        r = shape["radius"]
        half = [r, shape["height"]/2, r]
    else:
        half = shape["half"]
    for signs in itertools.product((-1, 1), repeat=3):
        point = [a*b for a, b in zip(signs, half)]
        yield transform(point, shape["pos"], shape.get("quat", [0, 0, 0, 1]))


def transform(point, center, quat):
    x, y, z, w = quat
    a, b, c = point
    u, v, t = 2*(y*c-z*b), 2*(z*a-x*c), 2*(x*b-y*a)
    offset = [a+w*u+y*t-z*v, b+w*v+z*u-x*t, c+w*t+x*v-y*u]
    return [o+p for o, p in zip(center, offset)]


def geometry(m, original, targets):
    assert m["goal"] == original["goal"] and m["goal"]["link"] == "tool"
    assert m["rays"] == original["rays"]
    assert len(m["drives"]) == 6
    assert m["drives"] == [d for d in original["drives"] if d["type"] != "weld"]
    assert {d["id"] for d in m["drives"]} == targets.keys()
    assert all(d["low"] < targets[d["id"]] < d["high"] for d in m["drives"])
    bodies = {b["id"]: b for b in m["bodies"]}
    assert set(m) & {"tactile", "wrench_sensors", "ranges", "imus", "switches"} == set()
    assert all(not bodies[r["link"]].get("dynamic") for r in m["rays"])
    assert all(b["rgb"] == [158]*3 for b in bodies.values())
    for b in bodies.values():
        for shape in b.get("shapes", [b]):
            assert "half" in shape or {"radius", "height"} <= shape.keys()
    tool = bodies["tool"]
    assert tool["dynamic"] and not tool.get("visual_only")
    points = [p for s in tool["shapes"] for p in corners(s)]
    span = max(max(v)-min(v) for v in zip(*points))
    assert .42 <= span <= .52, span
    return points, span


def mask(scan):
    # Ground truth is confined to this reach and image coverage test.
    ident = scan["labels"].index("tool")
    return {i for i, value in enumerate(scan["ids"]) if value == ident}


def visible(scan, points):
    fx, fy, fz = f = scan["forward"]
    ux, uy, uz = u = scan["up"]
    right = [fy*uz-fz*uy, fz*ux-fx*uz, fx*uy-fy*ux]
    slope = math.tan(scan["fov_y"]/2)
    for p in points:
        x, y, z = [sum((a-b)*c for a, b, c in zip(p, scan["eye"], axis))
                   for axis in (right, u, f)]
        assert 0 < z < 4 and abs(x) < z*slope*scan["aspect"] and abs(y) < z*slope
    assert set(scan["rgb"]) <= {None, 0x9E9E9E}
    assert len(mask(scan)) >= 60
    return len(mask(scan))


def isolated(m, actual):
    # Keep the camera mounts, remove the rest of the arm, and compare only
    # the unobstructed silhouette at the same measured final pose.
    keep = {"tool"} | {ray["link"] for ray in m["rays"]}
    bodies = [dict(b) for b in m["bodies"] if b["id"] in keep]
    tool = next(b for b in bodies if b["id"] == "tool")
    tool.update(pos=actual["p"], quat=actual["q"])
    return dict(version=1, name="silhouette", bodies=bodies, drives=[], rays=m["rays"])


def check(tmp, machine, angles, original):
    spans, timings, errors, rotation, counts, coverage = [], [], [], [], [], []
    shapes = set()
    for seed in SEEDS:
        m, targets = machine(seed), angles(seed)
        assert m == machine(seed) and targets == angles(seed)
        bounds, span = geometry(m, original(seed), targets)
        spans.append(span)
        tool = next(b for b in m["bodies"] if b["id"] == "tool")
        shapes.add(json.dumps(tool["shapes"]))
        step = dict(op="step", ticks=360, set=targets)
        path = tmp / "machine.json"
        rows = simulate(path, m, SCANS+[step]+SCANS)
        goal = rows[4]["goal"]
        assert goal["success"] and goal["held"] >= 60
        assert goal["distance"] < .005 and goal["angle_error"] < .005
        assert not rows[4]["bodies"]["tool"]["contacts"]
        timings.append(goal["completed_at"])
        errors.append(goal["distance"])
        rotation.append(goal["angle_error"])
        for index in (0, 4):
            state = rows[index]["bodies"]["tool"]
            corners_world = [transform(p, state["p"], state["q"]) for p in bounds]
            for s in rows[index+1:index+4]:
                counts.append(visible(s["scan"], corners_world))

        # Replay the same movement through the normal reference generator.
        # A single physical tool must carry every feature into each photo.
        refs = robot_pose.capture(KX, m, tmp, [step], depth_only=True)
        alone = simulate(path, isolated(m, rows[4]["bodies"]["tool"]), SCANS)
        for s, clear in zip(rows[-3:], alone[1:]):
            scan = s["scan"]
            projected = mask(clear["scan"])
            ratio = len(mask(scan) & projected)/len(projected)
            coverage.append(ratio)
            assert ratio >= .9, (seed, scan["ray"], ratio)
            exposure = refs[scan["ray"]]
            assert set(exposure) == {"ray", "width", "height", "fov_y", "aspect", "distances"}
            assert scan["distances"] == exposure["distances"]

        if seed < 2:
            # The final hinge spins the complete tool about its own axis.
            # Leaving it at rest reaches the centre but fails orientation.
            roll = next(d["id"] for d in m["drives"] if d["b"] == "tool")
            wrong = dict(step, set={**targets, roll: 0})
            fail = simulate(path, m, [wrong], code=3)[-1]["goal"]
            assert fail["distance"] < .005 and fail["angle_error"] > .14 and fail["held"] == 0
    assert len(shapes) == len(SEEDS)
    print(f"{machine.__name__} {len(timings)} poses, span {min(spans):.4f}..{max(spans):.4f} m, "
          f"max {max(errors):.6f} m / {max(rotation):.6f} rad at endpoint, "
          f"latest acceptance tick {max(timings)}, min {min(counts)} tool pixels, "
          f"min silhouette coverage {min(coverage):.4f}")


if __name__ == "__main__":
    with TemporaryDirectory() as folder:
        check(Path(folder), bare_tools.machine, bare_tools.angles, pose_rig.machine)
        check(Path(folder), bare_tools.elbow, bare_tools.elbow_angles, unseen_pose.machine)
