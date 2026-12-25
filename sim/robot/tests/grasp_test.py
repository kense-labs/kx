"""Black-box checks for KX depth-guided friction grasping and release."""
import argparse
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SCENE = ROOT / "scenes" / "gripper.json"
TAPE = ROOT / "tasks" / "gripper.jsonl"
FINGERS = {"finger1", "finger2"}


def per_tick(tape):
    for cmd in tape:
        if cmd["op"] == "scan":
            continue
        assert cmd["op"] == "step"
        yield json.dumps(dict(cmd, ticks=1)) + "\n"
        for _ in range(cmd["ticks"] - 1):
            yield '{"op":"step","ticks":1}\n'


def motion(cli, tape, files_only):
    run = [*cli, "run", SCENE, "--require-held"]
    demo = subprocess.check_output([*run, "--script", TAPE], timeout=15)
    if not files_only:
        assert demo == subprocess.check_output([*cli, "demo", "gripper", "--require-held"], timeout=15)
    dense = subprocess.check_output(run, input="".join(per_tick(tape)).encode(), timeout=20)
    ticks = dense.splitlines()
    assert len(ticks) == 2119
    for line in demo.splitlines():
        state = json.loads(line)
        if "scan" not in state:
            assert ticks[state["tick"]] == line
    rows = [json.loads(line) for line in ticks]
    assert all(r["ok"] and r["tick"] == i and r["hz"] == 120 for i, r in enumerate(rows))
    piece = [r["bodies"]["piece"] for r in rows]
    assert math.isclose(piece[0]["mass"], 0.6804, abs_tol=0.001)
    assert set(piece[662]["contacts"]) == FINGERS | {"plate"}
    assert all(10 < r["force"] < 30 for r in rows[662]["touch"].values())
    # No palm, floor, barrier or tray support in flight. Both jaws must touch
    # through the lift, turn, crossing and controlled descent.
    assert all(set(p["contacts"]) == FINGERS for p in piece[700:1779])
    assert min(p["p"][1] for p in piece[902:1569]) > 1
    assert rows[902]["goal"]["angle_error"] > 0.5
    assert abs(piece[1352]["p"][0]) < 0.03 and rows[1352]["goal"]["angle_error"] < 0.04
    assert any(not p["contacts"] for p in piece[1779:1810])
    assert all(p["contacts"] == ["tray"] for p in piece[-180:])
    assert all(not r["contact"] for r in rows[-1]["touch"].values())
    assert all(math.hypot(*p["v"]) < 0.04 and math.hypot(*p["omega"]) < 0.1 for p in piece[-90:])
    goal = rows[-1]["goal"]
    assert rows[-1]["passed"] == 4 and goal["success"] and goal["held"] >= goal["hold"] == 90
    assert goal["distance"] < 0.02 and goal["angle_error"] < 0.03
    print(f"ok Gripper lift={piece[902]['p'][1]:.4f} m, placed={goal['distance']:.5f} m, "
          f"angle={goal['angle_error']:.5f} rad, held={goal['held']}")


def controls(cli, directory, tape):
    def rejected(model, actions):
        data = "".join(json.dumps(c) + "\n" for c in actions).encode()
        p = subprocess.run([*cli, "run", model, "--require-held"], input=data,
                           stdout=subprocess.PIPE, timeout=15)
        assert p.returncode == 3
        rows = list(map(json.loads, p.stdout.splitlines()))
        assert all(r["ok"] for r in rows) and not rows[-1]["goal"]["success"]
        return rows

    scene = json.loads(SCENE.read_text())
    assert not scene.get("impulses")
    assert all(d["type"] in ("slide", "hinge") and "piece" not in (d["a"], d["b"])
               for d in scene["drives"])
    for part in scene["bodies"]:
        if part["id"] in FINGERS:
            part["friction"] = 0
    slippery = directory / "slippery.json"
    slippery.write_text(json.dumps(scene))
    unlifted = rejected(slippery, tape)
    assert set(unlifted[5]["bodies"]["piece"]["contacts"]) == FINGERS | {"plate"}
    assert unlifted[6]["bodies"]["piece"]["contacts"] == ["plate"]
    assert unlifted[-1]["passed"] == 1 and unlifted[-1]["goal"]["distance"] > 1.8

    # With the original friction, opening the fingers above the plate drops
    # the load straight back. Skipping wrist rotation reaches the tray askew.
    released = rejected(SCENE, tape[:6] + [dict(op="step", ticks=180, set=dict(jaw1=0, jaw2=0))])
    assert released[-2]["bodies"]["piece"]["p"][1] > 1
    assert released[-1]["bodies"]["piece"]["contacts"] == ["plate"]
    wrong = rejected(SCENE, tape[:6] + [dict(tape[6], set={})] + tape[7:])[-1]
    assert wrong["passed"] == 2 and wrong["bodies"]["piece"]["contacts"] == ["tray"]
    assert wrong["goal"]["distance"] < wrong["goal"]["radius"] and wrong["goal"]["angle_error"] > 0.5
    fixed = rejected(directory / "42" / "model.json", tape)
    assert fixed[-1]["goal"]["distance"] > 1.8
    print("ok Gripper controls rejected zero friction, early release, uncorrected yaw and stale tape")


def feedback(kx, directory):
    seeds = (None, 0, 2, 9, 19, 42, 56, 118)
    for seed in seeds:
        out = directory / str(seed)
        cmd = [sys.executable, ROOT / "examples" / "grasp.py", "--kx", kx, "--out", out]
        if seed is not None:
            cmd.extend(["--seed", str(seed), "--noise-mm", "2", "--dropout", "0.05"])
        result = json.loads(subprocess.check_output(cmd, timeout=30))
        assert result["success"] and result["replay_identical"] and result["held"] >= 90
        assert result["scan_error_m"] < 0.015 and result["scan_error_rad"] < 0.09
        assert result["error_m"] < 0.025 and result["angle_error_rad"] < 0.04
        log = (out / "observations.jsonl").read_bytes()
        assert log == (out / "replay.jsonl").read_bytes()
        states = list(map(json.loads, log.splitlines()))
        for state in states:
            assert set(state) <= {"v", "ok", "scene", "hz", "tick", "drives", "rays", "touch", "scan"}
            assert set(state["touch"]) == FINGERS
            assert all(set(r) == {"distance"} for r in state["rays"].values())
            assert all(set(t) == {"contact", "force"} for t in state["touch"].values())
        assert set(states[2]["scan"]) == {"ray", "width", "height", "fov_y", "aspect", "distances"}
        if seed is None:
            assert (out / "actions.jsonl").read_bytes() == TAPE.read_bytes()
        if seed == 9:
            assert states[3]["rays"]["gap"]["distance"] is None and result["tick"] > 2118
    print(f"ok Gripper {len(seeds)} depth-guided episodes and sensor replays")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", nargs="?", default="./build/kx")
    parser.add_argument("--files-only", action="store_true", help="Test before embedding the preset")
    args = parser.parse_args()
    cli = [args.kx, "robot"]
    tape = list(map(json.loads, TAPE.read_text().splitlines()))
    motion(cli, tape, args.files_only)
    with tempfile.TemporaryDirectory() as directory:
        feedback(args.kx, Path(directory))
        controls(cli, Path(directory), tape)


if __name__ == "__main__":
    main()
