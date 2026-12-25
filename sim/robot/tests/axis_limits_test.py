"""Exercise both legal and both adjacent illegal anonymous depth-servo counts."""

import json
import math
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
KX = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build/kx").resolve(strict=True)
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import variable_rigs

TEXT = "align by depth"
VIEWS = ("v0", "v1", "v2")


def cli(root, name, *args, code=0):
    result = subprocess.run(
        [sys.executable, "-B", ROOT / "tools" / f"robot_{name}.py", *args, "--kx", KX],
        env=dict(os.environ, PYTHONDONTWRITEBYTECODE="1"), cwd=root,
        timeout=120, capture_output=True,
    )
    assert result.returncode == code, (name, result.returncode, result.stdout[-900:], result.stderr[-450:])
    return json.loads(result.stdout)


def rig(axes, seed):
    kind = "stamp" if axes <= 3 else "rail"
    scene = variable_rigs.machine(kind, seed)
    demo = variable_rigs.steps(kind, seed)[0]
    drives = scene["drives"]
    if axes <= 3:
        # The stamp has a fixed die. The 2-axis negative also locks the quill.
        for i, d in enumerate(drives):
            if d["b"] == "tool" or (axes == 2 and d["b"] == "quill"):
                demo["set"].pop(d["id"])
                drives[i] = dict(id=d["id"], type="weld", a=d["a"], b=d["b"], constraint_hz=285)
    else:
        # Split the overhead beam from its fixed uprights. Its new slide
        # runs across the original carriage axis, moving the entire arm.
        bed = next(b for b in scene["bodies"] if b["id"] == "bed")
        origin = [0, 2.288, -.575]
        beam = bed["shapes"][6:]
        del bed["shapes"][6:]
        for section in beam:
            section["pos"] = [a-b for a, b in zip(section["pos"], origin)]
        for saddle in bed["shapes"][4:]:
            saddle["half"][2] = .33
        scene["bodies"].append(dict(id="beam", dynamic=True, density=95, pos=origin, shapes=beam,
                                    rgb=bed["rgb"]))
        trolley = next(d for d in drives if d["b"] == "car")
        trolley["a"] = "beam"
        drives.append(dict(id="transverse", type="slide", a="bed", b="beam", anchor=origin,
                           axis=[0, 0, 1], low=-.16, high=.16, rate=.75, effort=920, constraint_hz=285))
        demo["set"]["transverse"] = .065
        if axes == 9:
            scene["bodies"].append(dict(id="gauge", dynamic=True, density=110, pos=[1.04,.8,-.43],
                                        half=[.065,.043,.038], rgb=bed["rgb"]))
            drives.append(dict(id="gauge_y", type="slide", a="bed", b="gauge", anchor=[1.04,.8,-.43],
                               axis=[0, 1, 0], low=-.17, high=.17, rate=.5, effort=35))
            demo["set"]["gauge_y"] = .09
    assert len(demo["set"]) == axes
    return scene, demo


def read(path):
    return json.loads(path.read_bytes())


def check_visibility(root, scene, demo, reference):
    # Diagnostic copy only. Count ray hits on the tool itself rather than
    # counting the support or background as evidence of tool visibility.
    tagged = dict(scene, bodies=[dict(body, rgb=[255, 0, 0]) if body["id"] == "tool" else body
                                 for body in scene["bodies"]])
    diagnostic = root / "visibility.json"
    diagnostic.write_text(json.dumps(tagged))
    views = [dict(op="scan", ray=v, width=128, height=96, rgb=True) for v in VIEWS]
    commands = views + [demo] + views
    raw = subprocess.check_output(
        [KX, "robot", "run", diagnostic, "--sensors-only"],
        input="".join(json.dumps(c)+"\n" for c in commands).encode(), timeout=20,
    )
    frames = list(map(json.loads, raw.splitlines()))
    for i, view in enumerate(VIEWS):
        before = frames[i+1]["scan"]
        after = frames[i+5]["scan"]
        assert min(s["rgb"].count(0xFF0000) for s in (before, after)) >= 100
        assert before["distances"] != after["distances"]
        assert after["distances"] == reference[view]["distances"]
        assert "rgb" not in reference[view]
    # The physical demonstration must move every represented degree of freedom.
    for drive in frames[4]["drives"].values():
        actual = drive.get("position", drive.get("angle"))
        assert abs(actual) > .01 and abs(actual - drive["target"]) < .003


