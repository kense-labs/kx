"""Anonymous contact policy, causality, stop conditions and independent regrading."""

import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
from unittest.mock import patch

from use_verify_test import KX, ROOT, RUN, alter, check, record
import fixture_cells
import fixture_control
import use_policy


JOB = "把手柄移到绿标并退销"
EN = "move the handle to green and retract the pin"


def lines(path):
    return list(map(json.loads, path.read_bytes().splitlines()))


def run(root, rig, guide, seed, *, locked=False, blank=False):
    d = root / f"{rig}-{guide}-{seed}-{locked}-{blank}"
    model = d.with_suffix(".json")
    model.write_text(json.dumps(fixture_cells.machine(rig, guide, seed, locked=locked)))
    success = not (locked or blank)
    record(
        d,
        model,
        EN if locked else JOB,
        "--seed",
        str(seed),
        "--dropout",
        "1" if blank else ".05",
        success=success,
    )
    model.unlink()
    assert check(d, success=success)["attempts"] == 1
    folder = d / "round-01"
    job = json.loads((folder / "job.json").read_bytes())
    assert set(job) == {"instruction"}
    row = json.loads((d / "summary.json").read_bytes())["rounds"][0]
    grade = row["fixture"]
    assert row["method"] == "guide" and grade["success"] == success
    frames = lines(folder / "input.jsonl")
    for f in frames:
        assert set(f) - {"scan"} == {"v", "tick", "controls", "tip", "hz"}
        assert f["controls"] == ["a", "b", "c"] and set(f["tip"]) == {
            "contact",
            "force",
        }
        if "scan" in f:
            cam = f["scan"]
            assert set(cam) - {"crop"} == {
                "ray",
                "width",
                "height",
                "rgb",
                "distances",
                "aspect",
                "fov_y",
            }
            assert cam["ray"] == "cam" and (cam["width"], cam["height"]) == (128, 96)
    events = lines(folder / "policy.stderr")
    if locked:
        assert row["stop"] == "obstructed_guide" and events[-2]["event"] == "unload"
        assert grade["withdraw_tick"] and grade["overload_tick"] is None
        assert not frames[-1]["tip"]["contact"] and grade["final_clearance_m"] >= 0.04
    elif blank:
        assert row["stop"] == "missing_pin" and not grade["contact_ticks"]
        assert all(a["op"] == "scan" for a in lines(folder / "actions.jsonl"))
    else:
        assert (
            grade["physical"] and grade["guided"] and grade["independent_ticks"] >= 60
        )
        assert (
            events[-2]["event"] == "withdraw"
            and sum(e["event"] == "probe" for e in events) == 3
        )
    return d, grade, frames, events


def intervene(left, right):
    """Swap just one crop after the probe. Keep the left-hand tactile history."""
    frames = left[2]
    probe_end = [e["tick"] for e in left[3] if e["event"] == "guide"][1]
    other_end = [e["tick"] for e in right[3] if e["event"] == "guide"][1]
    index = next(
        i for i, f in enumerate(frames) if "scan" in f and f["tick"] == probe_end
    )
    other = next(f["scan"] for f in right[2] if "scan" in f and f["tick"] == other_end)
    assert other["crop"] == frames[index]["scan"]["crop"]
    original = lines(left[0] / "round-01/policy.log")
    history = iter(frames[:index] + [dict(frames[index], scan=other)])
    actions, events = [], []

    def exchange(cmd):
        if cmd is not None:
            actions.append(cmd)
        return next(history)

    def report(event):
        events.append(event)
        if event["event"] == "guide" and event["tick"] == probe_end:
            assert event["bend"] > 0.15

    with (
        patch.object(
            Path, "read_text", side_effect=AssertionError("policy read model")
        ),
        patch.object(
            subprocess, "Popen", side_effect=AssertionError("policy launched simulator")
        ),
    ):
        try:
            use_policy.run(exchange, report, dict(instruction=JOB))
        except StopIteration:
            pass
        else:
            raise AssertionError(events[-1])
    assert actions[:index] == original[:index] and actions[index] != original[index]
    assert [e["bend"] for e in left[3] if e["event"] == "guide"][1] < -0.15
    assert events[-1]["event"] == "guide" and events[-1]["bend"] > 0.15


