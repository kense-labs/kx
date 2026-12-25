"""Exercise cross-episode memory handling with a standalone drone policy."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
CLI = Path(__file__).resolve().parents[3] / "tools" / "robot_practice.py"
POLICY = r'''
import argparse, json, time
from pathlib import Path
parser = argparse.ArgumentParser()
parser.add_argument("--load", type=Path)
parser.add_argument("--save", type=Path, required=True)
parser.add_argument("--mode")
args = parser.parse_args()
assert not args.save.exists()
state = json.loads(input())
assert state["tick"] == 0 and "goal" not in state and "bodies" not in state
assert state["scene"] == ("drone" if args.mode == "labels" else "episode")
count = json.loads(args.load.read_bytes())["count"] if args.load else 0
if args.mode == "input":
    args.load.write_text('{"count":9}')
if args.mode == "symlink":
    args.save.symlink_to(args.load)
elif args.mode != "missing":
    data = {"malformed":"{","empty":"{}","list":"[1]","infinite":'{"n":1e999}',
            "repeat":'{"n":1,"n":2}'}.get(args.mode, json.dumps({"count":count+1}))
    if args.mode == "oversize":
        data += " " * (1024*1024)
    with args.save.open("x") as dest:
        dest.write(data)
if args.mode == "over":
    print('{"op":"step","ticks":60}', flush=True)
    input()
if args.mode == "timeout":
    time.sleep(10)
if count and args.mode == "fail":
    print('{"op":"reset"}', flush=True)
    input()
if count and args.mode == "fly":
    for ticks, thrust in [(120,2.8275), (120,2.0775), (240,2.4525)]:
        print(json.dumps(dict(op="step",ticks=ticks,set=dict.fromkeys(["fl","fr","rl","rr"],thrust))),flush=True)
        state = json.loads(input())
        assert "goal" not in state
print('{"op":"done"}',flush=True)
'''


def run(folder, *flags, mode="fly", code=3, extra=(), model="drone"):
    cmd = [sys.executable, "-B", CLI, model, "--kx", os.path.relpath(KX, work),
           "--out", folder, "--seed", "40", "--noise-mm", "5", "--dropout", ".1",
           *flags, "--", sys.executable, "test policy.py", "--mode", mode, *extra]
    result = subprocess.run(cmd, cwd=work, capture_output=True, timeout=12)
    assert result.returncode == code, (folder, result.stdout[-500:], result.stderr)
    report = json.loads(result.stdout)
    assert report["success"] == (code == 0)
    if code != 2:
        assert result.stdout == (work / folder / "summary.json").read_bytes()
        assert len(report["rounds"]) == report["attempts"]
    return report


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def learning():
    result = run("train", "--rounds", "8", code=0)
    assert result["attempts"] == 2 and result["hide_scene_name"]
    one, two = result["rounds"]
    assert one["accepted"] and not one["success"] and one["error"] == "goal_not_held"
    assert two["accepted"] and two["success"] and two["goal"]["held"] >= 120
    assert one["input_sha256"] is None and two["input_sha256"] == one["memory_sha256"]
    train = work / "train"
    first, second = train / "round-01", train / "round-02"
    assert digest(first / "candidate.json") == digest(second / "input.json")
    assert digest(second / "candidate.json") == result["memory_sha256"] == digest(train / "memory.json")
    assert json.loads((train / "memory.json").read_bytes()) == {"count": 2}
    assert not (train / "round-03").exists()
    for index, folder in enumerate((first, second)):
        info = json.loads((folder / "summary.json").read_bytes())
        assert info["seed"] == 40 and info["noise_mm"] == 5 and info["dropout"] == .1
        assert info["replay_identical"] and (folder / "audit.jsonl").exists()
        assert digest(folder / "observations.jsonl") == digest(folder / "replay.jsonl")
        assert digest(folder / "model.json") == result["model_sha256"]
        assert result["rounds"][index]["actions_sha256"] == digest(folder / "actions.jsonl")
    assert (first / "observations.jsonl").read_bytes() == (second / "observations.jsonl").read_bytes().splitlines(True)[0]
    single = run("single", "--rounds", "1")
    assert single["attempts"] == 1 and single["error"] == "goal_not_held"
    prior = "single/memory.json"
    resumed = run("resumed", "--load", prior, code=0)
    assert resumed["attempts"] == 1 and resumed["memory_sha256"] == result["memory_sha256"]
    assert digest(work / prior) == single["memory_sha256"]
    shown = run("labels", "--show-scene-name", "--rounds", "1", mode="labels")
    assert not shown["hide_scene_name"]
    print("ok fixed noise, scene labels, exact replay, early stop, prior memory and resuming")


def reject():
    for mode, error in [("missing", "missing_memory"), ("malformed", "memory_bad_json"),
                        ("list", "memory_bad_json"), ("empty", "empty_memory"),
                        ("repeat", "memory_bad_json"), ("oversize", "memory_too_large"),
                        ("infinite", "memory_bad_json")]:
        result = run(mode, mode=mode)
        assert result["attempts"] == 1 and result["error"] == error
        assert not result["rounds"][0]["accepted"] and not (work / mode / "memory.json").exists()
    prior = work / "single" / "memory.json"
    old = prior.read_bytes()
    for mode, error in (("symlink", "invalid_memory_file"), ("input", "input_changed")):
        result = run(mode, "--load", "single/memory.json", mode=mode)
        assert result["error"] == error and prior.read_bytes() == old
        assert (work / mode / "memory.json").read_bytes() == old
    failure = run("fail", mode="fail")
    assert failure["attempts"] == 2 and failure["error"] == "forbidden_op"
    assert not failure["rounds"][-1]["accepted"] and (work / "fail/memory.json").read_bytes() == old
    assert run("over", "--max-ticks", "2", mode="over")["error"] == "tick_limit"
    assert run("timeout", "--timeout", ".6", mode="timeout")["error"] == "timeout"
    for folder in ("over", "timeout"):
        assert (work / folder / "round-01/candidate.json").exists()
        assert not (work / folder / "memory.json").exists()
    print("ok invalid memory, copy protection, rejected commands, tick limits and timeout")


def inputs():
    summary = work / "train" / "summary.json"
    before = summary.read_bytes()
    assert run("train", code=2)["error"] == "output_unavailable"
    assert summary.read_bytes() == before
    assert run("bad-start", "--load", "empty/round-01/candidate.json", code=2)["error"] == "empty_memory"
    for opt in ("--load=already", "--save"):
        assert run("injected", code=2, extra=[opt])["error"] == "usage"
    for n in ("0", "65"):
        assert run("bad-rounds", "--rounds", n, code=2)["error"] == "usage"
    assert run("unknown", model="missing.json", code=2)["error"] == "invalid_model"
    print("ok bounded rounds, fresh directories, reserved flags and invalid initial inputs")


if __name__ == "__main__":
    Path("build").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir="build", prefix="practice-test.") as temp:
        work = Path(temp).resolve()
        (work / "test policy.py").write_text(POLICY)
        learning()
        reject()
        inputs()
