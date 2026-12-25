"""Check physical tray geometry, legacy sensor replay and reachable delivery heights."""

import argparse
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "examples"))
import dual_arm
import grasp
import landing_cells as cells
import printer_cell
import righting
import sensor_session
import view_cells


def bodies(scene):
    return {b["id"]: b for b in scene["bodies"]}


def check_geometry():
    for kind in cells.KINDS:
        base = json.loads((grasp.SCENE.parent / (kind + ".json")).read_text())
        heights, loads, frictions = set(), set(), set()
        for seed in range(16):
            scene = cells.machine(kind, seed)
            assert scene == cells.machine(kind, seed)
            assert scene["name"] == base["name"]
            for key in ("drives", "rays", "tactile"):
                assert scene[key] == base[key]
            parts = bodies(scene)
            tray, support, rim = (parts[name] for name in ("tray", "tray_base", "rim"))
            top = tray["pos"][1] + tray["half"][1]
            assert .17 - 1e-8 <= top <= .20 + 1e-8 or .30 - 1e-8 <= top <= .34 + 1e-8
            heights.add(top)
            assert support["pos"][1] == support["half"][1] > 0
            assert math.isclose(2 * support["half"][1], tray["pos"][1] - tray["half"][1])
            assert len(rim["shapes"]) == 4
            for wall in rim["shapes"]:
                assert math.isclose(rim["pos"][1] + wall["pos"][1] - wall["half"][1], top)
            for body in (tray, support, rim):
                assert not body.get("dynamic") and not body.get("visual_only")
                assert body["pos"][::2] == [1, .2]
            piece = parts["piece"]
            loads.add(piece["density"])
            frictions.add(piece["friction"])
            placed = next(c for c in scene["checkpoints"] if c["id"] == "placed")
            assert placed["contact"] == "tray" and placed["maintain"] and placed["hold"] == 30
            assert scene["goal"] == dict(base["goal"], point=placed["point"])
            assert math.dist(placed["point"], [1, top + piece["half"][1], .2]) < 1e-8
            # A paired nominal fixture differs only in the receiving geometry and points.
            nominal = cells.machine(kind, seed, height=.25)
            for name in ("tray", "tray_base", "rim"):
                parts[name].update(bodies(nominal)[name])
            placed["point"] = nominal["goal"]["point"].copy()
            scene["goal"]["point"] = nominal["goal"]["point"].copy()
            assert scene == nominal
        assert len(heights) == len(loads) == len(frictions) == 16
    for kwargs in (dict(kind="unknown"), dict(seed=True), dict(seed=-1), dict(height=.16),
                   dict(height=.35), dict(height=float("nan")), dict(missing=1),
                   dict(layout="window"), dict(kind="dual_arm", layout="unknown")):
        try:
            cells.machine(**{"kind": "gripper", **kwargs})
        except ValueError:
            continue
        raise AssertionError(kwargs)


def replay(kx, folder, scene, tape, missing):
    folder.mkdir()
    model = folder / "model.json"
    model.write_text(json.dumps(scene, allow_nan=False))
    trial = subprocess.run([kx, "robot", "run", model, "--script", tape, "--require-held"],
                           capture_output=True, timeout=30)
    (folder / "audit.jsonl").write_bytes(trial.stdout)
    assert trial.returncode == (3 if missing else 0), (folder, trial.stderr, trial.stdout[-500:])
    end = json.loads(trial.stdout.splitlines()[-1])
    assert end["goal"]["success"] is (not missing)
    placed = next(c for c in end["checkpoints"] if c["id"] == "placed")
    if missing:
        assert placed["completed_at"] < 0 and end["goal"]["held"] == 0
        assert "tray" not in end["bodies"]["piece"]["contacts"]
    else:
        assert end["passed"] == len(scene["checkpoints"]) and placed["satisfied"]
        assert end["goal"]["held"] >= end["goal"]["hold"] == 90
        assert end["bodies"]["piece"]["contacts"] == ["tray"]
        assert abs(end["bodies"]["piece"]["p"][1] - scene["goal"]["point"][1]) < .002


def check_reach(kx, root, kind, policy):
    folder = root / kind
    folder.mkdir()
    # Run the existing fixed-descent controller on the nominal machine using real
    # sensors. The helper rechecks every recorded observation byte for byte.
    scene = cells.machine(kind, 0, height=.25)
    _, rows = sensor_session.evaluate(kx, folder, scene, policy, 0, 2, .05, False)
    assert rows[-1]["goal"]["success"] and rows[-1]["bodies"]["piece"]["contacts"] == ["tray"]
    actions = list(map(json.loads, (folder / "actions.jsonl").read_bytes().splitlines()))
    # For fixture reachability only, translate the final descent by the known
    # height delta. This is an offline witness, never an input to a policy.
    landing = next(a for a in reversed(actions) if a.get("set", {}).get("lower", 0) > 0)
    nominal = landing["set"]["lower"]
    limit = next(d["high"] for d in scene["drives"] if d["id"] == "lower")
    for name, height in (("low", cells.MIN_HEIGHT), ("high", cells.MAX_HEIGHT)):
        landing["set"]["lower"] = round(nominal + .25 - height, 6)
        assert 0 < landing["set"]["lower"] < limit
        tape = folder / (name + ".jsonl")
        tape.write_text("".join(json.dumps(a) + "\n" for a in actions))
        ready = cells.machine(kind, 0, height=height)
        absent = cells.machine(kind, 0, height=height, missing=True)
        assert ready["goal"] == absent["goal"] and ready["checkpoints"] == absent["checkpoints"]
        for body in ("tray", "tray_base", "rim"):
            assert bodies(absent)[body]["pos"][2] == 1.21
        replay(kx, folder / name, ready, tape, False)
        replay(kx, folder / (name + "-missing"), absent, tape, True)


def run(kx, root):
    check_geometry()
    for kind, policy in (("gripper", grasp.grasp), ("righting", righting.right),
                         ("printer_cell", printer_cell.operate), ("dual_arm", dual_arm.policy)):
        check_reach(kx, root, kind, policy)
    for layout in view_cells.KINDS:
        scene = cells.machine("dual_arm", 0, layout=layout)
        assert ("shield" in bodies(scene)) == (layout != "clear")
        assert bool(scene.get("impulses")) == (layout != "still")
        path = root / (layout + ".json")
        path.write_text(json.dumps(scene, allow_nan=False))
        subprocess.run([kx, "robot", "describe", path], stdout=subprocess.DEVNULL, check=True, timeout=10)
    print("ok four cells, sensor replay, 8 physical height endpoints, 8 missing-tray rejections and layouts")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", nargs="?", type=Path, default=Path("./build/kx"))
    parser.add_argument("--out", type=Path, help="Keep all traces in a new directory")
    args = parser.parse_args()
    if args.out:
        args.out.mkdir(parents=True, exist_ok=False)
        run(args.kx.resolve(), args.out)
    else:
        with tempfile.TemporaryDirectory() as tmp:
            run(args.kx.resolve(), Path(tmp))
