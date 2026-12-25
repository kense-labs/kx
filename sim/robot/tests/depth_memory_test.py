"""Test experience transfer across physical port permutations and session provenance."""

import hashlib
import json
import os
import shutil
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]
TOOLS = ROOT / "tools"
KX = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build/kx").resolve(strict=True)
# Entry i gives the signed, one-based OLD port operated by NEW port i.
# A four-cycle distinguishes this convention from its inverse.
MAPPING = [3, -1, -4, 2]
PHRASE = "按示范依次对齐工具"


def cli(folder, program, *args, code=0):
    p = subprocess.run(
        [sys.executable, "-B", TOOLS / program, *args, "--kx", folder / "kx"],
        check=False,
        capture_output=True,
        timeout=120,
        cwd=folder,
        env=dict(os.environ, TMPDIR=str(folder), PYTHONDONTWRITEBYTECODE="1"),
    )
    assert p.returncode == code, (p.returncode, program, args, p.stdout[-900:], p.stderr[-500:])
    return json.loads(p.stdout)


def read(path):
    return json.loads(path.read_bytes())


def save(path, obj):
    path.write_text(json.dumps(obj, separators=(",", ":"), allow_nan=False) + "\n")


def prepare(folder):
    for variant in (0, 1):
        task = folder / f"task{variant}"
        cli(
            folder,
            "robot_station.py",
            "stamp",
            "--path",
            "3",
            "--seed",
            "0",
            "--variant",
            str(variant),
            "--out",
            task,
        )
        scene = read(task / "model.json")
        old = sorted(scene["drives"], key=lambda d: d["id"])
        assert len(old) == 4
        for i, j in enumerate(MAPPING, 1):
            # Leave the solver order and all geometry, limits and task fields alone.
            joint = old[abs(j) - 1]
            joint["id"] = f"r{i}"
            if j < 0:
                joint["axis"] = [-x for x in joint["axis"]]
        save(task / "wired.json", scene)
    # The alternate path ends at the original A. Also test the independent
    # single-goal API with that exposure and its matching physical condition.
    del scene["checkpoints"]
    save(folder / "one.json", scene)
    save(folder / "frame.json", read(folder / "task1/reference.json")["frames"][-1])


def events(session):
    return [json.loads(s) for s in (session / "round-01/policy.stderr").read_bytes().splitlines()]


def verify(folder, session, parent, code=0):
    return cli(folder, "robot_use_verify.py", session, "--learn-from", parent, code=code)


def check_home_first(tmp):
    # Demonstrate home -> A. Only the second stop requires a motor survey.
    first_move = (tmp / "task0/show.jsonl").read_bytes().splitlines()[0]
    rest = {"op": "step", "ticks": 360}
    (tmp / "home.jsonl").write_bytes(json.dumps(rest).encode() + b"\n" + first_move + b"\n")
    cli(
        tmp,
        "robot_teach_path.py",
        "task0/original-model.json",
        "--script",
        "home.jsonl",
        "--tool",
        "tool",
        "--out",
        "home",
    )
    result = cli(
        tmp,
        "robot_use.py",
        "home/model.json",
        PHRASE,
        "--reference",
        "home/reference.json",
        "--out",
        "firsthome",
    )
    assert result["success"] and result["rounds"][0]["route"] == ["start", "neutral"]
    log = events(tmp / "firsthome")
    probes = [e for e in log if e["event"] == "probe"]
    assert len(probes) >= 8 and all(e["index"] == 2 for e in probes)
    child = cli(
        tmp,
        "robot_use.py",
        "one.json",
        "align by depth",
        "--reference",
        "frame.json",
        "--learn-from",
        "firsthome",
        "--out",
        "afterhome",
    )
    row = child["rounds"][0]
    assert child["success"] and row["held"] >= 60 and row["replay_identical"]
    assert row["experience"]["mapping"] == MAPPING and row["experience"]["poses"] == 2
    visits = [e for e in events(tmp / "afterhome") if e["event"] == "waypoint"]
    assert [(e["choice"], e["source"]) for e in visits] == [("transfer", 2)]
    assert verify(tmp, "afterhome", "firsthome")["experience_identical"]
    print("ok first motor probes at the second stop, both poses reusable")


