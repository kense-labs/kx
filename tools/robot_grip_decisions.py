"""Recompute grip_policy decisions from a restricted observation stream, without KX."""

import argparse
import hashlib
import json
import math
import sys
from contextlib import ExitStack
from pathlib import Path

import robot_agent as agent
import robot_decisions as trace

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "sim/robot/examples"))
import grip_policy

AXES = {"x", "z", "lower", "yaw", "jaw1", "jaw2"}
TRANSFER = (AXES - {"x", "z"}) | {"m0", "m1"}


def fields(value, names):
    return isinstance(value, dict) and value.keys() == names


def observation(raw, tick, action, targets, efforts, types, transfer):
    """Accept only the sensor endpoints and drive settings of the gripper."""
    row = agent.decode(raw, "observation")
    keys = agent.HEADER | {"wrench", "touch"}
    if transfer:
        keys.add("ranges")
        if not isinstance(row, dict) or not fields(row.get("ranges"), {f"r{i}" for i in range(16)}):
            raise trace.Invalid("invalid_ranges")
        for point in row["ranges"].values():
            if not fields(point, {"distance"}):
                raise trace.Invalid("invalid_ranges")
            d = point["distance"]
            if d is not None and not (trace.number(d) and 0 <= d <= 9):
                raise trace.Invalid("invalid_range_value")
    if action.get("op") == "scan":
        keys.add("scan")
    if (
        not fields(row, keys)
        or row["ok"] is not True
        or row["scene"] != "episode"
        or any(type(row[k]) is not int or row[k] != n for k, n in (("v", 1), ("tick", tick), ("hz", 120)))
    ):
        raise trace.Invalid("invalid_observation")
    if not agent.valid_scan(row, action) or (
        "scan" in row and (row["scan"]["fov_y"] != 0.96 or row["scan"]["aspect"] != 1.6)
    ):
        raise trace.Invalid("invalid_scan")
    rays = {"top", "gap"}
    if transfer and isinstance(row["rays"], dict) and "seat" in row["rays"]:
        rays.add("seat")
    types.setdefault("rays", rays)
    for group, names in (("rays", types["rays"]), ("wrench", {"wrist"}), ("touch", {"finger1", "finger2"})):
        if not fields(row[group], names) or not all(
            fields(sensor, agent.SENSORS[group]) for sensor in row[group].values()
        ):
            raise trace.Invalid("invalid_" + group)
    for ray in row["rays"].values():
        d = ray["distance"]
        if d is not None and not (trace.number(d) and 0 <= d <= 1001):
            raise trace.Invalid("invalid_distance")
    for finger in row["touch"].values():
        if type(finger["contact"]) is not bool or not trace.number(finger["force"]):
            raise trace.Invalid("invalid_touch")
    wrist = row["wrench"]["wrist"]
    if type(wrist["valid"]) is not bool:
        raise trace.Invalid("invalid_wrench")
    for vec in (wrist["force"], wrist["torque"]):
        if not isinstance(vec, list) or len(vec) != 3 or not all(trace.number(x) for x in vec):
            raise trace.Invalid("invalid_wrench")
    if not fields(row["drives"], targets.keys()):
        raise trace.Invalid("invalid_drives")
    for name, drive in row["drives"].items():
        if not isinstance(drive, dict):
            raise trace.Invalid("invalid_drive")
        kind = drive.get("type")
        if name in ("m0", "m1"):
            if kind not in ("hinge", "slide"):
                raise trace.Invalid("invalid_drive")
            types.setdefault(name, kind)
        elif name == "yaw":
            types[name] = "hinge"
        else:
            types[name] = "slide"
        numeric = {"min", "max", "target", "speed"} | (
            {"angle", "torque"} if types[name] == "hinge" else {"position", "force"}
        )
        if name in efforts:
            numeric.add("effort")
        if (
            not fields(drive, numeric | {"type"})
            or drive["type"] != types[name]
            or not all(trace.number(drive[k]) for k in numeric)
            or not drive["min"] <= drive["target"] <= drive["max"]
        ):
            raise trace.Invalid("invalid_drive")
        # KX encodes float32 targets. Compare to the regenerated command only.
        if not math.isclose(drive["target"], targets[name], rel_tol=2e-7, abs_tol=1e-8):
            raise trace.Mismatch("target_mismatch")
        if name in efforts and not math.isclose(drive["effort"], efforts[name], rel_tol=2e-7):
            raise trace.Mismatch("effort_mismatch")
    return row


