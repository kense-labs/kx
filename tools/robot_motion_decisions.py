"""Replay motion_policy from its reference and anonymous sensor stream without KX."""
import argparse
from contextlib import ExitStack
import hashlib
import json
from pathlib import Path
import re
import struct
import sys

import robot_agent as agent
import robot_decisions as trace

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "sim/robot/examples"))
import motion_policy as policy


def encode(value):
    try:
        return (policy.encode(value) + "\n").encode()
    except (ValueError, TypeError) as exc:
        # The policy catches numerical errors to decide when to stop.
        # A bad recording must never be mistaken for that decision.
        raise trace.Invalid("invalid_policy_output") from exc


def distances(group, names, kind, upper=1000):
    if not isinstance(group, dict) or group.keys() != names:
        raise trace.Invalid("invalid_" + kind)
    for sensor in group.values():
        if not isinstance(sensor, dict) or sensor.keys() != {"distance"}:
            raise trace.Invalid("invalid_" + kind)
        value = sensor["distance"]
        if value is not None and not (trace.number(value) and 0 <= value <= upper):
            raise trace.Invalid("invalid_distance")


def image(row, action):
    if not agent.valid_scan(row, action) or (
        "scan" in row and (row["scan"]["fov_y"] != .96 or row["scan"]["aspect"] != 1.6)
    ):
        raise trace.Invalid("invalid_scan")


def reference(raw):
    ref = agent.decode(raw, "reference")
    if ref.keys() == {"scan"}:
        image(ref, policy.SCAN)
    elif ref.keys() == {"ranges"}:
        distances(ref["ranges"], {f"r{i}" for i in range(32)}, "ranges")
    else:
        raise trace.Invalid("invalid_reference")
    return ref


def observation(raw, tick, action, vision, axes, targets):
    state = agent.decode(raw, "observation")
    keys = agent.HEADER | (set() if vision else {"ranges"})
    if action and action["op"] == "scan":
        keys.add("scan")
    if (state.keys() != keys or state["ok"] is not True or state["scene"] != "episode"
            or any(type(state[k]) is not int or state[k] != v for k, v in (("v", 1), ("hz", 120), ("tick", tick)))):
        raise trace.Invalid("invalid_observation")
    image(state, action)
    distances(state["rays"], {"cam"} if vision else set(), "rays", 1001)
    if not vision:
        distances(state["ranges"], {f"r{i}" for i in range(32)}, "ranges")
    drives = state["drives"]
    if (not isinstance(drives, dict) or not 2 <= len(drives) <= 4
            or not all(re.fullmatch(r"[A-Za-z0-9_-]{1,32}", name) for name in drives)
            or (axes and drives.keys() != axes.keys())):
        raise trace.Invalid("invalid_drives")
    for name, drive in drives.items():
        if not isinstance(drive, dict) or drive.get("type") not in ("slide", "hinge", "spin", "belt", "thrust"):
            raise trace.Invalid("invalid_drive")
        kind = drive["type"]
        fields = {"min", "max", "target"}
        if kind in ("hinge", "spin"):
            fields |= {"speed", "angle", "torque"}
        elif kind == "slide":
            fields |= {"speed", "position", "force"}
        if (drive.keys() != fields | {"type"} or not all(trace.number(drive[k]) for k in fields)
                or not drive["min"] <= drive["target"] <= drive["max"]):
            raise trace.Invalid("invalid_drive")
        spec = kind, drive["min"], drive["max"]
        if axes.setdefault(name, spec) != spec:
            raise trace.Invalid("changed_drive")
        # KX reports the most recent request rounded to a float32.
        if struct.pack("f", drive["target"]) != struct.pack("f", targets.get(name, 0)):
            raise trace.Mismatch("target_mismatch")
    return state


def verify(directory):
    directory = Path(directory)
    raw_ref = trace.read(directory / "reference.json", trace.MAX_FRAME)
    ref = reference(raw_ref)
    vision = "scan" in ref
    axes, targets, events = {}, {}, []
    count = tick = scans = frames = 0
    learned = stop = previous = None
    inputs, outputs = hashlib.sha256(), hashlib.sha256()
    with ExitStack() as stack:
        source = stack.enter_context(trace.regular(directory / "observations.jsonl", 256 << 20))
        actions = stack.enter_context(trace.regular(directory / "actions.jsonl", trace.MAX_ACTIONS * (trace.MAX_COMMAND + 1)))
        notes = stack.enter_context(trace.regular(directory / "policy.stderr", trace.MAX_LOG))

        def exchange(action):
            nonlocal count, tick, scans, frames, previous
            if action is not None:
                if count >= trace.MAX_ACTIONS:
                    raise trace.Invalid("action_limit")
                recorded = trace.line(actions, trace.MAX_COMMAND)
                if not recorded:
                    raise trace.Mismatch("missing_action")
                if recorded != encode(action):
                    raise trace.Mismatch("action_mismatch")
                outputs.update(recorded)
                count += 1
                if action["op"] == "step":
                    tick += action["ticks"]
                    if tick > 24000:
                        raise trace.Invalid("tick_limit")
                    targets.update(action["set"])
                elif action["op"] == "scan" and vision:
                    scans += 1
                else:
                    raise trace.Invalid("unexpected_action")
            raw = trace.line(source, trace.MAX_FRAME)
            if not raw:
                raise trace.Mismatch("missing_observation")
            inputs.update(raw)
            frames += 1
            row = observation(raw, tick, action, vision, axes, targets)
            # A scan does not advance the world or resample per-tick sensors.
            regular = {k: v for k, v in row.items() if k != "scan"}
            if "scan" in row and regular != previous:
                raise trace.Mismatch("changed_same_tick")
            previous = regular
            return row

        def report(event):
            nonlocal learned, stop
            if trace.line(notes, trace.MAX_LOG) != encode(event):
                raise trace.Mismatch("stderr_mismatch")
            events.append(event["event"])
            if event["event"] == "identify":
                learned = encode(event["model"])
            if event["event"] == "stop":
                stop = event["reason"]

        policy.run(exchange, report, ref)
        if actions.read(1):
            raise trace.Mismatch("extra_actions")
        if source.read(1):
            raise trace.Mismatch("extra_observations")
        if notes.read(1):
            raise trace.Mismatch("extra_events")
    if trace.read(directory / "experience.json", trace.MAX_MODEL, optional=True) != learned:
        raise trace.Mismatch("experience_mismatch")
    return dict(ok=True, done=True, sensor="vision" if vision else "ranges", actions=count, scans=scans,
                observations=frames, tick=tick, events=events, policy_stop=stop, stderr_identical=True,
                experience_checked=learned is not None,
                reference_sha256=hashlib.sha256(raw_ref).hexdigest(), observations_sha256=inputs.hexdigest(),
                actions_sha256=outputs.hexdigest())


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("episode", type=Path)
    args = parser.parse_args(argv)
    try:
        print(json.dumps(verify(args.episode)))
        return 0
    except trace.Mismatch as exc:
        print(json.dumps(dict(ok=False, error=str(exc))))
        return 3
    except (trace.Invalid, agent.Failure) as exc:
        print(json.dumps(dict(ok=False, error=str(exc))))
    except (OSError, ValueError, TypeError, KeyError, IndexError, ArithmeticError, RecursionError):
        print(json.dumps(dict(ok=False, error="invalid_recording")))
    return 2


if __name__ == "__main__":
    sys.exit(main())
