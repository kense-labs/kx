"""Independent episodes for the rhythm CLI, offline decisions and feedback."""

import json
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "tools"), str(ROOT / "sim/robot/examples")]
import robot_agent
import robot_rhythm as tasks
from switch_trace import Edges

KX = Path(sys.argv[1] if len(sys.argv) > 1 else "build/kx").resolve()
RUN = ROOT / "tools/robot_rhythm.py"
VERIFY = ROOT / "tools/robot_rhythm_decisions.py"


def call(*args, code=0):
    r = subprocess.run([sys.executable, *args], capture_output=True, timeout=45)
    assert r.returncode == code, (args, r.returncode, r.stderr[-400:], r.stdout[-300:])
    return json.loads(r.stdout)


def train(directory, *args, code=0):
    r = call(RUN, *args, "--kx", KX, "--out", directory, code=code)
    if code == 2:
        return r
    assert r["success"] == (code == 0) and r["error"] == (None if not code else "goal_not_held")
    check = call(VERIFY, directory)
    assert check["ok"] and len(check["rounds"]) == r["attempts"]
    for x, y in zip(r["rounds"], check["rounds"]):
        assert x["verified_timing"] and x["replay_identical"] and x["accepted"]
        assert x["actions"] == y["actions"] and x["memory_sha256"] == y["memory_sha256"]
        if "--expect" not in args:
            assert y["judged_against_program"] == x["score"]
    return r


def write(path, data):
    path.write_text(json.dumps(data))
    return path


def invalid_edges():
    def row(t, c, a, b):
        return dict(
            ok=True, hz=120, tick=t, switches=dict(k=dict(down=a > b, count=c, pressed_at=a, released_at=b))
        )

    d = Edges()
    assert d.observe(row(0, 0, -1, -1)) == []
    assert d.observe(row(20, 1, 8, 17)) == [(8, "k", True), (17, "k", False)]
    assert d.observe(row(23, 2, 22, 17)) == [(22, "k", True)]
    assert d.observe(row(32, 3, 31, 25)) == [(25, "k", False), (31, "k", True)]
    for wrong in [row(35, 5, 35, 34), row(30, 3, 29, 25), row(36, 3, 32, 25), row(36, True, 35, 34)]:
        try:
            d.observe(wrong)
        except ValueError:
            continue
        raise AssertionError(wrong)
    assert not robot_agent.valid_switches(row(4, 1, 4, -1)["switches"], 3)


