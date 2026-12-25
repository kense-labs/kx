"""Exercise the motion fit, including discarded and incomplete depth histories."""

import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import depth_memory
import path_control
import rewire

PATH = "follow the depth path"
SINGLE = "align by depth"


def read(p):
    return json.loads(p.read_bytes())


def save(p, data):
    p.write_text(json.dumps(data, separators=(",", ":"), allow_nan=False) + "\n")


def events(path):
    return list(map(json.loads, (path / "round-01/policy.stderr").read_bytes().splitlines()))


def check_fit(session, row, mapping=None, origin=0):
    """Rebuild the initial prediction from just the permitted exposures."""
    log = events(session)
    folder = session / "round-01"
    job = read(folder / "job.json")
    assert job["fit_motion"] is True
    assert [e["mapping"] for e in log if e["event"] == "remap"] == ([mapping] if mapping else [])
    end = origin + (360 if mapping else 720)
    expected = dict(tick=end, live=4 if mapping else 8, historical=4 if mapping else 0)
    assert row["motion_fit"] == expected, row
    assert [e for e in log if e["event"] == "fit_motion"] == [dict(event="fit_motion", **expected)]
    frames = {}
    with (folder / "input.jsonl").open("rb") as stream:
        for state in map(json.loads, stream):
            if state["tick"] > end:
                break
            if "scan" in state and state["tick"] >= origin:
                scan = state["scan"]
                frames.setdefault(state["tick"], {})[scan["ray"]] = scan
    assert sorted(frames) == list(range(origin, end + 1, 90))
    assert all(set(frame) == {"v0", "v1", "v2"} for frame in frames.values())
    moves = [e for e in log if e["event"] in ("identify", "survey") and e["tick"] >= origin]
    assert [e["tick"] for e in moves] == sorted(frames)
    assert moves[0]["motors"] == [0.0] * 4
    fit = path_control.Calibration(4)
    fit.origin = frames[origin]
    for i in range(4):
        for sign in (1, -1):
            motors = [0.0] * 4
            motors[i] = 0.19 * sign
            if mapping and sign < 0:
                # An inverted port needs the positive exposure from the old machine.
                port = mapping[i]
                pair = job["experience"]["axes"][abs(port) - 1]
                scans = depth_memory.unpack(pair[1 if port > 0 else 0])
            else:
                move = moves[1 + (i if mapping else 2 * i + int(sign < 0))]
                assert move["event"] == ("identify" if mapping else "survey")
                assert move["motors"] == motors
                scans = frames[move["tick"]]
            fit.remember("probe", motors, scans)
    goals = job["reference"].get("frames", [job["reference"]])
    starts = [e["motors"] for e in log if e["event"] == "start"]
    assert starts == [fit.predict(goal) for goal in goals], (session, starts)
    assert [e["choice"] for e in log if e["event"] == "waypoint"] == ["predict"] * len(goals)
    print("ok", session.name, expected, "matched first commands for", len(goals), "poses", flush=True)


