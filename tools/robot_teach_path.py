"""Teach an ordered path of 2–8 physical dwell poses and depth references from a KX tape."""

import math
import re
import subprocess
import sys
from itertools import accumulate
from pathlib import Path
from tempfile import TemporaryDirectory

sys.dont_write_bytecode = True
import robot_agent as agent
import robot_decisions as trace
import robot_pose as pose
import robot_path
import robot_teach_pose as single
from motion_policy import encode
from robot_teach_pose import HOLD, MODEL_LIMIT, TASK, line, sha

MAX_FRAMES = robot_path.MAX_FRAMES


def parse_ticks(value):
    if not re.fullmatch(r"[1-9][0-9]{0,4}(?:,[1-9][0-9]{0,4}){1,7}", value):
        raise ValueError("invalid_sample_ticks")
    return list(map(int, value.split(",")))


def prefix(steps, ends, tape_lines, tick):
    """Truncate only the last step. Its set and effort are applied exactly once."""
    for i, end in enumerate(ends):
        if tick <= end:
            if tick == end:
                return steps[: i + 1], b"".join(tape_lines[: i + 1])
            shortened = dict(steps[i], ticks=steps[i]["ticks"] + tick - end)
            return [*steps[:i], shortened], b"".join(tape_lines[:i]) + line(shortened)
    raise ValueError("sample_past_end")


def as_model(scene):
    raw = line(scene)
    if len(raw) > MODEL_LIMIT:
        raise ValueError("task_too_large")
    return raw


def samples(kx, model, script, scene, steps, tool, at, temp):
    ends = list(accumulate(s["ticks"] for s in steps))
    if at is not None and (
        not isinstance(at, list)
        or not 2 <= len(at) <= MAX_FRAMES
        or any(type(t) is not int for t in at)
        or at[-1] != ends[-1]
        or any(t - prior < HOLD for t, prior in zip(at, [0, *at]))
    ):
        raise ValueError("invalid_sample_ticks")
    result = subprocess.run(
        [kx, "robot", "run", model, "--script", script], check=False, capture_output=True, timeout=30
    )
    rows = result.stdout.splitlines()
    if result.returncode or len(rows) != len(steps) + 1:
        raise ValueError("rejected_demonstration")
    bodies = {}
    for tick, raw in zip([0, *ends], rows):
        state = agent.decode(raw, "simulation")
        if state["ok"] is not True or state["tick"] != tick or state["hz"] != 120:
            raise ValueError("invalid_simulation")
        if "v" not in state["bodies"].get(tool, {}):
            raise ValueError("need_dynamic_tool")
        bodies[tick] = state["bodies"][tool]
    candidate, partial = temp / "candidate.json", temp / "prefix.jsonl"
    tape_lines = script.read_bytes().splitlines(keepends=True)
    chosen = []
    # Walk backwards so a run of equivalent resting samples keeps the last
    # physical exposure. Always require a valid terminal dwell.
    for tick in reversed(ends if at is None else at):
        required = at is not None or tick == ends[-1]
        if not required and (tick < HOLD or chosen[0][0] - tick < HOLD):
            continue
        moves, raw = prefix(steps, ends, tape_lines, tick)
        partial.write_bytes(raw)
        if tick not in bodies:
            _, cut, _ = single.run(kx, model, partial, moves)
            bodies[tick] = cut["bodies"][tool]
        b = bodies[tick]
        if (
            math.hypot(*b["v"]) > TASK["max_speed"]
            or math.hypot(*b["omega"]) > TASK["max_angular_speed"]
        ):
            if required:
                raise ValueError("tool_still_moving")
            continue
        target = dict(link=tool, point=b["p"], quat=b["q"], **TASK)
        if chosen and robot_path.same_pose(target, chosen[0][1]):
            if required:
                raise ValueError("repeated_pose")
            continue
        # A native checkpoint latches once completed. Separately grade the
        # prefix's final hold to rule out a transient return to a previous hit.
        candidate.write_bytes(as_model(dict(scene, goal=target)))
        _, proof, _ = single.run(kx, candidate, partial, moves)
        if proof["bodies"][tool] != b:
            raise ValueError("prefix_diverged")
        if not proof["goal"]["success"] or proof["goal"]["held"] < HOLD:
            if required:
                raise ValueError("sample_not_held")
            continue
        chosen.insert(0, (tick, target, raw, len(moves), proof["goal"]["held"]))
        if len(chosen) > MAX_FRAMES:
            raise ValueError("too_many_dwells_use_at")
    if len(chosen) < 2:
        raise ValueError("need_two_distinct_dwells")
    return chosen, bodies, sha(result.stdout)


