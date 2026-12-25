"""Check arm geometry, occlusion and uninterrupted support in KX itself."""

import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "examples"))
import active_view
import dual_arm
import printer_cell
from sensor_session import run_policy
import view_cells


def endpoint(shoulder, elbow):
    return (-1.76 + .4 * math.cos(shoulder) + .45 * math.cos(shoulder + elbow),
            .27 + .4 * math.sin(shoulder) + .45 * math.sin(shoulder + elbow))


def check_reach():
    for angles in [(-.1199, -.75), (1.8899, -1.1), (1., -2.1499), (.4, -.001)]:
        joints = dual_arm.arm(*endpoint(*angles))
        assert math.dist(angles, (joints["shoulder"], joints["elbow"])) < 1e-6
    for point in [(-1.76, .27), (-1.76 + .8501, .27), endpoint(-.1201, -.75),
                  endpoint(1.8901, -1.1), endpoint(1., -2.1501)]:
        try:
            dual_arm.arm(*point)
        except RuntimeError:
            continue
        raise AssertionError(("accepted unreachable eye", point))


def check_aperture(truth):
    # Every original ray here hit the same physical screen. Inject a single
    # lost ray, then a whole tile, without introducing a real opening.
    scan = truth["scan"]
    assert set(scan["ids"]) == {scan["labels"].index("shield")}
    distances = scan["distances"]
    width = scan["width"]

    def hint(values):
        return active_view.aperture(dict(truth, scan=dict(scan, distances=values)))

    assert hint(distances) is None
    for i in (0, len(distances) // 2 + width // 2, -1):
        values = distances.copy()
        values[i] = None
        assert hint(values) is None
    for y in range(4):
        values[y * width:y * width + 4] = [None] * 4
    assert hint(values) is None
    empty = [None] * len(distances)
    assert hint([distances[0]] + empty[1:]) is None
    try:
        hint(empty)
    except dual_arm.MissingFace as exc:
        assert str(exc) == "no_side_returns"
    else:
        raise AssertionError("view without any returns accepted")


def check_projection(state, truth, event):
    # Reconstruct an independent noiseless reference using the actual optical
    # frame emitted by KX. Only the second replay has extrinsics or labels.
    cam, scan = truth["scan"], state["scan"]
    assert not {"eye", "forward", "up", "labels", "ids"} & scan.keys()
    a, b = cam["forward"], cam["up"]
    right = [a[1]*b[2] - a[2]*b[1], a[2]*b[0] - a[0]*b[2], a[0]*b[1] - a[1]*b[0]]
    fy = math.tan(cam["fov_y"] / 2)
    w, h = cam["width"], cam["height"]
    drives = state["drives"]
    shoulder, elbow = (drives[k]["angle"] for k in ("shoulder", "elbow"))
    pose, roll = endpoint(shoulder, elbow), shoulder + elbow
    assert math.dist((*pose, dual_arm.EYE_Z), cam["eye"]) < .006
    assert math.dist(event["pose"], cam["eye"][:2]) < .006
    cloud = iter(dual_arm.cloud(state))
    errors = []
    for i, depth in enumerate(scan["distances"]):
        if depth is None:
            continue
        x, y = 2 * (i % w + .5) / w - 1, 1 - 2 * (i // w + .5) / h
        u, v = x * fy * cam["aspect"], y * fy
        direction = [f + r*u + t*v for f, r, t in zip(a, right, b)]
        d = cam["distances"][i]
        assert d is not None and abs(depth - d) < .00201
        actual = [e + d * t / math.hypot(*direction) for e, t in zip(cam["eye"], direction)]
        point = next(cloud)
        errors.append(math.dist(point, actual))
        rank = active_view.rank({}, [point], pose, roll, scan)
        edge = max(abs(x), abs(y))
        if edge >= .99:
            assert rank is None
        else:
            assert rank[0] == 1 and abs(rank[1] - (1 - edge)) < 1e-7
    assert next(cloud, None) is None and errors and max(errors) < .011

    # Compare occupancy predictions *after integrating this view* to the
    # number of real pixels on the part, including near misses at the edge.
    z = drives["z"]["position"]
    q = truth["bodies"]["piece"]["q"]
    angle = 2 * math.atan2(q[2], q[3])
    rays = list(active_view.sightlines(drives["x"]["position"] - .4, z, angle,
                                       event["stage"] == "verify"))
    layers = {}
    active_view.integrate(layers, state, z)
    hits, _ = active_view.rank(layers, rays, pose, roll, scan)
    pixels = cam["ids"].count(cam["labels"].index("piece"))
    if event["event"] == "face":
        assert pixels > 100 and hits >= .8 * len(rays)
        assert abs(angle - event["angle_rad"]) < .015
    else:
        assert pixels < 10 and hits == 0
    return max(errors)


def check_support(cli, root, actions, first, final):
    # Expand each grouped step only over the inspection interval. The command
    # is sent once. All subsequent single ticks use the engine's held targets.
    tick, steps = 0, []
    for cmd in actions:
        if tick == final["tick"]:
            break
        if cmd["op"] != "step":
            continue
        tick += cmd["ticks"]
        if tick < first:
            steps.append(cmd)
        else:
            steps.append(dict(cmd, ticks=1))
            steps.extend([dict(op="step", ticks=1)] * (cmd["ticks"] - 1))
    assert tick == final["tick"]
    tape = "".join(json.dumps(s) + "\n" for s in steps).encode()
    count = 0
    with (root / "dense.jsonl").open("w+b") as trace:
        subprocess.run(cli, input=tape, stdout=trace, check=True, timeout=30)
        trace.seek(0)
        for frame in map(json.loads, trace):
            if frame["tick"] < first:
                continue
            assert frame["tick"] == first + count
            bodies = frame["bodies"]
            assert set(bodies["piece"]["contacts"]) == {"finger1", "finger2"}
            assert set(frame["touch"]) == {"finger1", "finger2"}
            assert all(t["contact"] and t["force"] > 2 for t in frame["touch"].values())
            assert not bodies["observer"]["contacts"] and not bodies["boom"]["contacts"]
            assert frame["safety"] == {"violation_at": -1, "pair": None}
            count += 1
    assert count == final["tick"] - first + 1
    assert bodies == final["bodies"]
    return count


def check_direct_return(cli, root, actions, moves, events):
    # Delete only the raised transit immediately before parking. Endpoints
    # remain clear, but safety must latch the intermediate strike on the floor.
    via, park = moves[-2] - 1, moves[-1] - 1
    assert park == via + 1
    assert actions[park]["set"] == {"shoulder": 0, "elbow": 0}
    assert any(e["event"] == "lift_camera" and e["via"] == actions[via]["set"] for e in events)
    direct = actions[:via] + actions[park:]
    path = root / "direct.jsonl"
    path.write_text("".join(json.dumps(cmd) + "\n" for cmd in direct))
    replay = subprocess.run([*cli, "--script", path, "--require-held"],
                            capture_output=True, timeout=30)
    assert replay.returncode == 3
    frames = list(map(json.loads, replay.stdout.splitlines()))
    start, stop = frames[via:via+2]
    assert not start["bodies"]["observer"]["contacts"] and not stop["bodies"]["observer"]["contacts"]
    assert start["safety"]["violation_at"] == -1
    assert stop["safety"]["pair"] == ["observer", "floor"]
    assert start["tick"] < stop["safety"]["violation_at"] < stop["tick"]
    assert frames[-1]["safety"] == stop["safety"] and not frames[-1]["goal"]["held"]


def exercise(kx, root, kind, limited=False):
    root.mkdir()
    scene = view_cells.machine(kind, 0)
    model = root / "model.json"
    model.write_text(json.dumps(scene))
    cli = [kx, "robot", "run", model]
    events = []

    def policy(request):
        try:
            printer_cell.operate(request, active_view.inspector(events.append))
        except dual_arm.MissingFace as exc:
            return str(exc)
        return "ok"

    result = run_policy([*cli, "--sensors-only", "--noise-mm", "2", "--dropout", ".05",
                         "--seed", "0"], root, policy)
    tape = root / "actions.jsonl"
    replay = subprocess.run([*cli, "--script", tape, "--require-held"],
                            capture_output=True, timeout=30)
    failed = limited or kind == "blocked"
    assert result == ("no_clear_view" if failed else "ok")
    assert replay.returncode == (3 if failed else 0), replay.stderr
    actions = list(map(json.loads, tape.read_bytes().splitlines()))
    readings = list(map(json.loads, (root / "observations.jsonl").read_bytes().splitlines()))
    audit = list(map(json.loads, replay.stdout.splitlines()))
    assert len(actions) + 1 == len(readings) == len(audit)
    assert [s["tick"] for s in readings] == [s["tick"] for s in audit]
    end = audit[-1]
    assert end["safety"] == {"violation_at": -1, "pair": None}
    assert all(not f["bodies"][body]["contacts"] for f in audit for body in ("observer", "boom"))
    if failed:
        assert end["passed"] == 3 and not end["goal"]["held"]
        assert end["drives"]["tilt"]["target"] == 0 and end["drives"]["x"]["position"] < 0
    else:
        assert end["passed"] == 7 and end["goal"]["held"] >= end["goal"]["hold"]

    moves = [i+1 for i, a in enumerate(actions) if "shoulder" in a.get("set", {})]
    views = [(s, t) for s, t in zip(readings, audit) if s.get("scan", {}).get("ray") == "side"]
    if kind == "still":
        assert not moves and not views and [e["event"] for e in events] == ["symmetric"]
        return actions, 0, 0
    looks = [e for e in events if e["event"] in ("obscured", "face")]
    transits = sum(e["event"] == "lift_camera" for e in events)
    placements = len(moves) - transits - int(not failed)
    assert 1 <= placements <= active_view.MAX_POSES
    assert len(looks) == len(views) and len(looks) >= 1
    error = max(check_projection(s, t, e) for (s, t), e in zip(views, looks))
    if failed:
        assert placements == len(views) == active_view.MAX_POSES
        assert len({tuple(e["pose"]) for e in looks}) == placements
        assert end["tick"] == looks[-1]["tick"] and actions[-1]["op"] == "scan"
        if kind == "blocked":
            check_aperture(views[0][1])
            # An unexplored region can look promising. It must never count
            # as direct observation of the part or authorize a blind turn.
            assert any(e.get("predicted_clear", 0) > 0 for e in events)
            assert all(e["event"] == "obscured" for e in looks)
    else:
        assert [e["stage"] for e in looks if e["event"] == "face"] == ["estimate", "verify"]
        if kind != "clear":
            assert looks[0]["event"] == "obscured"
            x, y = next(e["pose"] for e in looks if e["event"] == "face")
            if kind in ("left", "right"):
                sign = 1 if kind == "right" else -1
                assert sign * (x - looks[0]["pose"][0]) > .05
                assert sign * active_view.aperture(views[0][0])[3] > 0
            else:
                assert y > .585 if kind == "high" else y < .47
        if kind == "low":
            check_direct_return(cli, root, actions, moves, events)
    count = check_support(cli, root, actions, scene["impulses"][0]["tick"], audit[moves[-1]])
    return actions, count, error


def main(kx):
    check_reach()
    assert active_view.MAX_POSES == 8
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        results = {k: exercise(kx, root / k, k)
                   for k in ("clear", "left", "right", "high", "low", "blocked", "still")}
        with patch.object(active_view, "MAX_POSES", 1):
            limited = exercise(kx, root / "limited", "high", limited=True)
        assert limited[0] == results["high"][0][:len(limited[0])]
        trials = [*results.values(), limited]
        print(f"View geometry passed, {sum(t[1] for t in trials)} supported frames, "
              f"max world error {1000 * max(t[2] for t in trials):.2f} mm")


if __name__ == "__main__":
    main(Path(sys.argv[1]).resolve())
