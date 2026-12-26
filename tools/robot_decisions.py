"""Reproduce a --discover policy's decisions from recorded sensors, without KX."""
import argparse
from contextlib import contextmanager
import io
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import time

import robot_agent as agent

EXAMPLES = Path(__file__).resolve().parents[1] / "sim/robot/examples"
sys.path.insert(0, str(EXAMPLES))
import identify
import instructions
import lesson
import hashlib


SCRIPTS = ("work_policy", "depth_table", "identify", "instructions", "belt_policy", "route_policy", "panel_policy", "post_watch")
DONE = b'{"op":"done"}\n'
MAX_ACTIONS = 4096
MAX_FRAME = 1 << 20
MAX_COMMAND = 16384
MAX_LOG = 1 << 20
MAX_MODEL = 65536
TIMEOUT = 60
LAUNCH = ('import runpy, sys; sys.path.insert(0, "."); '
          'runpy.run_path("work_policy.py", run_name="__main__")')


class Invalid(Exception):
    """A required input is absent, unsafe to read or malformed."""


class Mismatch(Exception):
    """The supplied traces cannot be reproduced by the current policy."""


@contextmanager
def regular(path, limit):
    flags = (os.O_RDONLY | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_NOFOLLOW", 0)
             | getattr(os, "O_NOCTTY", 0) | getattr(os, "O_BINARY", 0))
    fd = os.open(path, flags)
    with os.fdopen(fd, "rb") as stream:
        meta = os.fstat(fd)
        if not stat.S_ISREG(meta.st_mode) or meta.st_size > limit:
            raise Invalid("invalid_file:" + path.name)
        yield stream


def read(path, limit, optional=False):
    try:
        with regular(path, limit) as stream:
            data = stream.read(limit+1)
    except FileNotFoundError:
        if optional:
            return None
        raise Invalid("missing_file:" + path.name) from None
    if len(data) > limit:
        raise Invalid("oversized:" + path.name)
    return data


def line(stream, limit):
    data = stream.readline(limit+2)
    if data and (len(data) > limit+1 or not data.endswith(b"\n")):
        raise Invalid("invalid_jsonl_line")
    return data


def number(value):
    return type(value) in (int, float) and -1e12 < value < 1e12


def sensor_row(raw, tick, action, belt):
    """Only the anonymous KX endpoints used by robot_task --discover."""
    state = agent.decode(raw, "observation")
    fields = agent.HEADER | (set() if belt else {"touch"})
    if action and action["op"] == "scan":
        fields.add("scan")
    if (state.keys() != fields or state["scene"] != "episode" or state["ok"] is not True
            or type(state["v"]) is not int or state["v"] != 1
            or type(state["hz"]) is not int or state["hz"] != 120
            or type(state["tick"]) is not int or state["tick"] != tick
            or not agent.valid_scan(state, action)):
        raise Invalid("invalid_observation")
    if "scan" in state and (state["scan"]["fov_y"] != .96 or state["scan"]["aspect"] != 1.6):
        raise Invalid("invalid_scan")
    rays = state["rays"]
    if (not isinstance(rays, dict) or rays.keys() != {"cam"} or not isinstance(rays["cam"], dict)
            or rays["cam"].keys() != {"distance"}):
        raise Invalid("invalid_ray")
    distance = rays["cam"]["distance"]
    if distance is not None and not (number(distance) and 0 <= distance <= 1001):
        raise Invalid("invalid_distance")
    if not belt:
        touch = state["touch"]
        if (not isinstance(touch, dict) or touch.keys() != {"tip"} or not isinstance(touch["tip"], dict)
                or touch["tip"].keys() != {"contact", "force"} or type(touch["tip"]["contact"]) is not bool
                or not number(touch["tip"]["force"])):
            raise Invalid("invalid_touch")
    drives = state["drives"]
    if not isinstance(drives, dict) or drives.keys() != ({"j0"} if belt else {"j0", "j1", "j2"}):
        raise Invalid("invalid_drives")
    for drive in drives.values():
        if not isinstance(drive, dict) or drive.get("type") not in ("slide", "hinge"):
            raise Invalid("invalid_drive")
        readings = {"position", "force"} if drive["type"] == "slide" else {"angle", "torque"}
        keys = readings | {"min", "max", "target", "speed"}
        if drive.keys() != keys | {"type"} or not all(number(drive[key]) for key in keys):
            raise Invalid("invalid_drive")


