"""Depth-only return motion under a transient hold, a long hold and saturation."""

from concurrent.futures import ThreadPoolExecutor
import json
import math
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]
KX = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build/kx").resolve(strict=True)
TEXT = "follow the depth path"
VIEWS = {"v0", "v1", "v2"}


def cli(root, name, *args, code=0):
    result = subprocess.run(
        [sys.executable, "-B", ROOT / f"tools/robot_{name}.py", *args, "--kx", KX],
        cwd=root, env=dict(os.environ, PYTHONDONTWRITEBYTECODE="1"),
        timeout=120, capture_output=True,
    )
    assert result.returncode == code, (name, result.returncode, result.stdout[:560], result.stderr[-640:])
    return json.loads(result.stdout)


def scenario(root, name, tick):
    model = json.loads((root / "task/model.json").read_bytes())
    drive = next(d for d in model["drives"] if d["id"] == "m0")
    if name == "pinned":
        drive["zero_shift"] = dict(tick=tick, offset=drive["high"] - drive["low"])
    elif name != "normal":
        drive["command_hold"] = dict(tick=tick, ticks=450 if name == "short" else 60_000)
    path = root / f"{name}.json"
    path.write_text(json.dumps(model))
    return path


def check_port(folder, root, baseline, start):
    reference = json.loads((root / "task/reference.json").read_bytes())
    assert json.loads((folder / "job.json").read_bytes()) == dict(instruction=TEXT, reference=reference)
    assert json.loads((folder / "ports.json").read_bytes())["pairs"][0] == ["m0"]
    fields = {"ray", "width", "height", "distances", "fov_y", "aspect"}
    for frame in reference["frames"]:
        assert frame.keys() == VIEWS and all(scan.keys() == fields for scan in frame.values())
    prefix = 0
    shots = {}
    moves = {}
    with (folder / "input.jsonl").open("rb") as stream:
        for i, state in enumerate(map(json.loads, stream)):
            tick = state["tick"]
            if tick <= start:
                prefix = i + 1
            assert state.keys() - {"scan"} == {"v", "controls", "tick", "hz"}
            assert state["controls"] == list("abcd")
            if "scan" in state:
                scan = state["scan"]
                assert scan.keys() == fields and scan["ray"] in VIEWS
                assert (scan["width"], scan["height"]) == (128, 96)
                if tick > start:
                    shots.setdefault(tick, {})[scan["ray"]] = scan["distances"]
    tick = 0
    with (folder / "policy.log").open("rb") as stream:
        for cmd in map(json.loads, stream):
            if cmd["op"] == "step":
                tick += cmd["ticks"]
                assert set(cmd["set"]) == set("abcd")
                moves[tick] = (cmd["ticks"], [cmd["set"][k] for k in "abcd"])
    assert prefix > 1 and start in moves
    if folder != baseline:
        # The startup frame has no action. Compare through B and include
        # the first action of the return, chosen before its effects are seen.
        for name in ("input.jsonl", "observations.jsonl", "policy.log", "actions.jsonl"):
            with (folder / name).open("rb") as changed, (baseline / name).open("rb") as normal:
                for i in range(prefix):
                    assert next(changed) == next(normal), (name, i)
    with (folder / "observations.jsonl").open("rb") as stream:
        for raw in stream:
            assert not any(f in raw for f in (b'"command_held"', b'"zero_offset"', b'"applied_target"'))
    return moves, shots


def changed_pixels(left, right):
    # A dropped return is not evidence of motion. Recount independently
    # from sensor samples instead of trusting the policy's response event.
    assert left.keys() == right.keys()
    return sum(a is not None and b is not None and abs(a - b) > .005
               for view in left for a, b in zip(left[view], right[view]))


