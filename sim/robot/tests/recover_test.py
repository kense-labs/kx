"""Verify KX drone recovery, counterexamples, command recording and deterministic replay."""
import argparse
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

EXAMPLE = Path(__file__).resolve().parents[1] / "examples" / "recover.py"


def read_lines(path):
    return [json.loads(line) for line in path.read_bytes().splitlines()]


def trial(kx, out, reverse):
    command = [sys.executable, EXAMPLE, "--kx", kx, "--out", out]
    if reverse:
        command.append("--reverse")
    report = json.loads(subprocess.check_output(command, timeout=30))
    assert report == json.loads((out / "summary.json").read_text())
    assert report["passed"] and report["replay_identical"] and report["reverse"] == reverse
    model = json.loads((out / "model.json").read_text())
    events = model.pop("impulses")
    assert model == json.loads(subprocess.check_output([kx, "robot", "describe", "drone"], timeout=5))
    assert [e["tick"] for e in events] == [300, 780, 1260]
    assert len(report["responses"]) == len(events)

    # Equal thrust works in calm air, then fails on the very same goal with impulses.
    calm = read_lines(out / "calm-observations.jsonl")
    fixed = read_lines(out / "fixed-observations.jsonl")
    assert calm[-1]["goal"]["success"] and calm[-1]["goal"]["held"] >= 120
    assert not fixed[-1]["goal"]["success"] and fixed[-1]["goal"]["held"] == 0
    assert fixed[-1]["impulses_applied"] == 3
    assert all(set(a["set"].values()) == {2.4525} for a in read_lines(out / "fixed.jsonl")[2:])
    tape = (out / "feedback.jsonl").read_bytes()
    trace = (out / "feedback-observations.jsonl").read_bytes()
    assert trace == (out / "replay.jsonl").read_bytes()
    replay = subprocess.check_output(
        [kx, "robot", "run", out / "model.json", "--require-success"],
        input=tape + b'{"op":"reset"}\n' + tape, timeout=15)
    assert replay == trace + trace

    rows = [json.loads(line) for line in trace.splitlines()]
    assert [s["tick"] for s in rows] == [0, 120, *range(240, 1741, 4)]
    assert len(fixed) == len(rows)
    assert rows[:3] == fixed[:3]
    for state in rows:
        assert state["ok"] and state["hz"] == 120
        assert state["impulses_applied"] == sum(e["tick"] < state["tick"] for e in events)
        assert not state["bodies"]["frame"]["contacts"]
        assert all(0 <= d["target"] <= 5 for d in state["drives"].values())
    indexed = {s["tick"]: s for s in rows}
    assert indexed[300]["goal"]["distance"] < 0.001 and not indexed[300]["goal"]["success"]

    for i, event in enumerate(events):
        tick = event["tick"]
        first = indexed[tick + 4]
        assert first["goal"]["held"] == 0
        # The first response arrives before the controller can react to the kick.
        frame = first["bodies"]["frame"]
        assert math.dist(frame["v"], event["impulse"]) < 0.025
        if "point" in event:
            assert math.hypot(*frame["omega"]) > 0.8
        else:
            assert math.hypot(*frame["omega"]) < 0.001
        reacting = [d["target"] for d in indexed[tick + 8]["drives"].values()]
        assert max(reacting) - min(reacting) > 0.2
        final = indexed[tick + 480]
        response = report["responses"][i]
        assert response["recovered"] and 120 <= response["recovery_ticks"] < 400
        assert 0.08 < response["peak_distance_m"] < 0.30
        assert 3 < response["peak_tilt_deg"] < 18
        assert final["goal"]["held"] >= 120 and final["goal"]["distance"] < 0.002
        assert math.hypot(*final["bodies"]["frame"]["v"]) < 0.005
        if i:
            assert 0.05 < response["peak_height_error_m"] < 0.10
    print("ok", "reversed" if reverse else "original", "disturbances, recovery ticks",
          [r["recovery_ticks"] for r in report["responses"]], "and exact reset replay")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", nargs="?", default="./build/kx")
    args = parser.parse_args()
    Path("build").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir="build", prefix="recover-test.") as work:
        original, reverse = Path(work) / "original", Path(work) / "reverse"
        trial(args.kx, original, False)
        trial(args.kx, reverse, True)
        # Reusing the original commands on reversed impulses loses the goal.
        # Recomputing them from observations above recovers it.
        frozen = subprocess.run([args.kx, "robot", "run", reverse / "model.json",
                                 "--script", original / "feedback.jsonl", "--require-success"],
                                stdout=subprocess.PIPE, timeout=10)
        assert frozen.returncode == 3
        assert not json.loads(frozen.stdout.splitlines()[-1])["goal"]["success"]
        print("ok frozen actions fail under reversed disturbances")


if __name__ == "__main__":
    main()
