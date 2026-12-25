"""End-to-end tests for one policy, anonymous controls, model reuse and refusal."""

import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

from evaluate_discovery import inspect
from evaluate_route import ROOT, TASKS, episode, read_end, swapped
import identify

KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
ROBOT = ROOT / "sim" / "robot"


def run(folder, kind, task=TASKS[0], seed=3, **kwargs):
    result = episode(kind, task, folder, kx=KX, seed=seed, discover=True, **kwargs)
    info, first = inspect(folder, result)
    assert info["success"] and not info["policy_stop"] and not (folder / "calibration.json").exists()
    assert info["ready_at"] and max(info["held_out_errors_m"]) < 0.025
    assert info["samples"] == (0 if info["reused"] else 8)
    return info, first


def transfer(root):
    start = root / "start"
    source, _ = run(start, "scara", "按红键")
    prior = start / "experience.json"
    raw, learning = identify.read_experience(prior)
    assert set(learning) == {"version", "types", "samples"} and len(learning["samples"]) == 11
    assert all(len(q) == len(xy) == 2 for q, xy in learning["samples"])
    new = dict(seed=43, post="returning", wiring=7)
    fresh, first = run(root / "new", "scara", **new)
    warm, again = run(root / "old", "scara", load=prior, **new)
    assert first == again and not fresh["reused"] and warm["reused"]
    assert warm["ready_at"] < fresh["ready_at"] and warm["reroutes"] == fresh["reroutes"] == 2
    assert source["experience_sha256"] == warm["prior_sha256"] == warm["experience_sha256"]
    assert prior.read_bytes() == raw == (root / "old" / "prior.json").read_bytes()
    result, _ = run(root / "changed", "scara", rig=1, wiring=1, seed=43, post="returning", load=prior)
    assert (
        result["discarded"]
        and not result["reused"]
        and result["experience_sha256"] != source["experience_sha256"]
    )
    assert len(result["validation_m"]) > 2 and max(result["validation_m"]) > 0.026
    print("ok remapped three reversed drives, independent validation and stale geometry recovery")


def twins(root):
    a, b = root / "original", root / "reversed"
    original, first = run(a, "plotter", post="crossing")
    reversed_axis, later = run(b, "plotter", wiring=1, post="crossing")
    assert first == later and original["passed"] == reversed_axis["passed"] == 6
    assert not swapped(KX, a, b)["success"] and not swapped(KX, b, a)["success"]
    print("ok one reversed drive, identical initial RGB-D and two failed tape swaps")


def fixtures(root):
    for k in ("skew", "compass"):
        path = root / k
        r, _ = run(path, k, post="returning")
        assert r["passed"] == 6 and r["reroutes"] == 2
        scene = json.loads((path / "original-model.json").read_bytes())
        assert dict(scene, name=k) == json.loads((ROBOT / "scenes" / (k + ".json")).read_bytes())
        assert (path / "actions.jsonl").read_bytes() == (ROBOT / "tasks" / (k + ".jsonl")).read_bytes()
    print("ok live policy reproduces both embedded demonstrations exactly")
    # Regression for the spurious child-hull contact at tick 2943.
    path = root / "polar"
    info, _ = run(path, "polar", TASKS[6], seed=454, rig=1042, post="returning")
    audit = (json.loads(x) for x in (path / "audit.jsonl").read_bytes().splitlines())
    bodies = next(r["bodies"] for r in audit if r["tick"] == 2943)
    assert math.dist(bodies["blue"]["p"], bodies["violet"]["p"]) > 0.40
    assert info["safety"]["violation_at"] == -1 and info["passed"] == 6
    print("ok physically separated pucks remain safe through the second detour")
    belt = root / "belt"
    result = episode("belt_cell", "把中间的积木送到收集槽", belt, kx=KX, seed=4, discover=True)
    assert result["success"] and result["passed"] == 4 and result["replay_identical"]
    note = json.loads((belt / "policy.stderr").read_text())
    assert note["event"] == "intercept" and note["reference"] == "middle" and note["target"] == "green"
    assert not (belt / "experience.json").exists()
    print("ok same entry point identifies a single-actuator conveyor")