def check_session(ep, count, reference, row):
    names = list("abcdefgh"[:count])
    assert read(ep / "job.json") == dict(instruction=TEXT, reference=reference)
    drives = [d for d in read(ep / "model.json")["drives"] if d["type"] != "weld"]
    limits = {d["id"]: d["high"] for d in drives}
    order = sorted(limits)
    assert read(ep / "ports.json") == dict(pairs=[[key] for key in order])
    images = 0
    with (ep / "input.jsonl").open("rb") as stream:
        for frame in map(json.loads, stream):
            assert frame["controls"] == names
            assert frame.keys() - {"scan"} == {"v", "tick", "hz", "controls"}
            if "scan" in frame:
                scan = frame["scan"]
                assert set(scan) == {"ray", "width", "height", "distances", "fov_y", "aspect"}
                assert scan["ray"] in VIEWS and len(scan["distances"]) == 128 * 96
                images += 1
    assert images == row["scans"] > 0
    policy = list(map(json.loads, (ep / "policy.log").read_bytes().splitlines()))
    actions = list(map(json.loads, (ep / "actions.jsonl").read_bytes().splitlines()))
    assert policy.pop() == {"op": "done"} and len(policy) == len(actions) == row["actions"]
    used = set()
    for command, action in zip(policy, actions):
        if command["op"] == "scan":
            assert command == action and "rgb" not in command
            continue
        assert command["op"] == action["op"] == "step" and command["ticks"] == action["ticks"]
        assert set(command["set"]) == set(names) and set(action["set"]) == set(order)
        for port, joint in zip(names, order):
            value = command["set"][port]
            assert -1 <= value <= 1
            assert math.isclose(action["set"][joint], limits[joint] * value, abs_tol=1e-7)
            if abs(value) > .01:
                used.add(port)
    assert used == set(names)
    with (ep / "audit.jsonl").open("rb") as audit:
        for line in audit:
            last = line
    goal = json.loads(last)["goal"]
    assert goal["link"] == "tool" and goal["success"] and goal["held"] == row["held"] >= 60
    assert goal["distance"] == row["distance"] <= .03
    assert goal["angle_error"] == row["angle_error"] <= .08


def exercise(root, axes, valid_task=None):
    root.mkdir()
    scene, demo = rig(axes, seed=0)
    (root / "raw.json").write_text(json.dumps(scene))
    (root / "show.jsonl").write_text(json.dumps(demo) + "\n")
    teach = ("raw.json", "--script", "show.jsonl", "--tool", "tool", "--out", "task")
    if valid_task:
        # Both interfaces must reject the drive count on valid KX models,
        # including when a reference and quaternion goal already exist.
        expected = "need_3_to_8_symmetric_servos"
        assert cli(root, "teach_pose", *teach, code=2)["error"] == expected
        scene["goal"] = read(valid_task / "model.json")["goal"]
        (root / "invalid-ports.json").write_text(json.dumps(scene))
        result = cli(root, "use", "invalid-ports.json", TEXT, "--reference", valid_task / "reference.json",
                     "--out", "session", code=2)
        assert result["detail"] == expected
        assert not (root / "task").exists() and not (root / "session").exists()
        print(f"ok {axes} axes rejected by both teaching and control")
        return

    source = cli(root, "teach_pose", *teach)
    assert source["ok"] and source["held"] >= 60 and not source["idle_success"]
    assert cli(root, "teach_pose", "--verify", "task")["verified"]
    reference = read(root / "task/reference.json")
    check_visibility(root, scene, demo, reference)
    session = cli(root, "use", "task/model.json", TEXT, "--reference", "task/reference.json",
                  "--seed", "71", "--out", "session")
    row, = session["rounds"]
    assert session["success"] and row["method"] == "geometry" and row["replay_identical"]
    check_session(root / "session/round-01", axes, reference, row)
    review = cli(root, "use_verify", "session")
    assert all(review[k] for k in ("ok", "success", "decisions_identical", "replay_identical",
                                   "audit_identical"))
    print(f"ok {axes} axes, visible tool, anonymous control, verified pose held {row['held']} ticks")
    return root / "task"


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        for n, outside in ((3, 2), (8, 9)):
            task = exercise(Path(temp) / f"axes{n}", n)
            exercise(Path(temp) / f"axes{outside}", outside, task)