def check_hidden_axis(tmp):
    # The fifth motor really turns a body, but it lies outside all three cameras.
    scene = read(tmp / "one.json")
    pos = [16, 0, 16]
    scene["bodies"].append(dict(id="remote", pos=pos, half=[0.1] * 3, dynamic=True))
    scene["drives"].append(
        dict(
            id="r5", type="hinge", a="bed", b="remote", anchor=pos,
            axis=[0, 1, 0], low=-0.7, high=0.7, rate=1.5, effort=30,
        )
    )
    save(tmp / "hidden.json", scene)
    for session, flags in (("adaptive", []), ("fixed", ["--view", "all"])):
        result = cli(
            tmp,
            "robot_use.py",
            "hidden.json",
            "align by depth",
            "--reference",
            "frame.json",
            "--out",
            session,
            *flags,
            code=3,
        )
        row = result["rounds"][0]
        assert not result["success"] and row["stop"] == "no_visible_response"
        assert row["replay_identical"] and row["corrections"] == 0
        response = row["responses"][-1]
        assert response["port"] == "e" and response["changed"] < 4
        log = events(tmp / session)
        rechecks = [e for e in log if e["event"] == "recheck"]
        assert [e["motors"][-1] for e in rechecks[-2:]] == [0.19, -0.19]
        for e in rechecks[-2:]:
            views = {a["view"] for a in log if a["event"] == "look" and a["tick"] == e["tick"]}
            assert views == {"v0", "v1", "v2"}
    print("ok invisible axis stopped after a three-camera recheck in adaptive and fixed modes")


def check_transfer(folder, session, source_positions):
    if session == "one":
        model, phrase, ref = "one.json", "align by depth", "frame.json"
    else:
        task = "task0" if session == "same" else "task1"
        model, phrase, ref = f"{task}/wired.json", PHRASE, f"{task}/reference.json"
    report = cli(
        folder,
        "robot_use.py",
        model,
        phrase,
        "--reference",
        ref,
        "--learn-from",
        "source",
        "--out",
        session,
    )
    assert report["success"] and report["attempts"] == 1
    root = folder / session
    assert read(root / "summary.json") == report
    row = report["rounds"][0]
    assert row["replay_identical"] and row["held"] >= 60 and row["stop"] is None
    proof = verify(folder, session, "source")
    assert proof["ok"] and proof["success"] and proof["experience_identical"]
    assert proof["decisions_identical"] and proof["replay_identical"] and proof["audit_identical"]
    assert proof["actions"] == row["actions"]
    ep = root / "round-01"
    job = read(ep / "job.json")
    assert job.keys() == {"instruction", "reference", "experience"}
    memory = job["experience"]
    assert memory.keys() == {"v", "axes", "home", "poses"} and len(memory["axes"]) == 4
    assert [p["motors"] for p in memory["poses"]] == source_positions
    assert all(
        p.keys() == {"goal", "motors"} and p["goal"].keys() == {"v0", "v1", "v2"}
        for p in memory["poses"]
    )
    log = events(root)
    assert [e["mapping"] for e in log if e["event"] == "remap"] == [MAPPING]
    assert row["experience"]["mapping"] == MAPPING and row["experience"]["poses"] == 3
    check = next(e for e in log if e["event"] == "experience_check")
    assert row["experience"]["sha256"] == check["sha256"]
    visits = [e for e in log if e["event"] == "waypoint"]
    choices = [e["choice"] for e in visits]
    if session == "one":
        assert choices == ["transfer"] and row["method"] == "geometry"
        assert set(row["reference_check"]) == {"v0", "v1", "v2"}
    else:
        expected = (
            ["transfer", "transfer", "recall"]
            if session == "same"
            else ["predict", "predict", "transfer"]
        )
        assert row["route"] == choices == expected and row["passed"] == 2
        assert len(row["arrivals"]) == 3
        assert all(v["matched"] and v["physical"] and v["held"] == 60 for v in row["arrivals"])

    # Cross-check the public mapping against commands actually written to the
    # motors. A correct log alone cannot hide an inverse or unsigned mapping.
    highs = {d["id"]: d["high"] for d in read(folder / model)["drives"]}
    timeline = {}
    tick = 0
    for raw in (ep / "actions.jsonl").read_bytes().splitlines():
        command = json.loads(raw)
        if command["op"] == "step":
            tick += command["ticks"]
            timeline[tick] = command["set"]
    for visit in visits:
        if visit["choice"] != "transfer":
            continue
        old = source_positions[visit["source"] - 1]
        request = [old[abs(i) - 1] * (1 if i > 0 else -1) for i in MAPPING]
        start = next(e for e in log if e["event"] == "start" and e["index"] == visit["index"])
        assert start["motors"] == request
        assert timeline[start["tick"]] == {
            name: highs[name] * x for name, x in zip(sorted(highs), request)
        }
    assert (ep / "replay.jsonl").read_bytes() == (ep / "observations.jsonl").read_bytes()
    print("ok", session, choices, MAPPING, row["scans"], "depth scans")
    return row