def replay(directory, result, transfer=False):
    task = agent.decode(trace.read(directory / "task.json", trace.MAX_MODEL), "task")
    destination, mode, limit = (task.get(k) for k in ("destination", "mode", "max_effort"))
    if (
        not isinstance(destination, str)
        or destination not in grip_policy.TRAYS
        or mode not in grip_policy.MODES
        or not trace.number(limit)
        or not 4 <= limit <= 40
    ):
        raise trace.Invalid("invalid_task")

    observed, emitted = hashlib.sha256(), hashlib.sha256()
    targets = dict.fromkeys(TRANSFER if transfer else AXES, 0.0)
    types = {}
    if transfer:
        import transfer_policy

        raw = trace.read(directory / "prior.json", 8192, optional=True)
        prior = transfer_policy.check_model(agent.decode(raw, "prior")) if raw is not None else None
    efforts = {}
    with ExitStack() as stack:
        source = stack.enter_context(trace.regular(directory / "observations.jsonl", 256 << 20))
        actions = stack.enter_context(
            trace.regular(directory / "actions.jsonl", trace.MAX_ACTIONS * (trace.MAX_COMMAND + 1))
        )
        events = stack.enter_context(trace.regular(directory / "policy.stderr", trace.MAX_LOG))

        def request(**action):
            if action:
                if result["actions"] >= trace.MAX_ACTIONS:
                    raise trace.Invalid("action_limit")
                actual = (json.dumps(action, separators=(",", ":")) + "\n").encode()
                recorded = trace.line(actions, trace.MAX_COMMAND)
                if not recorded:
                    raise trace.Mismatch("missing_action")
                if recorded != actual:
                    raise trace.Mismatch("action_mismatch")
                emitted.update(actual)
                result["actions"] += 1
                result["tick"] += action.get("ticks", 0)
                if result["tick"] > 24000:
                    raise trace.Invalid("tick_limit")
                targets.update(action.get("set", {}))
                efforts.update(action.get("effort", {}))
            raw = trace.line(source, trace.MAX_FRAME)
            if not raw:
                raise trace.Mismatch("missing_observation")
            state = observation(raw, result["tick"], action, targets, efforts, types, transfer)
            observed.update(raw)
            result["observations"] += 1
            return state

        def event(record):
            if (json.dumps(record) + "\n").encode() != trace.line(events, trace.MAX_LOG):
                raise trace.Mismatch("stderr_mismatch")
            result["events"].append(record["event"])

        try:
            if transfer:
                transfer_policy.run(request, event, destination, mode, limit, prior)
            else:
                grip_policy.transfer(request, destination, mode, limit, report=event)
        except RuntimeError as exc:
            # A deliberate early stop is also a replayable decision.
            event({"event": "stop", "reason": str(exc)})
            result["policy_stop"] = str(exc)
        if actions.read(1):
            raise trace.Mismatch("extra_actions")
        if source.read(1):
            raise trace.Mismatch("extra_observations")
        if events.read(1):
            raise trace.Mismatch("extra_events")
    result.update(
        ok=True,
        done=True,
        stderr_identical=True,
        observations_sha256=observed.hexdigest(),
        actions_sha256=emitted.hexdigest(),
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("episode", type=Path)
    parser.add_argument(
        "--transfer", action="store_true", help="Replay a robot_transfer episode with anonymous drives"
    )
    args = parser.parse_args()
    result = {
        "ok": False,
        "done": False,
        "actions": 0,
        "observations": 0,
        "tick": 0,
        "events": [],
        "stderr_identical": False,
        "policy_stop": None,
    }
    try:
        replay(args.episode, result, args.transfer)
        code = 0
    except trace.Mismatch as exc:
        result["error"] = str(exc)
        code = 3
    except (agent.Failure, trace.Invalid) as exc:
        result["error"] = str(exc)
        code = 2
    except (OSError, ValueError, TypeError, ArithmeticError, RecursionError):
        result["error"] = "invalid_recording"
        code = 2
    print(json.dumps(result))
    return code


if __name__ == "__main__":
    sys.exit(main())
