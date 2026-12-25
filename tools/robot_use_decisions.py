"""Replay one robot_use round or an ordered session, without loading KX or the model."""

import argparse
from contextlib import ExitStack
import hashlib
import json
from pathlib import Path
import struct
import sys

import robot_agent as agent
import robot_decisions as trace

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "sim/robot/examples"))
import motion_policy
import robot_pose
import robot_path
from robot_port import Port
import use_policy

# A job wraps a full reference in a JSON object with instruction and options.
MAX_JOB = robot_path.MAX_REFERENCE + robot_path.MAX_EXPERIENCE + trace.MAX_FRAME


def encode(value):
    try:
        return (motion_policy.encode(value) + "\n").encode()
    except (TypeError, ValueError) as exc:
        raise trace.Invalid("invalid_policy_value") from exc


def canonical(value):
    # Do not equate True and 1, even in nested memory values.
    return json.dumps(value, sort_keys=True, allow_nan=False)


def configuration(folder):
    job = agent.decode(trace.read(folder / "job.json", MAX_JOB), "job")
    adapter = agent.decode(trace.read(folder / "ports.json", trace.MAX_MODEL), "ports")
    if (
        not job.keys()
        <= {
            "instruction",
            "reference",
            "score",
            "prior",
            "override",
            "experience",
            "view",
            "no_reuse",
            "fit_motion",
        }
        or not isinstance(job.get("instruction"), str)
        or not job["instruction"].strip()
        or job.get("override") not in (None, "position", "acceleration", "velocity")
        or any(job.get(key) is not None and not isinstance(job[key], dict) for key in ("score", "prior"))
    ):
        raise trace.Invalid("invalid_job")
    if adapter.keys() != {"pairs"}:
        raise trace.Invalid("invalid_ports")
    pairs = adapter["pairs"]
    task, _ = use_policy.intent(job["instruction"])
    if (pairs is not None) != (task in ("match", "depthpath", "guide", *robot_pose.TASKS)):
        raise trace.Invalid("invalid_ports")
    if "no_reuse" in job and (task != "depthpath" or job["no_reuse"] is not True):
        raise trace.Invalid("invalid_reuse")
    if "fit_motion" in job and (
        task not in ("depthpath", "depthpose")
        or job["fit_motion"] is not True
        or "no_reuse" in job
        or "view" in job
    ):
        raise trace.Invalid("invalid_motion_fit")
    if "experience" in job:
        if task == "reach":
            use_policy.extension(task).validate(job["experience"])
        elif task in ("depthpath", "depthpose") and "view" not in job and "no_reuse" not in job:
            import depth_memory

            depth_memory.validate(job["experience"])
        else:
            raise trace.Invalid("unexpected_experience")
    if task == "timing":
        use_policy.rhythm_policy.check_score(job.get("score"))
    elif "score" in job or "prior" in job:
        raise trace.Invalid("invalid_job")
    if "view" in job and (task not in robot_pose.TASKS or job["view"] not in (*robot_pose.VIEWS, "all")):
        raise trace.Invalid("invalid_view")
    if task in (*robot_pose.TASKS, "depthpath", "guide"):
        depth_only = task in ("depthpose", "depthpath")
        if (
            not isinstance(pairs, list)
            or not 3 <= len(pairs) <= 8
            or any(
                not isinstance(p, list) or len(p) != 1 or not isinstance(p[0], str) or not p[0]
                for p in pairs
            )
            or len(set(p[0] for p in pairs)) != len(pairs)
            or "override" in job
        ):
            raise trace.Invalid("invalid_pose_ports")
        if task == "guide":
            if len(pairs) != 3 or set(job) != {"instruction"}:
                raise trace.Invalid("invalid_fixture_job")
        elif task == "depthpath":
            robot_path.validate(job.get("reference"))
        else:
            robot_pose.validate(job.get("reference"), depth_only=depth_only)
    elif pairs is not None:
        if (
            not isinstance(pairs, list)
            or len(pairs) != 2
            or any(not isinstance(g, list) for g in pairs)
            or len(pairs[0]) != len(pairs[1])
            or len(pairs[0]) not in (1, 2)
        ):
            raise trace.Invalid("invalid_ports")
        names = pairs[0] + pairs[1]
        if any(not isinstance(n, str) or not n for n in names) or len(set(names)) != len(names):
            raise trace.Invalid("invalid_ports")
        ref = job.get("reference")
        if (
            not isinstance(ref, dict)
            or ref.keys() != {"scan"}
            or not agent.valid_scan(ref, motion_policy.SCAN)
            or ref["scan"]["fov_y"] != 0.96
            or ref["scan"]["aspect"] != 1.6
        ):
            raise trace.Invalid("invalid_reference")
    elif task in ("arrange", "guard"):
        import robot_arrange

        if set(job) != {"instruction", "reference"}:
            raise trace.Invalid("invalid_arrange_job")
        robot_arrange.validate(job["reference"])
    elif job.get("reference") is not None or job.get("override") is not None:
        raise trace.Invalid("invalid_ports")
    # Reject nonfinite inputs, including JSON exponents outside float64.
    encode(job)
    return job, pairs