@contextmanager
def worker(folder, args, deadline, notes):
    # Only trusted checkout files enter the fresh working directory. Isolated
    # Python ignores the user's module path. This is not an OS sandbox.
    for module in SCRIPTS:
        shutil.copyfile(EXAMPLES / (module+".py"), folder / (module+".py"))
    command = [sys.executable, "-I", "-B", "-S", "-X", "utf8", "-c", LAUNCH, *args]
    proc = subprocess.Popen(command, cwd=folder, env={}, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, bufsize=0)
    try:
        yield agent.Channel(proc, deadline, "policy", stderr=notes)
    finally:
        if proc.poll() is None:
            proc.kill()
        proc.wait()
        for stream in (proc.stdin, proc.stdout, proc.stderr):
            stream.close()


def replay(directory, folder, report):
    deadline = time.monotonic()+TIMEOUT
    task = agent.decode(read(directory / "task.json", MAX_MODEL), "task")
    program = instructions.validate(task.get("program"))
    if "lesson_sha256" in task:
        raw = read(directory / "lesson.json", MAX_MODEL)
        if task.get("depth") is not True or hashlib.sha256(raw).hexdigest()!=task["lesson_sha256"]:
            raise Invalid("invalid_lesson")
        data=agent.decode(raw,"lesson")
        if data.get("name")!=task.get("task") or lesson.program(data)!=program:
            raise Invalid("lesson_mismatch")
    args = [json.dumps(program, separators=(",", ":"))]
    if task.get("depth") is True:
        instructions.spatial(program)
        args.append("--depth")
    belt = program[0]["op"] == "sort"
    prior = read(directory / "prior.json", MAX_MODEL, optional=True)
    experience = read(directory / "experience.json", MAX_MODEL, optional=True)
    expected_log = read(directory / "policy.stderr", MAX_LOG-1)
    if belt and (prior is not None or experience is not None):
        raise Invalid("unexpected_conveyor_memory")
    if not belt:
        args += ["--save", "experience.json"]
    if prior is not None:
        (folder / "prior.json").write_bytes(prior)
        try:
            identify.read_experience(folder / "prior.json")
        except (ValueError, RecursionError) as exc:
            raise Invalid("invalid_prior") from exc
        args += ["--load", "prior.json"]
    report.update(prior=prior is not None, experience_checked=False)

    notes = io.BytesIO()
    action = None
    with regular(directory / "observations.jsonl", 256 << 20) as observations, \
            regular(directory / "actions.jsonl", MAX_ACTIONS*(MAX_COMMAND+1)) as actions, \
            worker(folder, args, deadline, notes) as channel:
        while True:
            raw = line(observations, MAX_FRAME)
            if not raw:
                raise Mismatch("missing_observation")
            sensor_row(raw, report["tick"], action, belt)
            channel.send(raw)
            report["observations"] += 1
            reply = channel.receive(MAX_COMMAND)
            if reply == DONE:
                if observations.read(1):
                    raise Mismatch("extra_observations")
                if actions.read(1):
                    raise Mismatch("extra_actions")
                channel.finish()
                report["done"] = True
                break
            if report["actions"] >= MAX_ACTIONS:
                raise Invalid("action_limit")
            recorded = line(actions, MAX_COMMAND)
            if not recorded:
                raise Mismatch("missing_action")
            if reply != recorded:
                raise Mismatch("action_mismatch")
            action = agent.decode(reply, "policy")
            if action.get("op") not in ("step", "scan"):
                raise Mismatch("unexpected_action")
            if action["op"] == "step":
                if type(action.get("ticks")) is not int or not 1 <= action["ticks"] <= 2400:
                    raise Mismatch("invalid_step")
                report["tick"] += action["ticks"]
            if report["tick"] > 24000:
                raise Invalid("tick_limit")
            report["actions"] += 1

    if notes.getvalue() != expected_log:
        raise Mismatch("stderr_mismatch")
    report["stderr_identical"] = True
    if prior is not None and read(folder / "prior.json", MAX_MODEL) != prior:
        raise Mismatch("prior_changed")
    if experience is not None:
        if read(folder / "experience.json", MAX_MODEL, optional=True) != experience:
            raise Mismatch("experience_mismatch")
        report["experience_checked"] = True
    report["ok"] = True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("episode", type=Path)
    args = parser.parse_args()
    report = dict(ok=False, actions=0, observations=0, tick=0, done=False, stderr_identical=False)
    try:
        with tempfile.TemporaryDirectory() as folder:
            replay(args.episode, Path(folder), report)
        code = 0
    except Mismatch as exc:
        report["error"] = str(exc)
        code = 3
    except agent.Failure as exc:
        report["error"] = str(exc)
        code = 3 if str(exc).startswith("policy_") else 2
    except (Invalid, instructions.TaskError) as exc:
        report["error"] = str(exc)
        code = 2
    except (OSError, ValueError, TypeError, OverflowError, RecursionError, subprocess.TimeoutExpired):
        report["error"] = "invalid_recording"
        code = 2
    print(json.dumps(report))
    return code


if __name__ == "__main__":
    sys.exit(main())
