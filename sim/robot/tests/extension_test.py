"""Exercise each additional task through the public CLI and both replay layers."""

import json
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

from use_test import invoke, OTHER, VISUAL, ROOT, MATCH
from use_verify_test import alter, check

PRESETS = {
    "arm": ("把末端移到目标", "learn_reach"),
    "gantry": ("把工件放到目标", "learn_lift"),
    "printer": ("取出工件并关门", "vacuum_unload"),
    "dual_arm": ("取出工件并关门", "inspected_upright"),
    "printer_cell": ("取出工件并关门", "gated_upright"),
    "gripper": ("摆正工件", "square"),
    "righting": ("摆正工件", "upright"),
    "rover": ("停到墙前", "park"),
    "drone": ("起飞并悬停", "hover"),
    "conveyor": ("把包裹送到目标", "transport"),
    "quadruped": ("站起来", "rise"),
    "walker": ("走到目标并停下", "trot"),
}


def events(folder):
    return [
        json.loads(line)["event"] for line in (folder / "round-01/policy.stderr").read_bytes().splitlines()
    ]


def record(out, model, instruction, *options, success=True):
    (row,) = invoke(out, model, instruction, *options, code=0 if success else 3)
    check(out, success=success)
    return row


def preset(name):
    return json.loads((ROOT / f"sim/robot/scenes/{name}.json").read_bytes())


def catalog():
    output = subprocess.check_output([sys.executable, ROOT / "tools/robot_use.py", "--list"])
    tasks = json.loads(output)["tasks"]
    assert len(tasks) == len(set(r["model"] for r in tasks)) == 34
    sys.path.insert(0, str(ROOT / "sim/robot/examples"))
    import use_policy

    for row in tasks:
        a, b = map(use_policy.intent, (row["zh"], row["en"]))
        assert a == b and row["model"] in set(OTHER) | set(VISUAL) | set(PRESETS)
        if "optional_metres" in row:
            option = row["optional_metres"]
            assert (
                use_policy.intent(option["en"])
                == use_policy.intent(option["zh"])
                == (a[0], option["default"])
            )
    print("ok CLI catalog, Chinese and English instructions, optional units")


def nominal(base):
    assert set(PRESETS).isdisjoint(set(OTHER) | set(VISUAL))
    assert set(PRESETS) | set(OTHER) | set(VISUAL) == {
        p.stem for p in (ROOT / "sim/robot/scenes").glob("*.json")
    }
    for name, (instruction, method) in PRESETS.items():
        d = base / name
        row = record(d, name, instruction)
        assert row["method"] == method and row["held"] >= preset(name)["goal"]["hold"]
        assert json.loads((d / "round-01/job.json").read_bytes()) == dict(instruction=instruction)
        for frame in (d / "round-01/input.jsonl").read_bytes().splitlines():
            s = json.loads(frame)
            assert not s.keys() & {"goal", "bodies", "checkpoints"} and s["scene"] == "episode"
    print("ok 12 additional presets complete the 34 supported physical tasks")


def learning(base):
    path = base / "new.json"
    reach = "reach the target"
    cold = base / "arm"
    assert events(cold).count("probe") == 4
    scene = preset("arm")
    scene["goal"]["point"] = [-1.78, 1.42, 0]
    path.write_text(json.dumps(scene))
    control = record(base / "fresh", path, reach)
    warm = base / "warm"
    learned = record(warm, path, reach, "--learn-from", cold)
    assert events(warm) == ["select", "recall", "check", "attempt", "experience", "end"]
    assert learned["ticks"] < control["ticks"]
    alter(warm, "round-01/job.json", lambda d: d["experience"][0].__setitem__(1, 0.4), "stderr_mismatch")
    # A new machine may expose the same names, ranges and drive types.
    for m in scene["drives"][:2]:
        m["axis"] = [0, 0, -1]
    path.write_text(json.dumps(scene))
    record(base / "reverse", path, reach, "--learn-from", cold)
    assert events(base / "reverse")[:5] == ["select", "recall", "check", "discard", "probe"]
    record(base / "reuse", cold / "round-01/model.json", reach, "--learn-from", warm)
    scene["goal"]["point"] = [4, 2, 0]
    path.write_text(json.dumps(scene))
    missed = base / "missed"
    assert record(missed, path, reach, success=False)["stop"] == "out_of_reach"
    invoke(base / "failed-memory", path, reach, "--learn-from", missed, code=2)
    log = cold / "round-01/audit.jsonl"
    log.write_bytes(log.read_bytes() + b" ")
    invoke(base / "corrupt", path, reach, "--learn-from", cold, code=2)
    assert not (base / "corrupt").exists()
    print("ok learned control, new target, polarity reversal, stale, failed and corrupt experience")


def boundary(base):
    for name in ("arm", "gantry"):
        command = PRESETS[name][0]
        original = base / name / "round-01"
        record(base / (name + "-copy"), original / "model.json", command)
        assert (original / "actions.jsonl").read_bytes() == (
            base / (name + "-copy") / "round-01/actions.jsonl"
        ).read_bytes()
        model = json.loads((original / "model.json").read_bytes())
        model["ranges"][0]["anchor"][0] += 0.1
        path = base / "invalid.json"
        path.write_text(json.dumps(model))
        invoke(base / (name + "-conflict"), path, command, code=2)
        row = record(base / (name + "-blind"), name, command, "--dropout", "1", success=False)
        assert row["stop"] == "missing_ranges"
    scene = preset("gripper")
    for key in ("goal", "checkpoints"):
        scene.pop(key, None)
    path.write_text(json.dumps(scene))
    invoke(base / "no-goal", path, "orient the part", code=2)
    invoke(base / "no-camera", "rover", MATCH, code=2)
    row = record(base / "different", "drone", "hover 1 m", success=False)
    assert row["error"] == "goal_not_held" and row["stop"] is None
    record(base / "ranged", "drone", "起飞并悬停 1.55 米")
    record(base / "walk", "walker", "walk 1.5 m")
    print(
        "ok calibrated model reuse, anchor conflicts, missing sensing, incompatible tasks and goal mismatch"
    )


if __name__ == "__main__":
    with TemporaryDirectory() as tmp:
        base = Path(tmp)
        catalog()
        nominal(base)
        boundary(base)
        learning(base)