def observation(raw, tick, action, targets, efforts):
    state = agent.decode(raw, "observation")
    # check_observation writes rejection.json for failed actions. Reject those
    # in memory before invoking it so an offline check never writes to the log.
    if (
        state.get("ok") is not True
        or state.get("scene") != "episode"
        or any(type(state.get(key)) is not int for key in ("v", "hz", "tick"))
    ):
        raise trace.Invalid("invalid_observation")
    agent.check_observation(raw, tick, None, action)
    if "scan" in state and (state["scan"]["fov_y"] != 0.96 or state["scan"]["aspect"] != 1.6):
        raise trace.Invalid("invalid_scan")
    for ray in state["rays"].values():
        distance = ray["distance"]
        if distance is not None and not (trace.number(distance) and 0 <= distance <= 1001):
            raise trace.Invalid("invalid_ray")
    for reading in state.get("touch", {}).values():
        if type(reading["contact"]) is not bool or not trace.number(reading["force"]):
            raise trace.Invalid("invalid_touch")
    for kind in ("imu", "wrench"):
        for reading in state.get(kind, {}).values():
            if type(reading["valid"]) is not bool:
                raise trace.Invalid("invalid_" + kind)
            for name in agent.SENSORS[kind] - {"valid"}:
                v = reading[name]
                if not isinstance(v, list) or len(v) != 3 or not all(trace.number(x) for x in v):
                    raise trace.Invalid("invalid_" + kind)
    if not targets.keys() <= state["drives"].keys() or not efforts.keys() <= state["drives"].keys():
        raise trace.Invalid("missing_drive")
    for name, drive in state["drives"].items():
        kind = drive.get("type")
        keys = {"min", "max", "target"}
        metadata = {"type"}
        if kind == "slide":
            keys.update(("position", "speed", "force"))
        elif kind in ("hinge", "spin"):
            keys.update(("angle", "speed", "torque"))
        elif kind == "suction":
            if type(drive.get("attached")) is not bool:
                raise trace.Invalid("invalid_drive")
            metadata.add("attached")
        elif kind not in ("thrust", "belt"):
            raise trace.Invalid("invalid_drive")
        if name in efforts:
            keys.add("effort")
        if (
            drive.keys() != keys | metadata
            or not all(trace.number(drive[k]) for k in keys)
            or not drive["min"] <= drive["target"] <= drive["max"]
        ):
            raise trace.Invalid("invalid_drive")
        if struct.pack("f", drive["target"]) != struct.pack("f", targets.get(name, 0)):
            raise trace.Mismatch("target_mismatch")
        if name in efforts and drive["effort"] != efforts[name]:
            raise trace.Mismatch("effort_mismatch")
    return state


