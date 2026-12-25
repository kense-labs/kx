"""One uninterrupted sequence of guarded lifts, refusal, and physical restoration."""

from pathlib import Path
import json
import subprocess
import sys
from tempfile import TemporaryDirectory

from use_verify_test import KX, ROOT, alter, check, record

sys.path.insert(0, str(ROOT / "tools"))
import robot_teach_arrange as teach
import robot_use_verify
import guard_audit

REQUEST = "先试提再按示范摆放工件"
RESTORE = "test each grip and arrange the parts as demonstrated, restore on refusal"


def row(session):
    (result,) = json.loads((session / "summary.json").read_bytes())["rounds"]
    return result


def model(path, last):
    command = [
        sys.executable,
        "-B",
        ROOT / "tools/robot_teach_arrange.py",
        "world",
        "--by",
        "x",
        "--ranks",
        "1",
        "0",
        "3",
        "2",
        "--seed",
        "35",
        "--paint",
        "--mass-kg",
        "2.15",
        ".42",
        "1.9",
        str(last),
        "--friction",
        "1.15",
        "1.15",
        "1.15",
        "1.15",
        "--out",
        path,
    ]
    trial = subprocess.run(command, capture_output=True)
    assert trial.returncode == (0 if last > 0 else 2), trial.stderr
    assert path.is_file() == (last > 0)


def test(root):
    lesson = root / "lesson"
    teach.build(
        KX, lesson, [teach.machine(i, "x", "x", [1, 0, 3, 2]) for i in range(3)], 0
    )
    model(root / "invalid.json", -1)
    normal, heavy = root / "normal.json", root / "heavy.json"
    model(normal, 0.59)
    model(heavy, 13)
    scene = json.loads(normal.read_bytes())
    next(d for d in scene["drives"] if d["id"] == "jaw2")["effort"] = 12
    try:
        guard_audit.validate(scene)
    except ValueError:
        pass
    else:
        raise AssertionError("actuator below the required rating accepted")
    flags = ("--seed", "35", "--demonstration", lesson)
    ok = root / "complete"
    record(ok, normal, REQUEST, *flags)
    proof = robot_use_verify.verify(ok, KX, demonstration=lesson)
    assert proof["success"] and proof["demonstration_identical"]
    done = row(ok)
    assert done["guard"]["success"] and done["lesson"]["confirmed"] == 6
    assert any(p["event"] == "probe" and not p["follows"] for p in done["probes"])
    assert done["guard"]["loads"]["part1"]["max_mean_12_n"] < 12
    stop, restored = root / "stop", root / "restored"
    record(stop, heavy, REQUEST, *flags, success=False)
    check(stop, success=False)
    before = row(stop)
    assert before["guard"]["clean_stop"] and before["stop"] == "lift_refused"
    assert before["lesson"]["confirmed"] == 4 and "recovery" not in before
    record(restored, heavy, RESTORE, *flags, success=False)
    proof = robot_use_verify.verify(restored, KX, demonstration=lesson)
    assert proof["ok"] and not proof["success"] and proof["demonstration_identical"]
    result = row(restored)
    assert result["ticks"] > 24000 and result["stop"] == "lift_refused"
    assert result["recovery"] == dict(planned=4, confirmed=4, restored=True)
    audit = result["guard"]
    assert (
        audit["clean_stop"]
        and audit["initial"] == audit["occupancy"] != audit["targets"]
    )
    assert (
        len(audit["transfers"]) == 8 and audit["attempts"][4]["outcome"] == "returned"
    )
    assert audit["independent_ticks"] >= 60
    for name in ("actions.jsonl", "input.jsonl", "audit.jsonl"):
        old = (stop / "round-01" / name).read_bytes()
        assert (restored / "round-01" / name).read_bytes().startswith(old)
    alter(
        restored,
        "summary.json",
        lambda s: s["rounds"][0]["recovery"].update(restored=False),
        "session_summary_mismatch",
    )
    alter(
        stop,
        "summary.json",
        lambda s: s["rounds"][0]["guard"].update(clean_stop=False),
        "session_summary_mismatch",
    )
    alter(
        stop, "round-01/job.json", lambda j: j.update(load=13), "invalid_job", 2
    )


if __name__ == "__main__":
    with TemporaryDirectory() as tmp:
        test(Path(tmp))
    print(
        "ok guarded pressure, matched stop, eight transfers and four physical undo moves"
    )