def check_response(folder, start, moves, shots, recovered):
    events = [e for e in map(json.loads, (folder / "policy.stderr").read_bytes().splitlines())
              if e.get("index") == 3]
    check, = [e for e in events if e["event"] == "check_response" and e["port"] == "a"]
    response, = [e for e in events if e["event"] == "response" and e["port"] == "a"]
    first = [e for e in events if e["event"] == "probe" and e["tick"] <= check["tick"]][-2:]
    retry = [e for e in events if e["event"] == "recheck" and check["tick"] < e["tick"] <= response["tick"]]
    assert len(first) == len(retry) == 2
    assert check["tick"] == first[1]["tick"] and response["tick"] == retry[1]["tick"]
    assert start < first[0]["tick"] < first[1]["tick"] <= start + 450 < retry[1]["tick"]
    up, down = [e["motors"] for e in first]
    initial = next(e["motors"] for e in events if e["event"] == "start")
    assert up[0] > initial[0] > down[0] and up[1:] == initial[1:] == down[1:]
    assert [e["motors"] for e in retry] == [up, down]
    for early, later in zip(first, retry):
        t, u = early["tick"], later["tick"]
        assert moves[t][1] == moves[u][1] == early["motors"]
        assert moves[t][0] < moves[u][0] == 225
        assert shots[u].keys() == VIEWS
    assert changed_pixels(*(shots[e["tick"]] for e in first)) < 4
    count = changed_pixels(*(shots[e["tick"]] for e in retry))
    assert response["changed"] == count and (count >= 4) == recovered
    return response["tick"], count


def check_physics(folder, name, start, tick, success):
    held_value = None
    with (folder / "audit.jsonl").open("rb") as stream:
        for state in map(json.loads, stream):
            d = state["drives"]["m0"]
            t = state["tick"]
            if t == start:
                held_value = d["target"]
            if name == "pinned":
                if t > start:
                    assert math.isclose(d["zero_offset"], d["max"] - d["min"], abs_tol=1e-6)
                    assert d["applied_target"] == d["max"]
            elif name != "normal":
                held = start < t <= start + (450 if name == "short" else 60_000)
                assert d["command_held"] is held
                assert d["applied_target"] == (held_value if held else d["target"])
    assert state["tick"] == tick and state["goal"]["success"] is success
    assert (state["goal"]["held"] >= 60) == success
    if name == "pinned":
        assert abs(d["position"] - d["max"]) < .003
    elif name == "held":
        assert abs(d["position"] - held_value) < .003 and d["target"] != held_value


def exercise(root, name, normal=None):
    success = name in ("normal", "short")
    start = normal["arrivals"][1]["tick"] if normal else None
    model = scenario(root, name, start)
    session = cli(root, "use", model, TEXT, "--reference", "task/reference.json", "--seed", "71",
                  "--out", name, code=0 if success else 3)
    row, = session["rounds"]
    assert session["success"] is row["success"] is success
    assert row["passed"] == 2 and row["route"] == ["start", "predict", "recall"]
    assert len(row["arrivals"]) == (3 if success else 2)
    if normal:
        assert normal["arrivals"][:2] == row["arrivals"][:2]
    else:
        start = row["arrivals"][1]["tick"]
    folder = root / name / "round-01"
    moves, shots = check_port(folder, root, root / "normal/round-01", start)
    check_physics(folder, name, start, row["ticks"], success)
    if success:
        assert row["stop"] is None and row["held"] >= 60 and row["arrivals"][2]["matched"]
    if normal:
        end, count = check_response(folder, start, moves, shots, success)
        if success:
            assert end < row["ticks"]
        else:
            assert row["stop"] == "no_visible_response" and row["held"] == 0
            assert end == row["ticks"] == max(moves)
    report = cli(root, "use_verify", name)
    assert report["success"] is success and report["ok"]
    assert report["decisions_identical"] and report["replay_identical"] and report["audit_identical"]
    print("ok", name, "verified", row["stop"] or "A-B-A", "changed pixels", count if normal else "n/a")
    return row


if __name__ == "__main__":
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        cli(root, "station", "stamp", "--seed", "0", "--path", "3", "--out", "task")
        normal = exercise(root, "normal")
        with ThreadPoolExecutor(max_workers=3) as pool:
            jobs = [pool.submit(exercise, root, name, normal) for name in ("short", "held", "pinned")]
            for job in jobs:
                job.result()
