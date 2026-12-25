"""Check privacy, learning, multi-view pose control, demonstrations and physical replay."""

import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

from use_test import invoke, ROOT, KX
from use_verify_test import alter, check

sys.path.insert(0, str(ROOT / "tools"))
import robot_pose
import robot_station
import pose_control

TEXT = "按照片对齐位姿"


def read(file):
    return json.loads(file.read_bytes())


def create(folder, kind="inspection", seed=0):
    cmd = [
        sys.executable,
        ROOT / "tools/robot_station.py",
        kind,
        "--seed",
        str(seed),
        "--demo",
        "--out",
        folder,
    ]
    p = subprocess.run(cmd, capture_output=True, timeout=15)
    assert p.returncode == 0 and read(folder / "model.json") == robot_station.station(kind, seed)
    again = subprocess.run(cmd, capture_output=True, timeout=15)
    assert again.returncode == 2 and not json.loads(again.stdout)["ok"]
    return folder / "model.json", folder / "show.jsonl"


def confirm(root):
    model, tape = create(root / "station")
    run = root / "session"
    (row,) = invoke(run, model, TEXT)
    assert (
        row["method"] == "spatial"
        and row["held"] >= 60
        and len(row["views"]) > 1
        and row["corrections"] >= 1
    )
    assert row["distance"] < 0.032 and row["angle_error"] < 0.08
    ep = run / "round-01"
    ref = read(ep / "reference.json")
    assert ref.keys() == set(robot_pose.VIEWS)
    assert read(ep / "job.json") == dict(instruction=TEXT, reference=ref)
    assert read(ep / "pose-source.json") == dict(mode="goal")
    scans = 0
    fields = {"v", "tick", "hz", "controls"}
    for frame in map(json.loads, (ep / "input.jsonl").read_bytes().splitlines()):
        assert frame.keys() - {"scan"} == fields and frame["controls"] == list("abcdef")
        if "scan" in frame:
            assert set(frame["scan"]) == {"ray", "width", "height", "rgb", "distances", "aspect", "fov_y"}
            scans += 1
    assert scans == row["scans"]
    history = list(map(json.loads, (ep / "policy.stderr").read_bytes().splitlines()))
    first = [r for r in history if r["event"] == "look" and r["tick"] == 0]
    assert len(first) > 1
    assert set(first[1]["wanted"]) == set(first[0]["wanted"]) - set(first[0]["matched"])
    assert sum(e["event"] == "probe" for e in history) >= 6
    check(run)
    alter(run, "summary.json", lambda s: s["rounds"][0].update(angle_error=1), "session_summary_mismatch")
    alter(
        run,
        "round-01/pose-source.json",
        lambda s: s.update(mode="demonstration", steps=[dict(op="step", ticks=1)]),
        "pose_reference_mismatch",
    )
    alter(run, "round-01/job.json", lambda j: j.update(view="v7"), "invalid_view", 2)
    alter(
        run,
        "round-01/ports.json",
        lambda s: s["pairs"].__setitem__(0, s["pairs"][1]),
        "invalid_pose_ports",
        2,
    )
    print(
        "ok KX pose with anonymous visual controls, complementary coverage, independent replay and tampering"
    )
    supplied = root / "supplied"
    invoke(supplied, model, "match position and orientation", "--reference", ep / "reference.json")
    assert (ep / "actions.jsonl").read_bytes() == (supplied / "round-01/actions.jsonl").read_bytes()
    check(supplied)
    # A conforming reference can cross the 1 MiB boundary when it is
    # nested in a job. Exercise the limit on the actual serialized data.
    large = read(ep / "reference.json")
    import pose_vision

    colors = pose_vision.identify(large)
    target = (1 << 20) - 18
    length = len(json.dumps(large, separators=(",", ":")))
    for view in large.values():
        for i, rgb in enumerate(view["rgb"]):
            if rgb not in colors:
                old = view["distances"][i]
                background = 0xFFFFFF
                value = 1.9876543210987653e-5
                extra = len(str(value)) + len(str(background)) - len(json.dumps(old)) - len(json.dumps(rgb))
                if extra > 0 and length + extra <= target:
                    view["rgb"][i] = background
                    view["distances"][i] = value
                    length += extra
    large_file = root / "large.json"
    large_file.write_text(json.dumps(large, separators=(",", ":")))
    assert target - 40 <= length == large_file.stat().st_size <= target
    run_large = root / "large"
    invoke(run_large, model, TEXT, "--reference", large_file)
    assert (run_large / "round-01/job.json").stat().st_size > 1 << 20
    check(run_large)
    shown = root / "shown"
    invoke(shown, model, "match the pose", "--demonstration", tape)
    assert read(shown / "round-01/job.json").keys() == {"reference", "instruction"}
    assert read(shown / "round-01/pose-source.json")["steps"] == [read(tape)]
    check(shown)
    alter(shown, "round-01/pose-source.json", b'{"mode":"external"}\n', "session_summary_mismatch")
    alter(
        shown,
        "round-01/pose-source.json",
        lambda s: s["steps"][0].update(ticks=1),
        "pose_reference_mismatch",
    )
    # Show the initial pose. The controller can match the pictures without
    # meeting the machine's physical target. The two criteria are independent.
    tape.write_text('{"op":"step","ticks":1}\n')
    different = root / "different"
    (goal,) = invoke(different, model, TEXT, "--demonstration", tape, code=3)
    assert goal["error"] == "goal_not_held" and goal["stop"] is None
    check(different, success=False)
    # A live camera skipped by the policy must not conceal a conflicting
    # target in a caller-provided bundle of reference exposures.
    hybrid = read(ep / "reference.json")
    initial = read(different / "round-01/reference.json")
    hybrid["v2"] = initial["v2"]
    conflict = root / "conflict.json"
    conflict.write_text(json.dumps(hybrid))
    mixed = root / "mixed"
    (failed,) = invoke(mixed, model, TEXT, "--reference", conflict, code=3)
    assert failed["error"] == "reference_mismatch" or failed["stop"]
    check(mixed, success=False)
    print("ok photograph, re-captured demonstration, independent physical target and invalid provenance")
    fail = root / "drop"
    (bad,) = invoke(fail, model, TEXT, "--dropout", "1", code=3)
    assert bad["ticks"] == 0 and bad["scans"] == 3 and bad["stop"] == "no_landmarks"
    check(fail, success=False)
    tape.write_text('{"op":"scan","ray":"v0","width":128,"height":96}\n')
    invoke(root / "bad-step", model, TEXT, "--demonstration", tape, code=2)
    invoke(root / "wrong-view", "arm", "reach the target", "--view", "v1", code=2)
    invoke(root / "wrong-device", "arm", TEXT, code=2)
    invoke(root / "bad-ref", model, TEXT, "--reference", model, code=2)
    invoke(
        root / "two-refs",
        model,
        TEXT,
        "--reference",
        ep / "reference.json",
        "--demonstration",
        tape,
        code=2,
    )
    other = read(model)
    other["rays"].pop()
    model.write_text(json.dumps(other))
    invoke(root / "missing", model, TEXT, code=2)
    print("ok total dropout, bad inputs and missing views")