def replay(folder, job, pairs):
    task, intent_option = use_policy.intent(job["instruction"])
    path = task == "depthpath"
    max_actions = robot_path.MAX_ACTIONS if path else trace.MAX_ACTIONS
    max_stream = robot_path.MAX_STREAM if path else 256 << 20
    max_ticks = (
        robot_path.MAX_TICKS if path else (robot_path.POSE_TICKS if task == "depthpose" else 24000)
    )
    if task == "guard" and intent_option == "restore":
        import robot_arrange

        max_actions = robot_arrange.RECOVERY_ACTIONS
        max_ticks = robot_arrange.RECOVERY_TICKS
    port = Port(
        pairs, depth_only=task in ("depthpose", "depthpath"), view=job.get("view"),
        fixture=task == "guide",
    )
    targets, efforts, events = {}, {}, []
    digests = {k: hashlib.sha256() for k in ("observations", "actions", "input")}
    count = tick = scans = frames = 0
    memory = previous = layout = method = stop = None
    with ExitStack() as stack:

        def stream(name, limit):
            return stack.enter_context(trace.regular(folder / name, limit))

        source = stream("observations.jsonl", max_stream)
        inputs = stream("input.jsonl", max_stream)
        actions = stream("actions.jsonl", max_actions * (trace.MAX_COMMAND + 1))
        replies = stream("policy.log", (max_actions + 1) * (trace.MAX_COMMAND + 1))
        notes = stream("policy.stderr", trace.MAX_LOG)

        def exchange(command):
            nonlocal count, tick, scans, frames, previous, layout
            action = None
            if (command is None) != (frames == 0):
                raise trace.Mismatch("unexpected_initial_exchange")
            if command is not None:
                if count >= max_actions:
                    raise trace.Invalid("action_limit")
                reply = encode(command)
                if trace.line(replies, trace.MAX_COMMAND) != reply:
                    raise trace.Mismatch("policy_mismatch")
                physical = port.command(reply)
                if trace.line(actions, trace.MAX_COMMAND) != physical:
                    raise trace.Mismatch("action_mismatch")
                action = agent.decode(physical, "action")
                digests["actions"].update(physical)
                count += 1
                if action["op"] == "step":
                    n = action["ticks"]
                    if type(n) is not int or not 1 <= n <= 2400 or tick + n > max_ticks:
                        raise trace.Invalid("invalid_time")
                    tick += n
                    targets.update(action.get("set", {}))
                    efforts.update(action.get("effort", {}))
                elif action["op"] == "scan":
                    scans += 1
                else:
                    raise trace.Invalid("unexpected_action")
            raw = trace.line(source, trace.MAX_FRAME)
            if not raw:
                raise trace.Mismatch("missing_observation")
            row = observation(raw, tick, action, targets, efforts)
            specs = {k: (v["type"], v["min"], v["max"]) for k, v in row["drives"].items()}
            sensors = {k: set(row[k]) for k in agent.SENSORS if k in row}
            if layout is not None and layout != (specs, sensors):
                raise trace.Invalid("changed_endpoints")
            layout = specs, sensors
            if pairs and len(pairs[0]) == 2:
                for a, b in pairs:
                    if (
                        a not in specs
                        or b not in specs
                        or specs[a] != specs[b]
                        or specs[a][0] != "thrust"
                    ):
                        raise trace.Invalid("invalid_pair")
            regular = {k: v for k, v in row.items() if k != "scan"}
            if "scan" in row and regular != previous:
                raise trace.Mismatch("changed_same_tick")
            previous = regular
            packet = port.observation(raw)
            if trace.line(inputs, trace.MAX_FRAME) != packet:
                raise trace.Mismatch("input_mismatch")
            frames += 1
            digests["observations"].update(raw)
            digests["input"].update(packet)
            return agent.decode(packet, "input")

        def report(event):
            nonlocal memory, method, stop
            if trace.line(notes, trace.MAX_LOG) != encode(event):
                raise trace.Mismatch("stderr_mismatch")
            events.append(event["event"])
            if event["event"] == "memory":
                memory = agent.decode(encode(event["memory"]), "memory")
            elif event["event"] == "select":
                method = event["method"]
            elif event["event"] == "stop":
                stop = event["reason"]

        use_policy.run(exchange, report, job)
        if frames != count + 1 or trace.line(replies, trace.MAX_COMMAND) != encode({"op": "done"}):
            raise trace.Mismatch("missing_done")
        for source_file, name in (
            (source, "observations"),
            (inputs, "input"),
            (actions, "actions"),
            (replies, "policy"),
            (notes, "events"),
        ):
            if source_file.read(1):
                raise trace.Mismatch("extra_" + name)
    result = dict(
        actions=count,
        observations=frames,
        scans=scans,
        tick=tick,
        events=events,
        done=True,
        method=method,
        policy_stop=stop,
        stderr_identical=True,
        port_identical=True,
        **{k + "_sha256": v.hexdigest() for k, v in digests.items()},
    )
    return result, memory, layout


def verify(directory):
    root = Path(directory)
    rounds = sorted(root.glob("round-*"))
    if not rounds:
        folders = [root]
    else:
        if (
            len(rounds) > 12
            or (root / "job.json").exists()
            or any(
                d.name != f"round-{i:02d}" or d.is_symlink() or not d.is_dir()
                for i, d in enumerate(rounds, 1)
            )
        ):
            raise trace.Invalid("invalid_round_sequence")
        folders = rounds
    initial = first_pairs = memory = endpoints = None
    reports = []
    for folder in folders:
        job, pairs = configuration(folder)
        fixed = canonical({k: v for k, v in job.items() if k != "prior"})
        if initial is not None:
            if initial != fixed or pairs != first_pairs:
                raise trace.Mismatch("changed_job_or_ports")
            if memory is None or canonical(job.get("prior")) != canonical(memory):
                raise trace.Mismatch("broken_memory_chain")
        else:
            if rounds and "prior" in job:
                raise trace.Mismatch("unexpected_first_prior")
            initial, first_pairs = fixed, pairs
        result, memory, layout = replay(folder, job, pairs)
        if endpoints is not None and layout != endpoints:
            raise trace.Mismatch("changed_endpoints")
        endpoints = layout
        reports.append(result)
    return dict(ok=True, rounds=reports, count=len(reports))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    args = parser.parse_args(argv)
    try:
        print(json.dumps(verify(args.directory)))
        return 0
    except trace.Mismatch as exc:
        print(json.dumps(dict(ok=False, error=str(exc))))
        return 3
    except (trace.Invalid, agent.Failure) as exc:
        print(json.dumps(dict(ok=False, error=str(exc))))
    except (
        OSError,
        ValueError,
        TypeError,
        KeyError,
        AttributeError,
        IndexError,
        ArithmeticError,
        RecursionError,
    ):
        print(json.dumps(dict(ok=False, error="invalid_recording")))
    return 2


if __name__ == "__main__":
    sys.exit(main())