def detours(root):
    folder = root / "occluded"
    r, _ = run(folder, "scara", TASKS[2], seed=27010, rig=5110, wiring=2, post="returning")
    assert r["reroutes"] == 2
    correction = next(
        e
        for e in map(json.loads, (folder / "policy.stderr").read_bytes().splitlines())
        if e["event"] == "occlusion"
    )
    state = next(
        o
        for o in map(json.loads, (folder / "audit.jsonl").read_bytes().splitlines())
        if o["tick"] == correction["tick"]
    )
    truth = state["bodies"]["post"]["p"][::2]
    assert (
        math.dist(correction["centroid"], truth) > 0.035
        and math.dist(correction["corrected"], truth) < 0.012
    )
    for source, target in (("plotter", "skew"), ("skew", "plotter")):
        panel = root / ("prior-" + source)
        run(panel, source, "按红键", seed=127819, rig=5819)
        out = root / ("retreat-" + target)
        info, _ = run(
            out,
            target,
            TASKS[3],
            seed=27819,
            rig=5819,
            wiring=7,
            post="returning",
            load=panel / "experience.json",
        )
        assert info["discarded"] and info["reroutes"] == 2
        events = list(map(json.loads, (out / "policy.stderr").read_bytes().splitlines()))
        retreat = next(e for e in events if e["event"] == "backoff")
        survey = next(e for e in events if e["event"] == "survey")
        assert math.dist(retreat["waypoint"], survey["pucks"]["violet"]) >= 0.375
    print("ok occluded cap geometry, joint clearances and stale same-type prior")


def files(root):
    prior = root / "start" / "experience.json"
    out = root / "detected"
    result = episode("scara", "按金键", out, kx=KX, wiring=7, seed=43, load=prior)
    assert result["discover"] and result["identification"]["reused"]
    original = prior.read_bytes()
    for dest in (prior, root / "missing" / "test.json"):
        result = subprocess.run(
            [sys.executable, ROBOT / "examples/work_policy.py", "按红键", "--save", dest],
            capture_output=True,
            stdin=subprocess.DEVNULL,
            timeout=5,
        )
        assert result.returncode == 2 and not result.stdout and b"Traceback" not in result.stderr
    assert prior.read_bytes() == original
    print("ok experience autodetection, existing output and missing parent rejected before control")


def rejected(root):
    path = root / "blind"
    blind = episode("skew", TASKS[0], path, kx=KX, discover=True, dropout=1)
    assert not blind["success"] and blind["policy_stop"] and blind["replay_identical"]
    assert blind["identification"]["ready_at"] is None and not (path / "experience.json").exists()
    assert all(p["first_at"] == -1 for p in read_end(path)["touch_pairs"])
    assert not any(
        any(row.get("set", {}).values())
        for row in map(json.loads, (path / "actions.jsonl").read_bytes().splitlines())
    )
    bad = root / "bad.json"
    for memory in [
        dict(version=True, types=["hinge", "slide"], samples=[]),
        dict(version=1, types=["slide", "slide"], samples=[[[1.0, 0.0], [0.0, True]]] * 11),
        dict(
            version=1, types=["slide", "slide"], samples=[[[0.0, 1.0], [0.0, 0.8]]] * 11, task="hidden"
        ),
    ]:
        bad.write_text(json.dumps(memory))
        dest = root / "unwanted"
        trial = subprocess.run(
            [
                sys.executable,
                ROOT / "tools/robot_task.py",
                "plotter",
                TASKS[0],
                "--discover",
                "--load",
                bad,
                "--kx",
                KX,
                "--out",
                dest,
            ],
            capture_output=True,
            timeout=10,
        )
        assert trial.returncode == 2 and not dest.exists()
    axes = {"a": dict(type="slide"), "b": dict(type="slide")}
    try:
        identify.fit(axes, [([0, 0], [0, 0])] * 11)
    except RuntimeError:
        pass
    else:
        raise AssertionError("Singular fit should not produce control weights")
    print("ok missing visual evidence, invalid memories and singular motion data")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        transfer(root)
        twins(root)
        fixtures(root)
        detours(root)
        files(root)
        rejected(root)
