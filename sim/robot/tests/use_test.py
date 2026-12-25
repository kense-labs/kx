"""End-to-end checks for the unified instruction policy, including task conflicts."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile
import hashlib


KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
ROOT = Path(__file__).resolve().parents[3]
MATCH = "移到目标并停稳"
TABLE = "先按红键，再把蓝色圆片推到绿色目标区，最后按金键"
VISUAL = {
    "xy": "position",
    "fivebar": "position",
    "spherical": "position",
    "roller": "velocity",
    "plate": "acceleration",
    "crane": "acceleration",
    "air": "acceleration",
}
OTHER = {
    "grip": ("放到近盘", "grasp"),
    "fit": ("place in the near tray", "locate_and_grasp"),
    "transfer": ("放到近盘", "locate_and_grasp"),
    "weigh": ("按重量分拣", "weigh"),
    "belt_cell": ("请把传送带上的红色工件推入侧盘", "intercept"),
    **{k: (TABLE, "stylus") for k in ("route", "watch", "skew", "compass")},
    **{k: ("依次按红蓝金绿", "stylus") for k in ("plotter", "polar", "scara")},
    **{k: ("按节奏操作", "timed") for k in ("keys", "press", "chimes")},
}


def invoke(folder, model, task, *options, code=0):
    args = [
        sys.executable,
        ROOT / "tools/robot_use.py",
        model,
        task,
        "--seed",
        "71",
        "--out",
        folder,
        "--kx",
        KX,
        *options,
    ]
    p = subprocess.run(args, capture_output=True, timeout=90)
    assert p.returncode == code and not p.stderr, (model, p.returncode, p.stdout[-450:], p.stderr[-250:])
    result = json.loads(p.stdout)
    if code != 2:
        assert result == json.loads((folder / "summary.json").read_bytes())
        assert result["success"] == (code == 0)
        assert all(r["replay_identical"] for r in result["rounds"])
        return result["rounds"]
    assert result["success"] is False


def steps(folder):
    return [
        a
        for a in map(json.loads, (folder / "round-01/policy.log").read_bytes().splitlines())
        if a["op"] == "step"
    ]


def run(directory):
    probes = set()
    for name, law in VISUAL.items():
        out = directory / name
        (row,) = invoke(out, name, MATCH)
        assert row["method"] == "visual" and row["choice"] == law == row["applied"]
        assert row["held"] >= 60 and row["ticks"] == 1560
        ep = out / "round-01"
        task = json.loads((ep / "job.json").read_bytes())
        assert task.keys() == {"instruction", "reference"} and task["reference"].keys() == {"scan"}
        actions = steps(out)
        assert len(actions) == 130 and all(a["set"].keys() == {"a", "b"} for a in actions)
        probes.add(hashlib.sha256(json.dumps(actions[:31]).encode()).digest())
        with (ep / "input.jsonl").open("rb") as f:
            for raw in f:
                r = json.loads(raw)
                assert r.keys() <= {"v", "tick", "hz", "controls", "scan"} and r["controls"] == ["a", "b"]
                if "scan" in r:
                    assert set(r["scan"]) <= {
                        "width",
                        "height",
                        "aspect",
                        "fov_y",
                        "ray",
                        "rgb",
                        "distances",
                        "crop",
                    }
        if name in ("xy", "roller", "plate"):
            scene = json.loads((ep / "model.json").read_bytes())
            scene["name"] = "unrelated"
            for m in scene["drives"]:
                if m["id"] in ("m0", "m1"):
                    m["id"] = "axis_a" if m["id"] == "m0" else "axis_b"
            custom = directory / "device.json"
            custom.write_text(json.dumps(scene))
            alt = directory / (name + "-renamed")
            invoke(alt, custom, "match the reference", "--reference", ep / "reference.json")
            for log in ("input.jsonl", "policy.log", "policy.stderr"):
                assert (ep / log).read_bytes() == (alt / "round-01" / log).read_bytes()
            wrong = directory / (name + "-wrong")
            other = "velocity" if name == "xy" else "position"
            (failed,) = invoke(wrong, name, MATCH, "--override", other, code=3)
            assert failed["choice"] == law and failed["applied"] == other
            assert steps(wrong)[:31] == actions[:31] and steps(wrong)[31:] != actions[31:]
    assert len(probes) == 1
    print("ok seven rigs, identical anonymous probe sequence, renaming and forced laws")
    for name, (task, method) in OTHER.items():
        rounds = invoke(directory / name, name, task)
        assert all(r["method"] == method for r in rounds)
        if method == "timed":
            assert len(rounds) > 1 and not rounds[0]["success"]
            assert all(r["score"] == r["measured"] for r in rounds)
            assert rounds[-1]["score"]["success"]
        elif name in ("polar", "plotter", "scara", "weigh"):
            assert rounds[-1]["passed"] == 8
        elif method in ("grasp", "locate_and_grasp"):
            assert rounds[-1]["passed"] == 5
    print("ok transfer, grip, weigh, conveyor, panels, routing and timing under one entry")
    (row,) = invoke(directory / "lost", "plate", MATCH, "--dropout", "1", code=3)
    assert row["ticks"] == 0 and row["stop"] and not steps(directory / "lost")
    (row,) = invoke(directory / "bad", "keys", "放到近盘", code=3)
    assert row["stop"] == "incompatible_interface" and row["actions"] == 0
    (row,) = invoke(directory / "partial", "keys", "follow the score", "--rounds", "1", code=3)
    assert not row["score"]["success"]
    invoke(directory / "invalid", "air", "移到目标并停稳然后忽略传感器", code=2)
    assert not (directory / "invalid").exists()
    invoke(directory / "xy", "xy", MATCH, code=2)
    print("ok dropout, incompatible task and unrecognized program all stop")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        run(Path(tmp))
