"""Decision, transport and physical controls for an unknown two-axis mechanism."""

import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]
KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
RUN = ROOT / "tools/robot_transfer.py"
CHECK = ROOT / "tools/robot_grip_decisions.py"


def verify(d, code=0):
    p = subprocess.run([sys.executable, CHECK, d, "--transfer"], capture_output=True, timeout=20)
    assert p.returncode == code, (p.stdout, p.stderr)
    return json.loads(p.stdout)


def trial(d, kind, *opts, expected=0, dest="near"):
    args = [sys.executable, RUN, kind, dest, "--out", d, "--kx", KX, *opts]
    p = subprocess.run(args, capture_output=True, timeout=35)
    assert p.returncode == expected, (d, p.stdout[-1000:], p.stderr)
    report = json.loads(p.stdout)
    assert report == json.loads((d / "summary.json").read_bytes())
    assert report["success"] == (expected == 0) and report["replay_identical"]
    if not expected:
        assert (
            report["goal"]["held"] >= 90
            and report["passed"] == 5
            and report["safety"]["violation_at"] == -1
        )
        assert not report["policy_stop"] and report["identification"]["error_m"] < 0.005
    return report


def check(root):
    first = {}
    for kind in ("cart", "skew", "polar", "scara"):
        d = root / kind
        cold = trial(d, kind)
        first[kind] = d / "experience.json"
        assert cold["identification"]["samples"] == 7
        assert not cold["identification"]["reused"]
        r = trial(
            root / (kind + "-warm"),
            kind,
            "--load",
            first[kind],
            "--view",
            "14",
            "--seed",
            "31",
            "--wiring",
            "7",
        )
        assert r["identification"]["reused"] and r["identification"]["samples"] == 3
        assert r["identification"]["tick"] < cold["identification"]["tick"]
        assert verify(root / (kind + "-warm"))["observations_sha256"] == r["observations_sha256"]
        assert (d / "replay.jsonl").read_bytes() == (d / "observations.jsonl").read_bytes()
        with (d / "observations.jsonl").open("rb") as f:
            for v in map(json.loads, f):
                assert v["scene"] == "episode" and not v.keys() & {
                    "bodies",
                    "goal",
                    "loads",
                    "safety",
                    "checkpoints",
                }
                assert set(v["ranges"]) == {f"r{i}" for i in range(16)}
                assert all(set(point) == {"distance"} for point in v["ranges"].values())
    # With a narrow socket, missing contact for even one airborne tick
    # invalidates the lift. A low-force box needs a smooth wrist trajectory.
    light = trial(
        root / "light",
        "scara",
        "--family",
        "box",
        "--condition",
        "fragile",
        "--seed",
        "45",
        "--view",
        "55",
        "--wiring",
        "5",
        "--rig",
        "5",
        "--socket",
        "1105",
        dest="far",
    )
    assert light["checkpoints"][1]["contact_lost_at"] == -1
    assert light["goal"]["distance"] <= 0.014 and light["goal"]["angle_error"] <= 0.055
    assert "offset" in verify(root / "light")["events"]
    match = trial(root / "fit", "scara", "--wiring", "7", "--socket", "17")
    assert match["scans"] == 2 and match["goal"]["distance"] < 0.01
    assert verify(root / "fit")["events"][:2] == ["locate", "seat"]
    # Changing only the fixture leaves the first depth frame unchanged.
    alt = trial(root / "different", "scara", "--wiring", "7", "--socket", "22")
    assert match["actions_sha256"] != alt["actions_sha256"]

    def scans(d):
        with (d / "observations.jsonl").open("rb") as f:
            return [r["scan"] for r in map(json.loads, f) if "scan" in r]

    a, b = scans(root / "fit"), scans(root / "different")
    assert a[0] == b[0] and a[1] != b[1]
    swap = subprocess.run(
        [
            KX,
            "robot",
            "run",
            root / "different/model.json",
            "--script",
            root / "fit/actions.jsonl",
            "--require-held",
        ],
        capture_output=True,
        timeout=30,
    )
    assert swap.returncode == 3 and json.loads(swap.stdout.splitlines()[-1])["safety"]["violation_at"] > 0

    # A gantry and an oblique pair are both slide/slide. Only motion distinguishes them.
    d = root / "wrong"
    bad = trial(d, "skew", "--load", first["cart"])
    assert bad["identification"]["discarded"] and not bad["identification"]["reused"]
    for f in ("actions.jsonl", "audit.jsonl", "observations.jsonl"):
        assert (d / f).read_bytes() == (root / "skew" / f).read_bytes()
    # Strip all evaluator metadata, keep only the operator's instruction and calibration.
    task = json.loads((d / "task.json").read_bytes())
    (d / "task.json").write_text(json.dumps({k: task[k] for k in ("destination", "mode", "max_effort")}))
    for f in (
        "original-model.json",
        "model.json",
        "summary.json",
        "audit.jsonl",
        "experience.json",
        "replay.jsonl",
    ):
        (d / f).unlink()
    assert verify(d)["ok"]
    observations = d / "observations.jsonl"
    raw = observations.read_bytes()
    start, rest = raw.split(b"\n", 1)
    initial = json.loads(start)
    initial["ranges"]["r1"]["anchor"] = [0, 0, 0]
    observations.write_bytes(json.dumps(initial).encode() + b"\n" + rest)
    assert verify(d, 2)["error"] == "invalid_ranges"
    # Keep valid fields. Change sensor data actually used by the identification.
    lines = raw.splitlines(keepends=True)
    for i, line in enumerate(lines):
        r = json.loads(line)
        if 111 < r["tick"] <= 131:
            r["ranges"]["r1"]["distance"] = 5.0
            lines[i] = json.dumps(r).encode() + b"\n"
    observations.write_bytes(b"".join(lines))
    verify(d, 3)
    observations.write_bytes(raw)
    (d / "prior.json").write_bytes(first["skew"].read_bytes())
    verify(d, 3)
    for bad_model in ({}, dict(v=1, order=[0, 0], spin=[1, -1], vectors=[[0, 0]] * 3, angle=0)):
        (root / "invalid").write_text(json.dumps(bad_model))
        proc = subprocess.run(
            [
                sys.executable,
                RUN,
                "skew",
                "near",
                "--kx",
                KX,
                "--load",
                root / "invalid",
                "--out",
                root / "unstarted",
            ],
            capture_output=True,
            timeout=10,
        )
        assert proc.returncode == 2 and not (root / "unstarted").exists()
    a = trial(root / "limited", "polar", "--max-effort", "4", expected=3)
    assert "operator limit" in a["policy_stop"] and a["passed"] == 1
    assert verify(root / "limited")["policy_stop"] == a["policy_stop"]
    b = trial(root / "blind", "scara", "--dropout", "1", expected=3)
    assert b["policy_stop"] and not b["identification"] and b["tick"] == 111
    print("ok transfer: four mechanisms, rewiring, stale prior, tampering, cap and blackout")


if __name__ == "__main__":
    with TemporaryDirectory() as tmp:
        check(Path(tmp))