def test(base):
    invalid_edges()
    initial = base / "seed"
    keys = ["keys", "--rig", "0", "--wiring", "7"]
    r = train(initial, *keys)
    assert [x["score"]["matched"] for x in r["rounds"]] == [0, 77]
    assert r["rounds"][0]["memory_sha256"] == r["rounds"][1]["input_sha256"]
    first, last = initial / "round-01", initial / "round-02"
    assert (first / "model.json").read_bytes() == (last / "model.json").read_bytes()
    clean = base / "isolated"
    shutil.copytree(
        initial,
        clean,
        ignore=shutil.ignore_patterns(
            "*model.json",
            "summary.json",
            "timing.json",
            "audit.jsonl",
            "replay.jsonl",
            "task.json",
            "source.json",
            "*.log",
        ),
    )
    assert call(VERIFY, clean)["ok"]
    for filename in ["actions.jsonl", "observations.jsonl", "candidate.json", "policy.stderr"]:
        path = clean / "round-01" / filename
        raw = path.read_bytes()
        path.write_bytes(raw + b"{}\n")
        assert not call(VERIFY, clean, code=3)["ok"]
        path.write_bytes(raw)
    fake = clean / "round-02/input.json"
    fake.write_bytes((clean / "memory.json").read_bytes())
    assert call(VERIFY, clean, code=3)["error"] == "broken_memory_chain"
    assert train(clean, *keys, code=2)["error"] == "output_unavailable"
    occupied = base / "occupied"
    occupied.mkdir()
    assert train(occupied, *keys, code=2)["error"] == "output_unavailable"
    assert not list(occupied.iterdir())
    print("ok 0 to 77, edge sampling, decision-only replay, tampering and memory provenance")
    # A command tape does not transfer to a differently wired press.
    trace = last / "observations.jsonl"
    press = base / "other"
    r = train(press, "press", "--rig", "3", "--wiring", "19", "--imitate", trace)
    assert r["attempts"] >= 2
    observed = tasks.events_only(trace)
    assert json.loads((press / "source.json").read_bytes()) == observed
    replay = subprocess.run(
        [
            KX,
            "robot",
            "run",
            press / "round-01/model.json",
            "--script",
            last / "actions.jsonl",
            "--require-held",
        ],
        capture_output=True,
        timeout=20,
    )
    assert replay.returncode == 3 and not json.loads(replay.stdout.splitlines()[-1])["score"]["success"]
    r = train(
        base / "warm",
        "press",
        "--rig",
        "3",
        "--wiring",
        "19",
        "--load",
        press / "memory.json",
        "--pattern",
        "104",
    )
    assert r["rounds"][0]["mode"] == "transfer" and r["rounds"][-1]["score"]["matched"] == 56
    assert train(base / "audit", *keys, "--imitate", last / "audit.jsonl", code=2)["error"] == "usage"
    print("ok imitation from switch readings, direct playback rejected, new machine pattern")
    chord = dict(
        end=380,
        tolerance=2,
        events=[dict(key=f"k{k}", start=t, stop=t + 38) for t in (66, 164, 254) for k in range(8)],
    )
    r = train(base / "probe", "keys", "--wiring", "17", "--score", write(base / "chord.json", chord))
    assert [x["mode"] for x in r["rounds"]] == ["cold", "probe", "transfer"]
    assert r["rounds"][-1]["score"]["matched"] == 24
    print("ok ambiguous simultaneous chords resolved by a separately scored probe")
    corrected = base / "correct"
    train(corrected, *keys, "--load", initial / "memory.json", "--feedback", "第3个音提前8步")
    expected = corrected / "program.json"
    blind = base / "blind"
    bad = train(
        blind, *keys, "--load", initial / "memory.json", "--rounds", "1", "--expect", expected, code=3
    )
    assert bad["rounds"][0]["score"]["matched"] == 76
    assert json.loads((blind / "round-01/policy.stderr").read_bytes())["score"]["matched"] == 77
    assert (blind / "round-01/actions.jsonl").read_bytes() == (last / "actions.jsonl").read_bytes()
    fixed = train(
        base / "fixed",
        *keys,
        "--load",
        initial / "memory.json",
        "--expect",
        expected,
        "--feedback",
        "note 3 earlier 8 ticks",
    )
    assert fixed["target_sha256"] == fixed["program_sha256"]
    assert (base / "fixed/round-01/model.json").read_bytes() == (blind / "round-01/model.json").read_bytes()
    assert (base / "fixed/round-01/actions.jsonl").read_bytes() == (corrected / "round-01/actions.jsonl").read_bytes()
    assert train(base / "impossible", *keys, "--feedback", "第1个音提前99步", code=2)["error"] == "usage"
    slow = train(base / "slow", *keys, "--respond", initial, "--feedback", "整体太快")
    faster = train(base / "faster", *keys, "--respond", base / "slow", "--feedback", "too slow")
    assert slow["tempo"]["step"] > faster["tempo"]["step"] > 0
    assert faster["tempo"]["remaining"] < slow["tempo"]["remaining"]
    write(base / "slow/tempo.json", {"base": chord, "history": []})
    assert (
        train(base / "changed", *keys, "--respond", base / "slow", "--feedback", "too slow", code=2)[
            "error"
        ]
        == "usage"
    )
    print("ok unseen changed requirement, explicit correction and qualitative tempo feedback")


with TemporaryDirectory() as temp:
    test(Path(temp))