def check(folder, kx):
    def cli(program, *args, code=0):
        result = subprocess.run(
            [sys.executable, "-B", ROOT / "tools" / program, *args, "--kx", kx],
            cwd=folder,
            env=dict(os.environ, TMPDIR=str(folder), PYTHONDONTWRITEBYTECODE="1"),
            capture_output=True,
            timeout=120,
        )
        assert result.returncode == code, (
            program,
            args,
            result.returncode,
            result.stdout[-800:],
            result.stderr[-500:],
        )
        return json.loads(result.stdout)

    def run(name, model, ref, task=SINGLE, parent="old", code=0):
        source = ["--learn-from", parent] if parent else []
        flags = ["--fit-motion"] if name != "old" else []
        result = cli(
            "robot_use.py",
            model,
            task,
            "--reference",
            ref,
            "--out",
            name,
            "--seed",
            "0",
            "--noise-mm",
            "2",
            "--dropout",
            "0.05",
            *flags,
            *source,
            code=code,
        )
        assert result["success"] == (code == 0)
        assert result == read(folder / name / "summary.json")
        assert ("parent_sha256" in result) == bool(parent)
        assert "parent_sha256" not in read(folder / name / "round-01/job.json")
        row = result["rounds"][0]
        assert row["replay_identical"]
        if code == 0:
            assert row["held"] >= 60 and not row["stop"]
            if task == PATH:
                assert len(row["arrivals"]) == 3
                assert all(r["physical"] and r["matched"] and r["held"] == 60 for r in row["arrivals"])
        if flags:
            proof = cli("robot_use_verify.py", name, *source)
            assert proof["success"] == result["success"]
            assert all(
                proof[k] for k in ("ok", "decisions_identical", "replay_identical", "audit_identical")
            )
            assert bool(proof.get("experience_identical")) == bool(parent)
            assert bool(proof.get("parent_identical")) == bool(parent)
        return row

    for variant, out in ((0, "previous"), (2, "novel")):
        cli(
            "robot_station.py",
            "stamp",
            "--path",
            "3",
            "--seed",
            "0",
            "--variant",
            str(variant),
            "--out",
            out,
        )
    new = read(folder / "novel/reference.json")["frames"]
    old = read(folder / "previous/reference.json")["frames"]
    assert all(path_control.distance(a, b) > 0.004 for a in new for b in old)
    scene, mapping = rewire.change(read(folder / "novel/model.json"), 0)
    assert mapping == [3, 1, 2, -4]
    save(folder / "wired.json", scene)
    del scene["checkpoints"]
    save(folder / "one.json", scene)
    save(folder / "goal.json", new[-1])
    for model, task, args in [
        ("one.json", SINGLE, ["--reference", "goal.json", "--view", "v0"]),
        ("one.json", SINGLE, ["--reference", "goal.json", "--view", "all"]),
        ("wired.json", PATH, ["--reference", "novel/reference.json", "--no-reuse"]),
        ("one.json", "reach the target", []),
    ]:
        bad = cli("robot_use.py", model, task, "--fit-motion", "--out", "bad", *args, code=2)
        assert bad["detail"] == "unexpected_motion_fit" and not (folder / "bad").exists()

    run("old", "previous/model.json", "previous/reference.json", PATH, parent=None)
    fresh = run("fresh", "wired.json", "novel/reference.json", PATH, parent=None)
    assert "experience" not in fresh
    check_fit(folder / "fresh", fresh)
    warm = run("warm", "wired.json", "novel/reference.json", PATH)
    assert warm["experience"]["mapping"] == mapping
    check_fit(folder / "warm", warm, mapping)
    assert warm["route"] == fresh["route"] == ["predict"] * 3
    for parent, reason in (("warm", "self_experience"), ("fresh", "parent_record_mismatch")):
        bad = cli("robot_use_verify.py", "warm", "--learn-from", parent, code=3)
        assert bad["error"] == reason, bad
    # The one-sided identification in warm cannot supply a new two-sided survey.
    bad = cli(
        "robot_use.py",
        "one.json",
        SINGLE,
        "--reference",
        "goal.json",
        "--fit-motion",
        "--learn-from",
        "warm",
        "--out",
        "sparse",
        code=2,
    )
    assert not bad["success"] and bad["detail"] == "missing_motion_samples", bad
    assert not (folder / "sparse").exists()
    print("ok incompatible flags, self, wrong parent and sparse source rejected", flush=True)

    # Shift one fixed camera and recapture the actual target from that camera.
    shifted = read(folder / "novel/original-model.json")
    shifted["rays"][0]["start"][0] += 0.1
    save(folder / "shifted.json", shifted)
    cli(
        "robot_teach_pose.py",
        "shifted.json",
        "--script",
        "novel/show.jsonl",
        "--tool",
        "tool",
        "--out",
        "recaptured",
    )
    home = run("camera", "recaptured/model.json", "recaptured/reference.json")
    assert home["experience"]["discard"] == "different_home_view"
    check_fit(folder / "camera", home)

    # A mismatched second response must invalidate the partially matched first
    # port. Re-centre the machine, then take all eight exposures again.
    drive = next(d for d in scene["drives"] if d["id"] == "m1")
    drive["high"] *= 1.34
    drive["low"] = -drive["high"]
    save(folder / "range.json", scene)
    fallback = run("fallback", "range.json", "goal.json")
    assert fallback["experience"]["discard"] == "ambiguous_response"
    log = events(folder / "fallback")
    assert [e["tick"] for e in log if e["event"] == "identify"] == [90, 180]
    assert [e["tick"] for e in log if e["event"] == "discard"] == [180]
    check_fit(folder / "fallback", fallback, origin=390)

    # The same port is now physically unresponsive. Full sampling plus a
    # longer second check must fail before sending any predicted pose.
    frozen = read(folder / "one.json")
    next(d for d in frozen["drives"] if d["id"] == "m1")["command_hold"] = dict(tick=0, ticks=6000)
    save(folder / "frozen.json", frozen)
    failed = run("stop", "frozen.json", "goal.json", code=3)
    assert failed["stop"] == "no_visible_response" and "motion_fit" not in failed
    assert "discard" in failed["experience"] and "mapping" not in failed["experience"]
    assert failed["responses"][-1]["port"] == "b" and failed["responses"][-1]["changed"] < 4
    log = events(folder / "stop")
    assert not any(e["event"] in ("fit_motion", "waypoint", "start", "remap") for e in log)
    assert [e["motors"][1] for e in log if e["event"] == "survey"][-4:] == [0.19, -0.19] * 2
    print("ok missing response stopped after a longer two-sided check")


if __name__ == "__main__":
    binary = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build/kx").resolve(strict=True)
    with TemporaryDirectory() as tmp:
        check(Path(tmp), binary)
