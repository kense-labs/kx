"""Check small cross-view pose conflicts and bounded rechecks on a frozen stamp."""

import json
import math
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]
KX = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build/kx").resolve(strict=True)
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import variable_rigs

VIEWS = ("v0", "v1", "v2")


def save(path, item):
    path.write_text(json.dumps(item, separators=(",", ":"), allow_nan=False) + "\n")


def read(path):
    return json.loads(path.read_bytes())


def cli(root, tool, *args, code=0):
    p = subprocess.run(
        [sys.executable, "-B", ROOT / f"tools/robot_{tool}.py", *args, "--kx", KX],
        cwd=root,
        env=dict(os.environ, PYTHONDONTWRITEBYTECODE="1", TMPDIR=str(root)),
        timeout=90,
        capture_output=True,
    )
    assert p.returncode == code, (tool, p.returncode, p.stdout[-720:], p.stderr[-360:])
    return json.loads(p.stdout)


def teach(root, offset):
    scene = variable_rigs.machine("stamp", 1)
    spindle = next(d for d in scene["drives"] if d["b"] == "tool")
    spindle.update(low=-1.65, high=1.65)
    tool = next(b for b in scene["bodies"] if b["id"] == "tool")
    tool["shapes"] = tool["shapes"][:1] + [
        dict(pos=[0, -0.101, 0], half=[0.147, 0.092, 0.147]),
        dict(pos=[0.087, -0.219, offset], half=[0.021, 0.026, 0.021]),
    ]
    save(root / "machine.json", scene)
    for name, target in (("home", 0), ("turned", math.pi / 2)):
        step = dict(op="step", ticks=360, set={spindle["id"]: target})
        save(root / "demo.jsonl", step)
        report = cli(
            root, "teach_pose", "machine.json", "--script", "demo.jsonl", "--tool", "tool", "--out", name
        )
        assert report["held"] >= 60
    a, b = [read(root / name / "model.json")["goal"] for name in ("home", "turned")]
    assert math.dist(a["point"], b["point"]) < 0.001
    angle = 2 * math.acos(abs(sum(x * y for x, y in zip(a["quat"], b["quat"]))))
    assert abs(angle - math.pi / 2) < 0.001
    home, turned = [read(root / name / "reference.json") for name in ("home", "turned")]
    differences = 0
    for view in VIEWS:
        residuals = []
        for x, y in zip(home[view]["distances"], turned[view]["distances"]):
            if x is None and y is None:
                continue
            if x is None or y is None:
                residuals.append(0.08)
                continue
            differences += abs(x - y) > 0.005
            residuals.append(min(0.08, abs(x - y)))
        assert len(residuals) >= 512 and sum(sorted(residuals)[-512:]) / 512 < 0.004
    assert 4 <= differences <= 8, differences


def align(root, name, model, reference, *, clean=False, success=False):
    options = ["--noise-mm", "0", "--dropout", "0"] if clean else []
    result = cli(
        root,
        "use",
        model,
        "align by depth",
        "--reference",
        reference,
        "--seed",
        "1",
        "--out",
        name,
        *options,
        code=0 if success else 3,
    )
    assert result["success"] is success
    verified = cli(root, "use_verify", name)
    assert verified["ok"] and verified["success"] is success
    assert (
        verified["decisions_identical"] and verified["replay_identical"] and verified["audit_identical"]
    )
    return result["rounds"][0]


def sparse(root):
    # Two views have partial evidence, neither contains a full unsupported
    # square. The home pose passes the native goal, but is not the given photo.
    teach(root, -0.045)
    home = align(root, "correct", "home/model.json", "home/reference.json", success=True)
    assert home["held"] >= 60 and home["angle_error"] < 0.001
    crossed = align(root, "crossed", "home/model.json", "turned/reference.json")
    assert crossed["held"] >= 60 and crossed["error"] == "reference_mismatch"
    assert all(view["error"] < 0.004 for view in crossed["reference_check"].values())
    print("ok sparse quarter-turn conflict rejected, matching photo accepted")


def frozen(root, name, scene, reference):
    for d in scene["drives"]:
        d["command_hold"] = dict(tick=0, ticks=60_000)
    save(root / "frozen.json", scene)
    row = align(root, name, "frozen.json", reference, clean=True)
    ep = root / name / "round-01"
    log = list(map(json.loads, (ep / "policy.stderr").read_bytes().splitlines()))
    (start,) = [e["tick"] for e in log if e["event"] == "inspect"]
    assert not any(e["event"] == "probe" and e["tick"] <= start for e in log)
    assert row["stop"] == "no_visible_response"
    (response,) = [e for e in log if e["event"] == "response"]
    assert response["changed"] == 0 and response["tick"] == row["ticks"]
    actions = list(map(json.loads, (ep / "actions.jsonl").read_bytes().splitlines()))
    tick, probes, shots = 0, [], {}
    for command in actions:
        if command["op"] == "step":
            if tick >= start:
                probes.append(command)
            tick += command["ticks"]
        elif tick > start:
            shots.setdefault(tick, set()).add(command["ray"])
    assert [a["ticks"] for a in probes] == [135, 135, 225, 225]
    p, m, p_again, m_again = (a["set"] for a in probes)
    assert p != m and p == p_again and m == m_again
    assert len(shots) == 4 and all(views == set(VIEWS) for views in shots.values())
    assert tick == row["ticks"] == start + 2 * 135 + 2 * 225
    assert log[-1]["event"] == "stop" and log[-1]["tick"] == tick
    assert (row["held"] >= 60) == (name == "inconsistent")
    print("ok", name, "stopped after two coarse probes and two longer three-view rechecks")


def stopped(root):
    # Both goal and image come from the actual quarter turn. Frozen commands
    # cannot reach it, and an exhaustive sweep would just spend more ticks.
    teach(root, 0.025)
    frozen(root, "unreachable", read(root / "turned/model.json"), "turned/reference.json")

    # Independently introduce one 2x2 depth inconsistency while the physical
    # target is already achieved. Physical success cannot override that stop.
    scene = variable_rigs.machine("stamp", 1)
    save(root / "plain.json", scene)
    save(root / "idle.jsonl", dict(op="step", ticks=360))
    cli(root, "teach_pose", "plain.json", "--script", "idle.jsonl", "--tool", "tool", "--out", "rest")
    reference = read(root / "rest/reference.json")
    plane = reference["v0"]["distances"]
    for y in (45, 46):
        for x in (63, 64):
            plane[y * 128 + x] -= 0.21
    save(root / "patch.json", reference)
    frozen(root, "inconsistent", read(root / "rest/model.json"), "patch.json")


if __name__ == "__main__":
    for test in (sparse, stopped):
        with TemporaryDirectory() as tmp:
            test(Path(tmp))
