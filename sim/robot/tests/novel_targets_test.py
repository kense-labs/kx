"""Physically teach and replay E/F/G on exactly the same rigs as A/B/A and C/D/A."""

import hashlib
import json
import math
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from itertools import combinations
from pathlib import Path
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]
KX = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build/kx").resolve(strict=True)
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / "tools"))
import robot_station as station
import robot_catalog
import variable_holdout
import variable_rigs

KINDS = ("stamp", "indexer", "rail")


def line(obj):
    return (json.dumps(obj, separators=(",", ":"), allow_nan=False) + "\n").encode()


def replay(folder, proof):
    raw = subprocess.check_output(
        [KX, "robot", "run", "model.json", "--script", "show.jsonl", "--require-held"],
        cwd=folder,
        timeout=30,
    )
    assert hashlib.sha256(raw).hexdigest() == proof["audit_sha256"]
    start, *states = map(json.loads, raw.splitlines())
    assert len(states) == 3 and states[-1]["passed"] == 2 and states[-1]["goal"]["success"]
    scene = json.loads((folder / "model.json").read_bytes())
    goals = [*scene.pop("checkpoints"), scene.pop("goal")]
    assert len(goals) == 3
    for i, (state, target) in enumerate(zip(states, goals)):
        assert target["radius"] == 0.03 and target["angle_tolerance"] == 0.08
        assert target["max_speed"] == 0.05 and target["max_angular_speed"] == 0.1
        body = state["bodies"]["tool"]
        assert body["p"] == target["point"] and body["q"] == target["quat"]
        assert math.hypot(*body["v"]) <= 0.05 and math.hypot(*body["omega"]) <= 0.1
        score = state["checkpoints"][i] if i < 2 else state["goal"]
        assert score["held"] >= target["hold"] == 60 and proof["held"][i] >= 60
        previous = states[i - 1]["tick"] if i else 0
        assert previous < score["completed_at"] <= state["tick"] == proof["at"][i]
    return scene, start["bodies"]["tool"]["p"], [g["point"] for g in goals]


def check_machine(kind, seed, tmp):
    rig, args = (variable_holdout, (seed,)) if kind == "indexer" else (variable_rigs, (kind, seed))
    original = line(rig.machine(*args))
    prior, frames = [], []
    for variant in range(3):
        folder = tmp / f"{kind}-{seed}-{variant}"
        proof = station.teach_path(KX, kind, seed, 3, folder, variant)
        assert (folder / "original-model.json").read_bytes() == original
        scene, home, points = replay(folder, proof)
        if variant == 0:
            hardware = scene
        assert hardware == scene  # Includes solver order, motor polarity and all three cameras.
        if variant < 2:
            old_tape = b"".join(map(line, rig.steps(*args, variant)))
            assert (folder / "show.jsonl").read_bytes() == old_tape
            prior.extend(points)
            frames.extend(proof["frame_sha256"])
    assert len(set(proof["frame_sha256"])) == 3
    assert not set(frames).intersection(proof["frame_sha256"])
    if seed == 0:
        # Independently enter through the public CLI and compare every artefact.
        copy = tmp / f"{kind}-copy"
        subprocess.check_output(
            [
                sys.executable, "-B", ROOT / "tools/robot_station.py", kind,
                "--path", "3", "--variant", "2", "--seed", "0", "--kx", KX, "--out", copy,
            ],
            cwd=tmp,
            timeout=30,
        )
        for f in folder.iterdir():
            assert f.read_bytes() == (copy / f.name).read_bytes()
    distances = (
        min(math.dist(p, q) for p in points for q in prior),
        min(math.dist(p, q) for p, q in combinations(points, 2)),
        min(math.dist(p, home) for p in points),
    )
    assert min(distances) > 0.09, (kind, seed, distances)
    return distances


def test_rig(kind, tmp):
    runs = [check_machine(kind, seed, tmp) for seed in range(5)]
    old, new, home = (min(d) for d in zip(*runs))
    print(f"ok {kind} seeds 0..4, min distance (m) to old={old:.4f}, new={new:.4f}, home={home:.4f}")


if __name__ == "__main__":
    variants = robot_catalog.listing()["trajectory"]["variants"]
    assert all(variants[k] == [0, 1, 2] for k in KINDS)
    with TemporaryDirectory() as work:
        tmp = Path(work)
        for kind, stops in (("bench", 3), ("stamp", 5)):
            try:
                station.teach_path(KX, kind, 0, stops, tmp / "invalid", 2)
            except ValueError as error:
                assert str(error) in ("unsupported_variant", "expected_three_stops")
            else:
                raise AssertionError("unexpected support for E/F/G")
        with ThreadPoolExecutor(max_workers=3) as workers:
            jobs = [workers.submit(test_rig, kind, tmp) for kind in KINDS]
            for job in jobs:
                job.result()