def reject_changes(tmp):
    assert verify(tmp, "same", "same", 3)["error"] == "self_experience"
    (tmp / "alias").symlink_to("same", target_is_directory=True)
    assert verify(tmp, "same", "alias", 3)["error"] == "self_experience"
    assert verify(tmp, "same", "one", 3)["error"] == "experience_mismatch"
    # The recorded anonymous observation no longer agrees with its projection.
    with (tmp / "source/round-01/input.jsonl").open("r+b") as data:
        first = data.readline()
        altered = first.replace(b'"a"', b'"x"', 1)
        assert first != altered
        data.seek(0)
        data.write(altered)
        data.flush()
        assert verify(tmp, "same", "source", 3)["error"] == "input_mismatch"
        rejected = cli(
            tmp,
            "robot_use.py",
            "task0/wired.json",
            PHRASE,
            "--reference",
            "task0/reference.json",
            "--learn-from",
            "source",
            "--out",
            "bad",
            code=2,
        )
        assert not rejected["success"] and not (tmp / "bad").exists()
        data.seek(0)
        data.write(first)

    # Change an unused pose in the single-station job. Even a matching update
    # to the local fingerprint and event stream cannot match the verified parent.
    root = tmp / "one"
    ep = root / "round-01"
    job = read(ep / "job.json")
    job["experience"]["poses"][1]["motors"][0] = 0
    save(ep / "job.json", job)
    assert verify(tmp, "one", "source", 3)["error"] == "stderr_mismatch"
    digest = hashlib.sha256(
        json.dumps(job["experience"], sort_keys=True, separators=(",", ":")).encode()
    ).hexdigest()
    report = read(root / "summary.json")
    info = report["rounds"][0]["experience"]
    old = info["sha256"]
    assert old != digest
    stderr = ep / "policy.stderr"
    stderr.write_bytes(stderr.read_bytes().replace(old.encode(), digest.encode()))
    info["sha256"] = digest
    save(root / "summary.json", report)
    assert verify(tmp, "one", "source", 3)["error"] == "experience_mismatch"
    print("ok wrong parent, tampered source input and rewritten experience rejected")


def main(tmp):
    shutil.copy2(KX, tmp / "kx")
    prepare(tmp)
    report = cli(
        tmp,
        "robot_use.py",
        "task0/model.json",
        PHRASE,
        "--reference",
        "task0/reference.json",
        "--out",
        "source",
    )
    assert report["success"] and report["rounds"][0]["route"] == ["start", "predict", "recall"]
    positions = {}
    for e in events(tmp / "source"):
        if e["event"] == "confirm":
            positions[e["index"]] = e["motors"]
    source_positions = [positions[i] for i in (1, 2, 3)]
    with ThreadPoolExecutor(max_workers=4) as pool:
        home = pool.submit(check_home_first, tmp)
        hidden = pool.submit(check_hidden_axis, tmp)
        runs = {
            name: pool.submit(check_transfer, tmp, name, source_positions)
            for name in ("same", "new", "one")
        }
        same = runs["same"].result()
        assert same["ticks"] < report["rounds"][0]["ticks"]
        assert runs["one"].result()["experience"] == same["experience"]
        assert runs["new"].result()["experience"] == same["experience"]
        home.result()
        hidden.result()
    reject_changes(tmp)


if __name__ == "__main__":
    with TemporaryDirectory() as tmp:
        main(Path(tmp))
