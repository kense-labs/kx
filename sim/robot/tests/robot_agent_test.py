"""Black-box tests for an external JSON Lines policy and two KX replays."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import textwrap

KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
RUNNER = Path(__file__).resolve().parents[3] / "tools" / "robot_agent.py"

# The policy can identify its own sensors. The payload and scoring rules are
# available only in the independent audit, never in the policy's input pipe.
MODEL = dict(version=1, name="cell", bodies=[
    dict(id="table", pos=[0, -.1, 0], half=[2, .1, 2]),
    dict(id="payload", pos=[0, .1, 0], half=[.1]*3, density=125, dynamic=True),
    dict(id="base", pos=[1, .8, 0], half=[.1]*3),
    dict(id="camera", pos=[1, 1, 0], dynamic=True, half=[.1]*3)],
    drives=[dict(id="fixed", type="weld", a="base", b="camera")],
    wrench_sensors=[dict(id="wrist", drive="fixed")],
    tactile=["table"], imus=[dict(id="nav", link="camera")],
    rays=[dict(id="eye", link="camera", start=[-1, 0, 0], axis=[0, -1, 0], range=3)],
    goal=dict(link="payload", point=[0, .1, 0], hold=8),
    impulses=[dict(link="payload", tick=16, impulse=[0, 1.5, 0])])

HEADER = """
import json, os, sys, time
assert sys.argv[1:] == ["--token", "test"]
def observe():
    line = input()
    assert "payload" not in line
    obs = json.loads(line)
    assert obs.keys() <= {"v","ok","scene","tick","hz","rays","drives","touch","scan","imu","wrench"}
    return obs
def send(**action):
    print(json.dumps(action), flush=True)