def transfer(root):
    catalog = json.loads(subprocess.check_output([sys.executable, ROOT / "tools/robot_use.py", "--list"]))
    assert {item["kind"] for item in catalog["generated"]} == set(robot_station.STATIONS)
    assert len(catalog["tasks"]) == 34
    seed = 122202
    model, tape = create(root / "arm", "unseen", seed)

    def run(name, *flags):
        out = root / name
        result = subprocess.run(
            [
                sys.executable,
                ROOT / "tools/robot_use.py",
                model,
                "match the pose",
                "--kx",
                str(KX),
                "--out",
                out,
                "--seed",
                str(seed),
                *flags,
            ],
            capture_output=True,
            timeout=60,
        )
        assert result.returncode in (0, 3) and not result.stderr
        (row,) = json.loads(result.stdout)["rounds"]
        assert result.returncode == (0 if row["success"] else 3)
        check(out, success=row["success"])
        return row

    dynamic = run("active")
    fixed = run("front", "--view", "v0")
    every = run("all", "--view", "all")
    assert fixed["views"] == ["v0"] and fixed["stop"] == "incomplete_pose" and not fixed["success"]
    assert dynamic["success"] and every["success"] and dynamic["scans"] < every["scans"]
    assert dynamic["ticks"] > every["ticks"]
    assert (
        len({(root / tag / "round-01/reference.json").read_bytes() for tag in ("active", "front", "all")})
        == 1
    )
    log = list(map(json.loads, (root / "active/round-01/policy.stderr").read_bytes().splitlines()))
    before = next(e for e in log if e["event"] == "start")
    after = next(e for e in log if e["event"] == "baseline")
    assert before["motors"] == after["motors"] and before["tick"] < after["tick"]
    initial = {e["view"] for e in log if e["event"] == "look" and e["tick"] == 0}
    later = {e["view"] for e in log if e["event"] == "look" and e["tick"] == after["tick"]}
    assert not initial.intersection(later) and later
    print("ok held-out elbow arm, fixed and full-view controls, changed-camera baseline recovery")


def geometry():
    # Reference transform must rotate and translate every welded link,
    # including a bead two welds away and a non-identity starting pose.
    h = 2**-0.5
    initial = dict(
        goal=dict(link="base", point=[2, 4, 8], quat=[0, 0, 1, 0]),
        bodies=[
            dict(id="base", pos=[1, 2, 3], quat=[0, 0, h, h], dynamic=True),
            dict(id="bead", pos=[1, 3, 3], dynamic=True),
            dict(id="tip", pos=[2, 3, 3], dynamic=True),
            dict(id="fixed", pos=[2, 2, 2]),
        ],
        drives=[dict(type="weld", a="tip", b="bead"), dict(type="weld", a="bead", b="base")],
    )
    out = robot_pose.reference_world(initial)
    for b, p in zip(out["bodies"], [[2, 4, 8], [1, 4, 8], [1, 5, 8], [2, 2, 2]]):
        assert all(abs(x - y) < 1e-8 for x, y in zip(b["pos"], p))
    assert initial["bodies"][0]["pos"] == [1, 2, 3]
    # Four interchangeable inputs, one inactive and one already near a bound.
    q = pose_control.change(
        [0.95, 0, 0, 0],
        {"cam": [-0.4, -0.2, 0]},
        [
            ([0.75, 0, 0, 0], {"cam": [-0.6, -0.2, 0]}),
            ([0.95, 0.2, 0, 0], {"cam": [-0.4, 0, 0]}),
            ([0.95, 0, 0.2, 0], {"cam": [-0.2, -0.2, 0]}),
            ([0.95, 0, 0, 0.2], {"cam": [-0.4, -0.2, 0]}),
        ],
    )
    assert q[0] == 1 and abs(q[1] - 0.2) < 0.001 and abs(q[2] - 0.35) < 0.001 and q[3] == 0
    print("ok non-identity welded transforms and redundant servo limits")


if __name__ == "__main__":
    geometry()
    with TemporaryDirectory() as d:
        confirm(Path(d))
        transfer(Path(d))