def build(kx, original, tape, tool, at, temp):
    model, script = temp / "original-model.json", temp / "show.jsonl"
    model.write_bytes(original)
    script.write_bytes(tape)
    described = subprocess.run(
        [kx, "robot", "describe", model], check=False, capture_output=True, timeout=20
    )
    if described.returncode:
        raise ValueError("invalid_model")
    scene = agent.decode(described.stdout, "model")
    if "score" in scene or "checkpoints" in scene:
        raise ValueError("conflicting_task")
    steps = pose.demo(tape)
    chosen, bodies, simulation_hash = samples(kx, model, script, scene, steps, tool, at, temp)
    times, targets, prefixes, counts, held = map(list, zip(*chosen))
    scene["checkpoints"] = [dict(t, id=f"path{i}") for i, t in enumerate(targets[:-1], 1)]
    scene["goal"] = targets[-1]
    pose.ports(scene, depth_only=True)
    model_data = as_model(scene)
    task = temp / "model.json"
    task.write_bytes(model_data)

    # One continuous run of the exact, unmodified demonstration with all
    # native checkpoints. Each stage must already be complete at its picture.
    start, final, audit_hash = single.run(kx, task, script, steps, held=True)
    if start[tool] != bodies[0] or final["bodies"][tool] != bodies[times[-1]]:
        raise ValueError("demonstration_diverged")
    completed = [c["completed_at"] for c in final["checkpoints"]] + [final["goal"]["completed_at"]]
    if (
        final["passed"] != len(times) - 1
        or len(completed) != len(times)
        or any(done < 0 or done > tick for tick, done in zip(times, completed))
    ):
        raise ValueError("late_checkpoint")
    frames = []
    for tick, raw, n in zip(times, prefixes, counts):
        frame = single.capture(kx, task, raw, n, tick, temp)
        if any(sum(d is not None for d in v["distances"]) < 24 for v in frame.values()):
            raise ValueError("empty_depth_reference")
        frames.append(frame)
    robot_path.validate({"v": 1, "frames": frames}, scene)
    files = {
        "original-model.json": original,
        "show.jsonl": tape,
        "model.json": model_data,
        "reference.json": line({"v": 1, "frames": frames}),
    }
    source = {
        "v": 1,
        "tool": tool,
        "tick": times[-1],
        "commands": len(steps),
        "selection": "auto" if at is None else "explicit",
        "at": times,
        "held": held,
        "completed_at": completed,
        "frame_sha256": [sha(line(frame)) for frame in frames],
        "simulation_sha256": simulation_hash,
        "audit_sha256": audit_hash,
        "sha256": {name: sha(data) for name, data in files.items()},
    }
    files["source.json"] = line(source)
    return files, source


def main():
    parser = agent.Parser(description=__doc__)
    parser.add_argument("model", nargs="?", type=Path, help="KX model JSON with or without a goal")
    parser.add_argument("--script", type=Path, help="JSON Lines demonstration")
    parser.add_argument("--tool", help="Dynamic tool body ID")
    parser.add_argument(
        "--at", type=parse_ticks, help="Absolute ticks including the end, e.g. 240,480,720"
    )
    parser.add_argument("--out", type=Path, help="New directory for task and provenance")
    parser.add_argument("--verify", type=Path, help="Rebuild a saved task and compare bytes")
    parser.add_argument("--kx", type=Path, default=Path("./build/kx"))
    args = parser.parse_args()
    create = args.model, args.script, args.tool, args.out
    if (args.verify and (any(create) or args.at is not None)) or (not args.verify and not all(create)):
        parser.error("supply MODEL --script TAPE --tool BODY --out NEW_DIR [--at TICKS] or --verify DIR")
    try:
        if args.verify:
            folder = args.verify
            if folder.is_symlink() or not folder.is_dir():
                raise ValueError("invalid_task_directory")
            meta = agent.decode(trace.read(folder / "source.json", trace.MAX_MODEL), "source")
            tool = meta["tool"]
            at = None if meta["selection"] == "auto" else meta["at"]
            model, script = folder / "original-model.json", folder / "show.jsonl"
        else:
            if args.out.exists() or args.out.is_symlink():
                raise ValueError("output_exists")
            model, script, tool, _ = create
            at = args.at
        with TemporaryDirectory() as temp:
            files, source = build(
                args.kx.resolve(strict=True),
                trace.read(model, MODEL_LIMIT),
                trace.read(script, trace.MAX_MODEL),
                tool,
                at,
                Path(temp),
            )
        if args.verify:
            for name, expected in files.items():
                if trace.read(folder / name, MAX_FRAMES * trace.MAX_FRAME) != expected:
                    raise trace.Mismatch("different_" + name)
        else:
            args.out.mkdir(mode=0o700)
            for name, content in files.items():
                with (args.out / name).open("xb") as stream:
                    stream.write(content)
        print(encode(dict(ok=True, verified=bool(args.verify), **source)))
        return 0
    except trace.Mismatch as exc:
        print(encode({"ok": False, "error": str(exc)}))
        return 3
    except (
        agent.Failure,
        trace.Invalid,
        OSError,
        subprocess.TimeoutExpired,
        ValueError,
        TypeError,
        KeyError,
        AttributeError,
        IndexError,
        ArithmeticError,
        RecursionError,
    ) as exc:
        print(encode({"ok": False, "error": str(exc)}))
        return 2


if __name__ == "__main__":
    sys.exit(main())