def overshoot():
    """An overrun outside the visual stopping band must change sides."""

    class Stage:
        ring, pin, goal = 0j, 0j, 0.84 + 0j
        tip = {"force": 0.0}
        recheck, first_touch, withdrawn = False, 0, False

        def __init__(self):
            self.events = []
            self.moves = []

        def event(self, name, **_):
            self.events.append(name)

        def shift(self, displacement, **_):
            self.moves.append(displacement)
            # Simulate a low-friction guide coasting 38 mm past the mark.
            self.ring = self.goal + (0.038 if len(self.moves) == 1 else 0)
            self.pin = self.ring + 0.064

        def withdraw(self):
            self.withdrawn = True

    stage = Stage()
    fixture_control.follow(stage)
    assert "reverse" in stage.events and stage.withdrawn
    assert len(stage.moves) == 2 and stage.moves[0].real > 0 > stage.moves[1].real


def main(root):
    overshoot()
    left, right = [run(root, "arm", g, 177100) for g in ("left", "right")]
    assert left[2][1] == right[2][1]
    before = left[1]["first_contact_tick"]
    assert before == right[1]["first_contact_tick"]
    prefix = [
        [
            a
            for f, a in zip(case[2], lines(case[0] / "round-01/actions.jsonl"))
            if f["tick"] < before
        ]
        for case in (left, right)
    ]
    assert len(prefix[0]) > 12 and prefix[0] == prefix[1]
    intervene(left, right)
    alter(
        left[0],
        "summary.json",
        lambda s: s["rounds"][0]["fixture"].update(independent_ticks=0),
        "session_summary_mismatch",
    )
    run(root, "cart", "slide", 3)
    run(root, "skew", "left", 10)
    run(root, "arm", "left", 177100, locked=True)
    run(root, "skew", "slide", 12, blank=True)
    retry = run(root, "arm", "right", 177117)
    assert any(e["event"] == "relieve" for e in retry[3])

    borderline = run(root, "arm", "left", 177312)
    assert sum(e["event"] == "recheck" for e in borderline[3]) == 1
    run(root, "arm", "left", 177312, locked=True)

    # Low resistance on initial contact, a small overrun and a wider
    # overrun were discovered in a separate 30-seed batch.
    run(root, "arm", "left", 177714)
    run(root, "arm", "left", 177714, locked=True)
    coast = run(root, "arm", "left", 177709)
    assert any(e["event"] == "coast" for e in coast[3])
    run(root, "arm", "right", 177723)

    pulse = run(root, "arm", "right", 178021)
    assert sum(e["event"] == "recheck" for e in pulse[3]) == 1
    run(root, "arm", "right", 178021, locked=True)

    broken = fixture_cells.machine("cart", "slide", 0)
    ring = next(b for b in broken["bodies"] if b["id"] == "handle")
    ring["shapes"] = [
        b for i, b in enumerate(ring["shapes"]) if i not in (0, 1, 7, 8, 9, 15)
    ]
    ring["density"] *= 16 / 10
    path = root / "open-rim.json"
    path.write_text(json.dumps(broken))
    result = subprocess.run(
        [sys.executable, "-B", RUN, path, JOB, "--out", root / "broken", "--kx", KX],
        cwd=ROOT,
        capture_output=True,
        timeout=10,
    )
    assert result.returncode == 2 and not (root / "broken").exists(), result

    bad = fixture_cells.machine("cart", "left", 2)
    bad["drives"][-1].update(passive=False, effort=500)
    path = root / "driven.json"
    path.write_text(json.dumps(bad))
    result = subprocess.run(
        [sys.executable, "-B", RUN, path, JOB, "--out", root / "bad", "--kx", KX],
        cwd=ROOT,
        capture_output=True,
        timeout=10,
    )
    assert (
        result.returncode == 2
        and b"invalid_fixture_interface" in result.stdout + result.stderr
    ), result
    print(
        "fixture: anonymous arm, image intervention, blocked guide, missing depth and tampering passed"
    )


if __name__ == "__main__":
    with TemporaryDirectory() as directory:
        main(Path(directory))
