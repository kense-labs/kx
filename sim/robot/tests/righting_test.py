"""Validate an unsupported mid-air tilt correction in the local KX simulator."""
import argparse
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
MODEL = ROOT / "scenes" / "righting.json"
TAPE = ROOT / "tasks" / "righting.jsonl"
EXAMPLE = ROOT / "examples" / "righting.py"
FINGERS = {"finger1", "finger2"}


def lean(part):
    # Angle between the local long axis (+Y) and world up, independent of yaw.
    x, _, z, _ = part["q"]
    return 2 * math.asin(min(1, math.hypot(x, z)))


def actions(tape):
    return "".join(json.dumps(cmd) + "\n" for cmd in tape).encode()


def check_motion(cli, tape, files_only):
    run = [*cli, "run", MODEL, "--require-held"]
    full = subprocess.check_output([*run, "--script", TAPE], timeout=15)
    if not files_only:
        assert subprocess.check_output([*cli, "demo", "righting", "--require-held"], timeout=15) == full
    dense = []
    for cmd in tape:
        if cmd["op"] == "step":
            dense.append(dict(cmd, ticks=1))
            dense.extend([dict(op="step", ticks=1)] * (cmd["ticks"] - 1))
    data = subprocess.check_output(run, input=actions(dense), timeout=20).splitlines()
    assert len(data) == 2219
    for line in full.splitlines():
        state = json.loads(line)
        if "scan" not in state:
            assert line == data[state["tick"]]
    rows = list(map(json.loads, data))
    assert all(r["ok"] and r["tick"] == i and r["hz"] == 120 for i, r in enumerate(rows))
    piece = [r["bodies"]["piece"] for r in rows]
    assert set(piece[96]["contacts"]) == {"stop", "plate"}
    assert set(piece[698]["contacts"]) == {"stop", "plate"} | FINGERS
    assert all(set(p["contacts"]) == FINGERS for p in piece[760:1879])
    assert min(p["p"][1] for p in piece[938:1669]) > 1
    assert 0.57 < lean(piece[938]) < 0.63 and lean(piece[1178]) < 0.03
    # Several intermediate orientations while the load clears the fixture.
    assert all(any(abs(lean(p) - target) < 0.01 for p in piece[938:1179])
               for target in (0.5, 0.4, 0.3, 0.2, 0.1))
    assert any(not p["contacts"] for p in piece[1879:1900])
    assert all(p["contacts"] == ["tray"] and lean(p) < 0.01 for p in piece[-180:])
    assert all(math.hypot(*p["v"]) < 0.04 and math.hypot(*p["omega"]) < 0.1 for p in piece[-90:])
    goal = rows[-1]["goal"]
    assert rows[-1]["passed"] == 4 and goal["success"] and goal["held"] >= goal["hold"] == 90
    assert goal["distance"] < 0.02 and goal["angle_error"] < 0.03
    print(f"ok Righting suspended lean {lean(piece[938]):.4f} -> {lean(piece[1178]):.4f} rad, "
          f"placed {goal['distance']:.5f} m, {goal['angle_error']:.5f} rad, held {goal['held']}")


def controls(cli, directory, tape):
    def rejected(model, commands):
        p = subprocess.run([*cli, "run", model, "--require-held"], input=actions(commands),
                           stdout=subprocess.PIPE, timeout=15)
        assert p.returncode == 3
        rows = list(map(json.loads, p.stdout.splitlines()))
        assert all(r["ok"] for r in rows) and not rows[-1]["goal"]["success"]
        return rows

    scene = json.loads(MODEL.read_text())
    assert not scene.get("impulses")
    assert all(d["type"] in ("slide", "hinge") and "piece" not in (d["a"], d["b"])
               for d in scene["drives"])
    for part in scene["bodies"]:
        if part["id"] in FINGERS:
            part["friction"] = 0
    slippery = directory / "slippery.json"
    slippery.write_text(json.dumps(scene))
    missed = rejected(slippery, tape)
    assert missed[5]["passed"] == 1 and missed[-1]["passed"] == 1
    assert "plate" in missed[6]["bodies"]["piece"]["contacts"]

    released = rejected(MODEL, tape[:6] + [dict(op="step", ticks=180, set=dict(jaw1=0, jaw2=0))])
    assert released[-2]["bodies"]["piece"]["p"][1] > 1
    assert "plate" in released[-1]["bodies"]["piece"]["contacts"]
    tilted = rejected(MODEL, tape[:6] + [dict(tape[6], set={})] + tape[7:])[-1]
    assert tilted["passed"] == 2 and tilted["bodies"]["piece"]["contacts"] == ["tray"]
    assert lean(tilted["bodies"]["piece"]) > 1.4
    assert rejected(directory / "42" / "model.json", tape)[-1]["passed"] < 4
    print("ok Righting controls rejected zero friction, early release, locked tilt and stale tape")


def feedback(kx, directory):
    # Seed 40 exposes a side wall that defeats an untrimmed least-squares fit.
    seeds = (None, 2, 10, 40, 42, 52, 68, 86, 106)
    for seed in seeds:
        out = directory / str(seed)
        cmd = [sys.executable, EXAMPLE, "--kx", kx, "--out", out]
        if seed is not None:
            cmd.extend(["--seed", str(seed), "--noise-mm", "2", "--dropout", "0.05"])
        result = json.loads(subprocess.check_output(cmd, timeout=30))
        assert result["success"] and result["replay_identical"] and result["held"] >= 90
        assert result["scan_error_m"] < 0.02 and result["scan_error_rad"] < 0.025
        assert abs(result["lifted_angle_rad"] - result["initial_tilt_rad"]) < 0.025
        assert result["upright_angle_rad"] < 0.035
        assert result["error_m"] < 0.025 and result["angle_error_rad"] < 0.03
        log = (out / "observations.jsonl").read_bytes()
        assert log == (out / "replay.jsonl").read_bytes()
        states = list(map(json.loads, log.splitlines()))
        assert set(states[2]["scan"]) == {"ray", "width", "height", "fov_y", "aspect", "distances"}
        for state in states:
            assert set(state) <= {"v", "ok", "scene", "hz", "tick", "drives", "rays", "touch", "scan"}
            assert set(state["touch"]) == FINGERS
            assert all(set(r) == {"distance"} for r in state["rays"].values())
        if seed is None:
            assert (out / "actions.jsonl").read_bytes() == TAPE.read_bytes()
        if seed == 10:
            assert states[4]["rays"]["gap"]["distance"] is None and result["tick"] > 2218

    # A missing scan must stop before closing or approaching the part.
    out = directory / "blind"
    result = subprocess.run([sys.executable, EXAMPLE, "--kx", kx, "--out", out, "--dropout", "1"],
                            capture_output=True, timeout=15)
    assert result.returncode != 0
    tape = [json.loads(line) for line in (out / "actions.jsonl").read_text().splitlines()]
    assert [c["op"] for c in tape] == ["step", "scan"] and not tape[0]["set"]
    print(f"ok Righting {len(seeds)} depth-guided replays and stop on range loss")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", nargs="?", default="./build/kx")
    parser.add_argument("--files-only", action="store_true", help="Test before embedding the preset")
    args = parser.parse_args()
    cli = [args.kx, "robot"]
    tape = list(map(json.loads, TAPE.read_text().splitlines()))
    check_motion(cli, tape, args.files_only)
    with tempfile.TemporaryDirectory() as directory:
        feedback(args.kx, Path(directory))
        controls(cli, Path(directory), tape)


if __name__ == "__main__":
    main()
