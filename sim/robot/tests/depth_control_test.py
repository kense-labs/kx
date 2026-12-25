"""Check depth-only imitation, external evidence, polarity reversal and sensor loss."""

import json
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

from evaluate_depth import setup, tape_result, run
from use_test import KX, ROOT
from use_verify_test import check, alter
import depth_control

SEED = 126700
SCAN = {"width", "height", "fov_y", "aspect", "ray", "distances"}


def read(path):
    return json.loads(path.read_bytes())


def perform(folder, model, photo, *options):
    p = subprocess.run(
        [
            sys.executable,
            ROOT / "tools/robot_use.py",
            model,
            "按深度图对齐工具",
            "--kx",
            KX,
            "--reference",
            photo,
            "--seed",
            str(SEED),
            "--out",
            folder,
            *options,
        ],
        capture_output=True,
        timeout=75,
    )
    assert p.returncode == 3 and not p.stderr, (p.returncode, p.stdout, p.stderr)
    check(folder, success=False)
    return json.loads(p.stdout)["rounds"][0]


def inspect(path):
    ep = path / "round-01"
    assert read(ep / "job.json").keys() == {"instruction", "reference"}
    assert all(s.keys() == SCAN for s in read(ep / "reference.json").values())
    with (ep / "input.jsonl").open() as f:
        for line in f:
            data = json.loads(line)
            assert data.keys() == {"v", "tick", "hz", "controls"} | (
                {"scan"} if "scan" in data else set()
            )
            assert data["controls"] == list("abcdef")
            if "scan" in data:
                assert data["scan"].keys() == SCAN
    changes = [json.loads(x) for x in (ep / "policy.stderr").read_bytes().splitlines()]
    assert sum(e["event"] == "probe" for e in changes) >= 12
    assert any(
        e["event"] == "select_views" and len(set(e["views"])) == 2 for e in changes
    )


def exercise(root):
    setup(root, "lathe", SEED)
    model = root / "model.json"
    tape = root / "show.jsonl"
    assert tape_result(KX, model, tape)["physical"]
    assert not tape_result(KX, root / "reverse.json", tape)["physical"]
    for choice in ("active", "reversed"):
        row = run(root, KX, choice, SEED)
        assert (
            row["success"]
            and row["physical"]
            and row["held"] >= 60
            and row["corrections"] > 0
        )
        inspect(root / choice)
    active = root / "active/round-01"
    flipped = root / "reversed/round-01"
    assert (active / "actions.jsonl").read_bytes() != (
        flipped / "actions.jsonl"
    ).read_bytes()
    alter(
        root / "active",
        "round-01/pose-source.json",
        lambda s: s.update(steps=[dict(op="step", ticks=1)]),
        "pose_reference_mismatch",
    )
    print(
        "ok physical depth-only imitation, anonymous motors, changed polarity, altered demonstration"
    )

    photo = active / "reference.json"
    loss = perform(root / "lost", model, photo, "--dropout", "1")
    assert loss["stop"] == "no_depth" and loss["ticks"] == 0 and loss["scans"] == 1
    # One real but unrelated photograph. The policy uses v0 only, so the
    # independent all-camera postcondition must reject the inconsistent v2.
    reference = read(photo)
    before = reference["v2"]
    lines = (active / "input.jsonl").read_bytes().splitlines()
    image = json.loads(lines[3])["scan"]
    assert image["ray"] == "v2"
    reference["v2"] = image
    bad = root / "conflict.json"
    bad.write_text(json.dumps(reference))
    assert depth_control.compare(before, image)[2] > 0.008
    conflict = perform(root / "disagree", model, bad, "--view", "v0")
    assert (
        conflict["held"] >= 60 and conflict["views"] == ["v0"] and not conflict["stop"]
    )
    assert (
        conflict["error"] == "reference_mismatch"
        and conflict["reference_check"]["v2"]["error"] > 0.008
    )
    print(
        "ok loss of depth stops before motion, disjoint external view rejected after physical success"
    )


def recovery(root):
    # This reversed gantry previously stopped 43 mm and 25 degrees off target.
    # Capture the original trial, then withhold its drive commands entirely.
    import robot_pose

    seed = 126708
    setup(root, "bench", seed)
    moves = robot_pose.demo((root / "show.jsonl").read_bytes())
    views = robot_pose.capture(
        KX, read(root / "model.json"), root, moves, depth_only=True
    )
    target = root / "active/round-01/reference.json"
    target.parent.mkdir(parents=True)
    target.write_text(json.dumps(views, separators=(",", ":")) + "\n")
    row = run(root, KX, "reversed", seed)
    assert row["success"] and row["physical"] and row["held"] >= 60
    events = (root / "reversed/round-01/policy.stderr").read_bytes().splitlines()
    names = [json.loads(e)["event"] for e in events]
    assert (
        names.count("recover") == 1
        and names.count("recenter") == 1
        and names.count("confirm") == 2
    )
    print("ok automatic recovery after an incorrect local fit on a reversed gantry")


if __name__ == "__main__":
    with TemporaryDirectory() as d:
        exercise(Path(d))
    with TemporaryDirectory() as d:
        recovery(Path(d))
