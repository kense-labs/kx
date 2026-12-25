"""Check sensor-only drone navigation, controls and replay after three impacts."""
import argparse
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
EXAMPLE = ROOT / "examples" / "inertial.py"


def lines(path):
    return list(map(json.loads, path.read_bytes().splitlines()))


def episode(kx, out, reverse):
    cmd = [sys.executable, EXAMPLE, "--kx", kx, "--out", out]
    if reverse:
        cmd.append("--reverse")
    report = json.loads(subprocess.check_output(cmd, timeout=30))
    assert report == json.loads((out / "summary.json").read_text())
    assert report["passed"] and report["replay_identical"] and report["reverse"] == reverse
    assert report["tick"] == 1740 and report["seed"] == 40
    assert report["noise_mm"] == 2 and report["dropout"] == 0.05
    assert report["final_error_m"] < 0.005 and report["held"] >= 120
    assert report["calm_success"] and not report["fixed_success"] and report["fixed_error_m"] > 1

    scene = json.loads((out / "model.json").read_text())
    base = json.loads((ROOT / "scenes" / "drone.json").read_text())
    assert scene["bodies"][:2] == base["bodies"] and scene["drives"] == base["drives"]
    assert scene["goal"] == base["goal"] and scene["imus"] == [dict(id="nav", link="frame")]
    assert [i["tick"] for i in scene["impulses"]] == [300, 780, 1260]
    sensors = lines(out / "observations.jsonl")
    audit = lines(out / "audit.jsonl")
    estimated = lines(out / "estimates.jsonl")
    tape = lines(out / "actions.jsonl")
    assert len(audit) == len(sensors) == len(estimated) == len(tape) + 1 == 1741
    assert all(cmd["op"] == "step" and cmd["ticks"] == 1 for cmd in tape)
    missing = 0
    for tick, (obs, full, est) in enumerate(zip(sensors, audit, estimated)):
        assert tick == full["tick"] == est["tick"] == obs["tick"]
        assert obs.keys() == {"v", "ok", "scene", "hz", "tick", "drives", "rays", "imu"}
        assert all(r.keys() == {"distance"} for r in obs["rays"].values())
        missing += sum(r["distance"] is None for r in obs["rays"].values())
        assert obs["imu"] == full["imu"]
        sample = obs["imu"]["nav"]
        assert sample.keys() == {"valid", "gyro", "specific_force"}
        assert sample["valid"] == (tick > 0)
        assert all(0 <= d["target"] <= 5 for d in obs["drives"].values())
        body = full["bodies"]["frame"]
        assert not body["contacts"]
        assert math.dist(est["p"], body["p"]) < 0.01
        assert math.dist(est["v"], body["v"]) < 0.05
        assert math.dist(est["q"], body["q"]) < 0.012
    assert 400 < missing < 850

    for stage in report["responses"]:
        tick = stage["tick"]
        imu = sensors[tick+1]["imu"]["nav"]
        assert math.hypot(*imu["specific_force"]) > 40
        if tick > 300:
            assert math.hypot(*imu["gyro"]) > 0.8
        first_response = tape[tick+1]["set"].values()
        assert max(first_response) - min(first_response) > 0.2
        assert stage["recovered"] and 120 < stage["recovery_ticks"] < 390
        assert 5 < stage["peak_tilt_deg"] < 18 and stage["peak_distance_m"] < 0.3
        end = audit[tick+480]
        assert end["goal"]["held"] >= 120 and end["goal"]["distance"] < 0.006
        assert math.hypot(*end["bodies"]["frame"]["omega"]) < 0.03

    fixed = lines(out / "fixed.jsonl")
    assert all(tape[t]["set"] == fixed[t // 120]["set"] for t in range(240))
    assert set(fixed[-1]["set"].values()) == {2.4525}
    assert lines(out / "calm-observations.jsonl")[-1]["goal"]["held"] >= 120
    assert lines(out / "fixed-observations.jsonl")[-1]["goal"]["held"] == 0
    original = (out / "observations.jsonl").read_bytes()
    assert original == (out / "replay.jsonl").read_bytes()
    commands = (out / "actions.jsonl").read_bytes()
    replay = subprocess.check_output(
        [kx, "robot", "run", out / "model.json", "--sensors-only", "--seed", "40",
         "--dropout", "0.05", "--noise-mm", "2", "--require-held"],
        input=commands + b'{"op":"reset"}\n' + commands, timeout=20)
    assert replay == original + original
    print("ok inertial", "reversed" if reverse else "original", "recovery",
          [s["recovery_ticks"] for s in report["responses"]], "ticks, exact sensor reset and replay")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", nargs="?", default="./build/kx")
    args = parser.parse_args()
    Path("build").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir="build", prefix="inertial-test.") as directory:
        normal, reverse = Path(directory) / "normal", Path(directory) / "reverse"
        episode(args.kx, normal, False)
        episode(args.kx, reverse, True)
        frozen = subprocess.run([args.kx, "robot", "run", reverse / "model.json", "--require-held",
                                 "--script", normal / "actions.jsonl"], capture_output=True, timeout=15)
        assert frozen.returncode == 3
        assert json.loads(frozen.stdout.splitlines()[-1])["goal"]["held"] == 0
        print("ok frozen actions fail on reversed disturbances")


if __name__ == "__main__":
    main()
