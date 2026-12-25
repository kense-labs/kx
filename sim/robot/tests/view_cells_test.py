"""Check real shield occlusion, grip retention and geometric camera reach."""

import json
import math
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]
KX = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build/kx").resolve(strict=True)
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import dual_arm
import printer_cell
from sensor_session import run_policy
import view_cells


def read(path):
    return list(map(json.loads, path.read_bytes().splitlines()))


def preset(scene, kind, x):
    """Fixture-side reachability witness, never an input to the general policy."""
    if kind == "window":
        shield = next(b for b in scene["bodies"] if b["id"] == "shield")
        lower, upper = shield["shapes"][2:4]
        lo = lower["pos"][1] + lower["half"][1]
        hi = upper["pos"][1] - upper["half"][1]
        # Intersect the viewing line with the known aperture at roughly
        # 14% of its length from the camera to the workpiece.
        return dual_arm.arm((lower["pos"][0]-.14*x)/.86, ((lo+hi)/2-.14*.83)/.86)
    dx, y = {"high": (0, .655), "low": (0, .30),
             "left": (-.105, .50), "right": (.105, .435)}[kind]
    return dual_arm.arm(x + dx, y)


def inspect(scene, kind, request, carry):
    # First try both original poses. The human-specified fixture direction
    # below is only for the independent physical feasibility run.
    try:
        dual_arm.inspect(request, carry)
    except dual_arm.MissingFace:
        pass
    else:
        raise AssertionError("Original poses unexpectedly had a clear view")
    x = request()["drives"]["x"]["position"] - .4

    def view(direction):
        target = preset(scene, direction, x)
        state = carry(186, **target)
        for axis, expected in target.items():
            assert abs(state["drives"][axis]["angle"] - expected) < .01
        return dual_arm.measure(request(op="scan", ray="side", width=64, height=48))

    opposite = {"high": "low", "low": "high", "left": "right", "right": "left"}
    blocked = list(opposite) if kind == "blocked" else [opposite[kind]] if kind in opposite else []
    for direction in blocked:
        try:
            view(direction)
        except dual_arm.MissingFace:
            continue
        raise AssertionError(f"Unexpected clear line of sight from {direction}")
    if kind == "blocked":
        raise dual_arm.MissingFace("All test views blocked")
    angle, _, _ = view(kind)
    carry(156, tilt=round(-angle, 6))
    residual, center, _ = dual_arm.measure(request(op="scan", ray="side", width=64, height=48))
    assert abs(residual) < .035 and abs(x-center) < .115
    # Returning the two axes directly from a low pose can swing the camera
    # into the floor. Retrace via the first, elevated observation point.
    carry(186, **dual_arm.arm(x, .585))
    parked = carry(174, shoulder=0, elbow=0)
    assert all(abs(parked["drives"][j]["angle"]) < .01 for j in ("shoulder", "elbow"))
    return round(x-center, 5)


def trial(folder, scene, kind, seed, prescribed=False):
    folder.mkdir()
    model = folder / "model.json"
    model.write_text(json.dumps(scene, allow_nan=False))

    def control(request):
        try:
            if prescribed:
                printer_cell.operate(request, lambda r, c: inspect(scene, kind, r, c))
            else:
                dual_arm.policy(request)
            return True
        except dual_arm.MissingFace:
            return False

    cli = [KX, "robot", "run", model]
    result = run_policy([*cli, "--sensors-only", "--seed", str(seed), "--noise-mm", "2",
                         "--dropout", ".05"], folder, control)
    trial = subprocess.run([*cli, "--script", folder / "actions.jsonl", "--require-held"],
                           capture_output=True, timeout=30)
    success = kind in ("clear", "still") or (prescribed and kind != "blocked")
    assert result is success and trial.returncode == (0 if success else 3), (kind, seed, prescribed)
    frames = list(map(json.loads, trial.stdout.splitlines()))
    states = read(folder / "observations.jsonl")
    views = [i for i, s in enumerate(states) if s.get("scan", {}).get("ray") == "side"]
    end = frames[-1]
    assert all(f["safety"] == dict(violation_at=-1, pair=None) for f in frames)
    assert all(not f["bodies"][link]["contacts"] for f in frames for link in ("observer", "boom"))
    if not prescribed:
        assert len(views) == (0 if kind == "still" else 2)
    if kind == "still":
        assert not any("shoulder" in c.get("set", {}) for c in read(folder / "actions.jsonl"))
    if kind not in ("clear", "still"):
        assert not any(list(dual_arm.underside(states[i])) for i in views[:2])
    for i in views:
        assert set(frames[i]["bodies"]["piece"]["contacts"]) == {"finger1", "finger2"}
        assert all(t["contact"] and t["force"] > 2 for t in states[i]["touch"].values())
    if not success:
        assert views[-1] == len(states)-1 and end["passed"] < 5
        assert end["drives"]["tilt"]["target"] == 0 and end["drives"]["x"]["position"] < 0
        assert not end["goal"]["success"]
        return
    assert end["passed"] == 7 and end["goal"]["success"] and end["goal"]["held"] >= 90
    assert end["bodies"]["piece"]["contacts"] == ["tray"]
    assert abs(end["drives"]["open"]["position"]) < .01
    if views:
        before, after = views[-2:]
        q = frames[before]["bodies"]["piece"]["q"]
        measured, _, _ = dual_arm.measure(states[before])
        assert abs(measured - 2*math.atan2(q[2], q[3])) < .02
        assert frames[after]["goal"]["angle_error"] < .035


def check(root, seed):
    original = dual_arm.machine(seed)
    for kind in view_cells.KINDS:
        scene = view_cells.machine(kind, seed)
        assert scene == view_cells.machine(kind, seed)
        pairs = {tuple(pair) for pair in scene["avoid_pairs"]}
        assert len(pairs) == len(scene["avoid_pairs"]) <= 64
        assert {("observer", "floor"), ("boom", "floor"), ("observer", "stand")} <= pairs
        assert all("piece" not in p or not {"finger1", "finger2"}.intersection(p) for p in pairs)
        if kind == "clear":
            assert {k: v for k, v in scene.items() if k != "avoid_pairs"} == original
        else:
            shield = scene["bodies"][-1]
            assert shield["id"] == "shield" and not shield.get("visual_only") and not shield.get("dynamic")
            assert scene["bodies"][:-1] == original["bodies"]
            assert {pair[1] for pair in pairs if pair[0] == "shield"} == {
                b["id"] for b in original["bodies"] if b.get("dynamic")}
            assert scene.get("impulses") == (None if kind == "still" else original["impulses"])
        trial(root / kind, scene, kind, seed)
        if kind not in ("clear", "still"):
            trial(root / (kind+"-angles"), scene, kind, seed, prescribed=True)
    print(f"ok seed {seed}, old fixed views, opposing sight lines, held load, clear and blocked controls")


if __name__ == "__main__":
    for seed in (0, 15):
        with TemporaryDirectory() as tmp:
            check(Path(tmp), seed)