state = observe()
"""
GOOD = """
assert state["tick"] == 0 and not state["imu"]["nav"]["valid"]
assert state["wrench"]["wrist"].keys() == {"valid","force","torque"}
assert state["rays"]["eye"].keys() == {"distance"}
send(op="scan", ray="eye", width=64, height=48)
image = observe()["scan"]
assert image.keys() == {"width","height","ray","distances","fov_y","aspect"}
assert len(image["distances"]) == 3072 and None in image["distances"]
send(op="step", ticks=16)
final = observe()
assert final["tick"] == 16 and final["touch"]["table"]["contact"]
assert final["imu"]["nav"]["valid"] and final["wrench"]["wrist"]["valid"]
print("finished", file=sys.stderr)
send(op="done")
"""


def episode(name, script, *options, code=3, model="cell file.json", exe=None):
    folder = base / name
    (base / "local policy.py").write_text(HEADER + textwrap.dedent(script))
    command = [sys.executable, RUNNER, model, "--kx", exe or os.path.relpath(KX, base),
               "--out", name, "--seed", "40", "--noise-mm", "2", "--dropout", ".05",
               *options, "--", sys.executable, "local policy.py", "--token", "test"]
    p = subprocess.run(command, cwd=base, capture_output=True, timeout=12)
    assert p.returncode == code, (name, p.returncode, p.stdout, p.stderr)
    result = json.loads(p.stdout)
    if result["error"] != "output_unavailable":
        assert (folder / "summary.json").read_bytes() == p.stdout
    assert result["success"] == (code == 0)
    return result


def success():
    result = episode("success", GOOD, "--max-actions", "2", "--max-ticks", "16", code=0)
    out = base / "success"
    assert result["actions"] == 2 and result["scans"] == 1 and result["tick"] == 16
    assert result["replay_identical"] and result["goal"]["held"] >= 8
    assert not result["hide_scene_name"] and not (out / "original-model.json").exists()
    assert json.loads((out / "observations.jsonl").read_bytes().splitlines()[0])["scene"] == MODEL["name"]
    assert json.loads((out / "model.json").read_bytes()) == MODEL
    assert (out / "policy.stderr").read_text() == "finished\n"
    actions = (out / "actions.jsonl").read_bytes()
    assert [json.loads(line)["op"] for line in actions.splitlines()] == ["scan", "step"]
    assert len((out / "policy.log").read_bytes().splitlines()) == 3
    observations = (out / "observations.jsonl").read_bytes()
    assert result["actions_sha256"] == hashlib.sha256(actions).hexdigest()
    assert result["observations_sha256"] == hashlib.sha256(observations).hexdigest()
    assert observations == (out / "replay.jsonl").read_bytes()
    assert b"payload" not in observations
    audit = subprocess.check_output([KX, "robot", "run", out / "model.json",
                                     "--require-held"], input=actions, timeout=5)
    assert audit == (out / "audit.jsonl").read_bytes() and b"payload" in audit
    prior = (out / "summary.json").read_bytes()
    assert episode("success", GOOD, code=2)["error"] == "output_unavailable"
    assert prior == (out / "summary.json").read_bytes()
    print("ok relative paths, sensor-only policy, exact replay, independent scoring and immutable output")


def hidden_name():
    reports = []
    for name in ("first_light", "second_light"):
        model = dict(MODEL, name=name)
        source = base / (name + ".json")
        source.write_text(json.dumps(model, indent=2) + "\n")
        report = episode(name, 'assert state["scene"] == "episode"\n' + GOOD,
                         "--hide-scene-name", model=source, code=0)
        reports.append(report)
        out = base / name
        assert report["hide_scene_name"] and report["replay_identical"]
        assert (out / "original-model.json").read_bytes() == source.read_bytes()
        assert json.loads((out / "model.json").read_bytes()) == dict(model, name="episode")
        for log in ("observations", "replay", "audit"):
            lines = (out / (log + ".jsonl")).read_bytes().splitlines()
            assert all(json.loads(line)["scene"] == "episode" for line in lines)
    assert reports[0]["observations_sha256"] == reports[1]["observations_sha256"]
    print("ok scene names hidden across both replays, original model retained")


def queued_and_modified():
    # The first line occupies the full 24-byte command plus CRLF. A short
    # read must not turn the pre-written second reply into a valid action.
    cmd = b'{"op":"step","ticks":12}\r\n{"op":"done"}\n'
    result = episode("queued", f"os.write(1, {cmd!r})\nobserve()", "--max-line-bytes", "24")
    assert result["error"] == "policy_extra_output" and result["actions"] == 0
    for name in ("actions", "observations"):
        # Simulate an output mix-up by replacing a live file before verify.
        script = f"""
            from pathlib import Path
            path = Path("{name}") / "{name}.jsonl"
            path.rename(path.with_suffix(".previous"))
            path.write_bytes(b"")
        """
        report = episode(name, textwrap.dedent(script) + GOOD)
        assert report["error"] == name + "_changed" and not report["replay_identical"]
        assert not (base / name / "audit.jsonl").exists()
    print("ok queued replies at CRLF limit and replaced live transcripts rejected")


def failed_goal():
    short = episode("short", 'send(op="done")', model="drone")
    assert short["actions"] == 0 and short["replay_identical"] and short["error"] == "goal_not_held"
    lost = episode("lost", """
        send(op="step", ticks=20)
        observe()
        send(op="done")
    """)
    assert lost["goal"]["success"] and lost["goal"]["held"] == 0
    assert lost["error"] == "goal_not_held" and lost["replay_identical"]
    assert (base / "lost" / "audit.jsonl").exists()
    print("ok empty policy and lost hold both fail final scoring")


def errors():
    for name, script, error, options in [
        ("reset", 'send(op="reset")', "forbidden_op", []),
        ("extra", 'send(op="done", ticks=1)', "forbidden_op", []),
        ("bad", 'print("broken")', "policy_bad_json", []),
        ("duplicate", """print('{"op":"reset","op":"done"}')""", "policy_bad_json", []),
        ("ticks", 'send(op="step", ticks=True)', "bad_ticks", []),
        ("unknown", 'send(op="step", ticks=1, set={"bogus":1})', "kx_rejected", []),
        ("huge", 'print("!" * 100000)', "policy_line_too_long", ["--max-line-bytes", "32"]),
        ("time", 'send(op="step", ticks=2)', "tick_limit", ["--max-ticks", "1"]),
        ("steps", 'send(op="step", ticks=1)\nobserve()\nsend(op="scan", ray="eye", width=1, height=1)',
         "action_limit", ["--max-actions", "1"]),
        ("extra_line", 'send(op="done")\nsend(op="step", ticks=1)', "policy_extra_output", []),
        ("eof", "sys.exit(0)", "policy_eof", []),
        ("exit", 'send(op="done")\nsys.exit(1)', "policy_exit", []),
    ]:
        result = episode(name, script, *options)
        assert result["error"] == error, (name, result)
        out = base / name
        assert result["actions"] == (name == "steps") == len((out / "actions.jsonl").read_bytes().splitlines())
        assert not (out / "audit.jsonl").exists() and (out / "observations.jsonl").stat().st_size
    assert (base / "huge" / "policy.log").stat().st_size <= 34
    assert json.loads((base / "unknown" / "rejection.json").read_bytes())["error"] == "unknown_drive"
    assert episode("missing", GOOD, code=2, model="missing.json")["error"] == "invalid_model"
    print("ok rejected malformed output, resets, KX errors, limits and abnormal exits")


def timeout():
    slow = base / "delayed-kx"
    slow.write_text("#!/bin/sh\nsleep 5\n")
    slow.chmod(0o755)
    result = episode("startup", GOOD, "--timeout", ".1", exe="./delayed-kx")
    assert result["error"] == "timeout" and result["phase"] == "model"
    result = episode("timeout", """
        print(os.getpid(), file=sys.stderr, flush=True)
        print('{"op":', end="", flush=True)
        time.sleep(60)
    """, "--timeout", "0.8")
    assert result["error"] == "timeout"
    folder = base / "timeout"
    assert (folder / "policy.log").read_text() == '{"op":'
    pid = int((folder / "policy.stderr").read_text())
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        pass
    else:
        raise AssertionError("timed-out policy still running")
    print("ok partial-line timeout kills the worker and keeps evidence")


def divergent_replay():
    # Keep JSON values intact while changing the wire representation.
    wrapper = base / "different"
    wrapper.write_text(f"""#!/usr/bin/env python3
import os, sys, subprocess
args = [{str(KX)!r}, *sys.argv[1:]]
if "--script" in args and "--sensors-only" in args:
    sys.stdout.buffer.write(b" " + subprocess.check_output(args))
else:
    os.execv(args[0], args)
""")
    wrapper.chmod(0o755)
    report = episode("different-bytes", GOOD, exe="./different")
    assert report["error"] == "replay_mismatch" and not report["replay_identical"]
    print("ok replay with equivalent JSON and different bytes fails")


if __name__ == "__main__":
    Path("build").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir="build", prefix="robot-agent.") as tmp:
        base = Path(tmp).resolve()
        (base / "cell file.json").write_text(json.dumps(MODEL))
        success()
        hidden_name()
        queued_and_modified()
        failed_goal()
        errors()
        timeout()
        divergent_replay()
