"""A square die with one small raised feature must not alias a quarter turn."""

import json
import math
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import variable_holdout as indexer

SEED = 134100


def save(path, value):
    path.write_text(json.dumps(value, separators=(",", ":"), allow_nan=False) + "\n")


def load(path):
    return json.loads(path.read_bytes())


def teach(folder, cli):
    machine = indexer.machine(SEED)
    tool = next(b for b in machine["bodies"] if b["id"] == "tool")
    tool["shapes"] = tool["shapes"][:2] + [
        dict(pos=[0, 0.02, 0], half=[0.147, 0.105, 0.147]),
        dict(pos=[0.084, 0.145, 0], half=[0.02, 0.02, 0.02]),
    ]
    spindle = next(d for d in machine["drives"] if d["b"] == "tool")
    spindle.update(low=-1.56, high=1.56)
    save(folder / "blank.json", machine)
    step = indexer.steps(SEED)[0]
    step["ticks"] = 420
    for name, yaw in (("regular", -0.142), ("turned", -0.142 + math.pi / 2)):
        step["set"][spindle["id"]] = yaw
        save(folder / (name + ".jsonl"), step)
        cli(
            "robot_teach_pose.py",
            "blank.json",
            "--tool",
            "tool",
            "--script",
            name + ".jsonl",
            "--out",
            name,
        )
        assert cli("robot_teach_pose.py", "--verify", name)["verified"]

    models = [load(folder / name / "model.json") for name in ("regular", "turned")]
    a, b = [m.pop("goal") for m in models]
    assert models[0] == models[1] and math.dist(a["point"], b["point"]) < 0.001
    angle = 2 * math.acos(abs(sum(x * y for x, y in zip(a["quat"], b["quat"]))))
    assert abs(angle - math.pi / 2) < 0.001, angle

    # Keep the fixture sensitive to local evidence. The old mean of the
    # 512 largest per-view absolute residuals treated these as the same goal.
    p, q = [load(folder / name / "reference.json") for name in ("regular", "turned")]
    changed = 0
    for view in ("v0", "v1", "v2"):
        errors = []
        for x, y in zip(p[view]["distances"], q[view]["distances"]):
            if x is None and y is None:
                continue
            if x is None or y is None:
                errors.append(0.08)
                continue
            changed += abs(x - y) > 0.005
            errors.append(min(0.08, abs(round(x * 1000) / 1000 - y)))
        assert len(errors) >= 512 and sum(sorted(errors)[-512:]) / 512 < 0.004
    assert changed >= 4, changed
    print("ok two physically held poses, quarter turn,", changed, "common pixels differ by >5 mm")


def check(folder, kx):
    def cli(program, *args, codes=(0,)):
        result = subprocess.run(
            [sys.executable, "-B", ROOT / "tools" / program, *args, "--kx", kx],
            cwd=folder,
            env=dict(os.environ, TMPDIR=str(folder), PYTHONDONTWRITEBYTECODE="1"),
            capture_output=True,
            timeout=120,
        )
        assert result.returncode in codes, (
            program,
            args,
            result.returncode,
            result.stdout[-900:],
            result.stderr[-500:],
        )
        return json.loads(result.stdout)

    def align(model, reference, name, parent=None, *, fixed=False, demonstration=False, codes=(0,)):
        source = ["--learn-from", parent] if parent else []
        views = ["--view", "all"] if fixed else []
        target = (
            ["--demonstration", reference + "/show.jsonl"]
            if demonstration
            else ["--reference", reference + "/reference.json"]
        )
        seed = SEED + (1000 if parent or name.startswith("cold") else 0)
        return cli(
            "robot_use.py",
            model + "/model.json",
            "align by depth",
            *target,
            "--out",
            name,
            "--seed",
            str(seed),
            "--noise-mm",
            "2",
            "--dropout",
            "0.05",
            *source,
            *views,
            codes=codes,
        )

    teach(folder, cli)
    for name, fixed in (("cold", False), ("cold-all", True)):
        cold = align("turned", "turned", name, fixed=fixed)
        row = cold["rounds"][0]
        assert cold["success"] and row["held"] >= 60 and row["angle_error"] <= 0.08, row
        assert "experience" not in row
        log = (folder / name / "round-01/policy.stderr").read_bytes().splitlines()
        inspected = [e for e in map(json.loads, log) if e["event"] == "inspect"]
        assert inspected and inspected[0]["points"] >= 4, inspected
        proof = cli("robot_use_verify.py", name)
        assert proof["success"] and proof["decisions_identical"] and proof["audit_identical"]
        print("ok", name, "inspection resolved quarter turn", row["angle_error"], "rad")

    assert align("regular", "regular", "old")["success"]
    result = align("turned", "turned", "new", "old")
    row = result["rounds"][0]
    assert result["success"] and row["held"] >= 60 and row["angle_error"] <= 0.08, row
    assert row["experience"]["mapping"] == [1, 2, 3, 4, 5]
    events = (folder / "new/round-01/policy.stderr").read_bytes().splitlines()
    choices = [e["choice"] for e in map(json.loads, events) if e["event"] == "waypoint"]
    assert len(choices) == 1 and choices[0] != "transfer", choices
    verified = cli("robot_use_verify.py", "new", "--learn-from", "old")
    assert all(
        verified[key]
        for key in (
            "ok",
            "success",
            "experience_identical",
            "decisions_identical",
            "replay_identical",
            "audit_identical",
        )
    ), verified
    print("ok resolved quarter turn", choices[0], row["angle_error"], "rad")

    # A legitimate photo paired with a different physical goal can reproduce
    # every byte of a replay. It must never supply training data.
    for name, demo in (("cross", False), ("cross-all-demo", True)):
        cross = align("regular", "turned", name, fixed=demo, demonstration=demo, codes=(0, 3))
        row = cross["rounds"][0]
        if demo:
            assert row["source"] == "demonstration" and not cross["success"], row
            proof = cli("robot_use_verify.py", name)
            assert proof["ok"] and not proof["success"] and proof["audit_identical"]
        child = name + "-child"
        rejected = align("turned", "turned", child, name, codes=(2,))
        assert not rejected["success"] and not (folder / child).exists(), rejected
        print("ok", name, "rejected as parent, source session success", cross["success"])


if __name__ == "__main__":
    binary = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build/kx").resolve(strict=True)
    with TemporaryDirectory() as directory:
        check(Path(directory), binary)
